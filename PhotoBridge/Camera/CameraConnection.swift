import Combine
import Foundation
@preconcurrency import ImageCaptureCore
import UIKit

enum CameraPhase: Equatable {
    case idle
    case searching
    case detected
    case connecting
    case loading
    case ready
    case disconnected
    case failed
}

@MainActor
final class CameraConnection: NSObject, ObservableObject {
    @Published private(set) var phase: CameraPhase = .idle
    @Published private(set) var modelName: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var photos: [CameraPhoto] = []
    @Published private(set) var catalogProgress: Double?
    @Published private(set) var isCatalogSlow = false
    @Published private(set) var isCatalogIndexing = false

    private var wantsConnection = false
    private var browser: ICDeviceBrowser?
    private var camera: ICCameraDevice?
    private var isOpeningSession = false
    private var closingCamera: ICCameraDevice?
    private var searchTimeout: Task<Void, Never>?
    private var openTimeout: Task<Void, Never>?
    private var closeTimeout: Task<Void, Never>?
    private var catalogUpdate: Task<Void, Never>?
    private var catalogMonitor: Task<Void, Never>?
    private var lastCatalogProgress = ContinuousClock.now
    private var latestCatalogFraction: Double?
    private var previewSnapshotCount = 0
    private var wantsCatalog = false
    private var showsCatalogProgress = false
    private var needsCatalogReconciliation = true
    private let catalog = CameraCatalog()
    private let downloader = CameraDownload()
    private let ptp = PTPTransport()

    func start() {
        guard !wantsConnection else { return }
        wantsConnection = true
        phase = .searching
        errorMessage = nil
        beginBrowsing()
    }

    func disconnect() {
        wantsConnection = false
        stopBrowsing()
        detachCamera(closeSession: true)
        phase = .disconnected
        errorMessage = nil
    }

    func reconnect() {
        disconnect()
        start()
    }

    func setCatalogActive(_ active: Bool) {
        guard wantsCatalog != active else { return }
        wantsCatalog = active
        updateThumbnailScheduling()
        guard active else {
            if catalogUpdate != nil { needsCatalogReconciliation = true }
            catalogUpdate?.cancel()
            catalogUpdate = nil
            isCatalogIndexing = false
            return
        }
        guard let camera else { return }
        if phase == .ready {
            if needsCatalogReconciliation { scheduleCatalogUpdate(for: camera) }
        } else if phase == .loading {
            readCatalogPreview(from: camera)
            scheduleCatalogUpdate(for: camera)
        }
    }

    func setCatalogProgressVisible(_ visible: Bool) {
        guard showsCatalogProgress != visible else { return }
        showsCatalogProgress = visible
        if visible {
            catalogProgress = latestCatalogFraction
        } else if catalogProgress != nil {
            catalogProgress = nil
        }
    }

    func thumbnail(for photo: CameraPhoto) async -> UIImage? {
        guard phase == .ready, wantsCatalog else { return nil }
        return await catalog.thumbnail(for: photo)
    }

    func beginImport(_ photos: [CameraPhoto]) {
        catalog.beginImport(photos)
    }

    func endImport() {
        catalog.endImport()
    }

    func downloadOriginal(
        for photo: CameraPhoto,
        to directory: URL,
        progress: @escaping @MainActor (Double?) -> Void
    ) async throws -> URL {
        guard phase == .ready else { throw CameraTransferError.disconnected }
        guard let file = catalog.file(for: photo) else { throw CameraTransferError.missingPhoto }
        guard !downloader.isDownloading, !ptp.isBusy else { throw CameraTransferError.busy }

        catalog.setThumbnailsPaused(true)
        defer { updateThumbnailScheduling() }
        return try await downloader.original(for: photo, file: file, to: directory, progress: progress)
    }

    func authorizeControl() async throws {
        guard phase == .ready, let browser, let camera else { throw CameraControlAccessError.sessionNotReady }
        guard camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) else {
            throw CameraControlAccessError.ptpUnavailable
        }
        var status = browser.controlAuthorizationStatus
        if status == .notDetermined {
            status = await withCheckedContinuation { continuation in
                browser.requestControlAuthorization { continuation.resume(returning: $0) }
            }
        }
        try Task.checkCancellation()
        guard self.camera === camera, self.browser === browser, phase == .ready else {
            throw CameraControlAccessError.sessionNotReady
        }
        guard status == .authorized else { throw CameraControlAccessError.permissionDenied }
    }

    func sendPTP(_ operation: UInt16, parameters: [UInt32] = [], data: Data? = nil) async throws -> Data {
        guard phase == .ready, let camera else { throw CameraControlAccessError.sessionNotReady }
        guard browser?.controlAuthorizationStatus == .authorized else { throw CameraControlAccessError.permissionDenied }
        guard !downloader.isDownloading else { throw CameraTransferError.busy }

        catalog.setThumbnailsPaused(true)
        defer { updateThumbnailScheduling() }
        return try await ptp.send(operation, parameters: parameters, data: data, to: camera)
    }

    private func updateThumbnailScheduling() {
        catalog.setThumbnailsPaused(!wantsCatalog || downloader.isDownloading || ptp.isBusy)
    }

    private func beginBrowsing() {
        guard wantsConnection, browser == nil, closingCamera == nil else { return }
        let browser = ICDeviceBrowser()
        self.browser = browser
        browser.delegate = self
        let localCameras = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: localCameras) ?? .camera
        phase = .searching

        let browserID = ObjectIdentifier(browser)
        if browser.contentsAuthorizationStatus == .notDetermined {
            browser.requestContentsAuthorization { @Sendable [weak self] status in
                Task { @MainActor in self?.completeAuthorization(for: browserID, status: status) }
            }
        } else {
            completeAuthorization(for: browserID, status: browser.contentsAuthorizationStatus)
        }
    }

    private func completeAuthorization(for browserID: ObjectIdentifier, status: ICAuthorizationStatus) {
        guard let browser, ObjectIdentifier(browser) == browserID, wantsConnection else { return }
        guard status == .authorized else {
            stopBrowsing()
            phase = .failed
            #if targetEnvironment(simulator)
            errorMessage = "模拟器无法访问 USB 相机。请在带 USB-C 的 iPhone 上连接相机。"
            #else
            errorMessage = status == .restricted
                ? "系统限制了外接相机的照片访问。"
                : "未获得外接相机的照片访问权限。请在 iPhone 设置中检查影桥的权限，然后重试。"
            #endif
            return
        }

        browser.start()
        searchTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, !Task.isCancelled, self.phase == .searching, self.camera == nil else { return }
            self.errorMessage = "暂未识别到 USB 相机。请确认相机已开机、已插入存储卡，并通过 USB-C 数据线以 MTP/PTP 模式连接。"
        }
    }

    private func stopBrowsing() {
        searchTimeout?.cancel()
        searchTimeout = nil
        browser?.delegate = nil
        browser?.stop()
        browser = nil
    }

    private func foundCamera(_ device: ICCameraDevice) {
        guard wantsConnection, camera == nil, closingCamera == nil else { return }
        searchTimeout?.cancel()
        searchTimeout = nil
        camera = device
        modelName = device.name ?? "USB 相机"
        phase = .detected
        errorMessage = nil
        reportCatalog("camera detected; session closed")
    }

    func openSession() {
        guard phase == .detected, let device = camera else { return }
        phase = .connecting
        errorMessage = nil
        isOpeningSession = true
        device.delegate = self
        useOriginalMediaIfAvailable(on: device)
        let deviceID = ObjectIdentifier(device)
        device.requestOpenSession(options: nil) { @Sendable [weak self] error in
            Task { @MainActor in self?.openedCamera(id: deviceID, error: error) }
        }
        openTimeout = Task { [weak self, weak device] in
            try? await Task.sleep(for: .seconds(45))
            guard let self, let device, !Task.isCancelled, self.camera === device, self.phase == .connecting else { return }
            if device.hasOpenSession {
                self.beginCatalogLoading(on: device)
            } else {
                self.errorMessage = "相机会话仍在打开。可保持连接继续等待，或断开后重新连接。"
            }
        }
    }

    private func openedCamera(id: ObjectIdentifier, error: (any Error)?) {
        if let closingCamera, ObjectIdentifier(closingCamera) == id {
            requestClose(closingCamera)
            return
        }
        guard let camera, ObjectIdentifier(camera) == id else { return }
        isOpeningSession = false
        openTimeout?.cancel()
        openTimeout = nil
        if let error {
            failSession(Self.describe(error, operation: "无法打开相机会话"))
        } else {
            useOriginalMediaIfAvailable(on: camera)
            if phase == .connecting { beginCatalogLoading(on: camera) }
        }
    }

    private func beginCatalogLoading(on camera: ICCameraDevice) {
        guard self.camera === camera, phase == .connecting else { return }
        phase = .loading
        errorMessage = nil
        lastCatalogProgress = .now
        reportCatalog("session open")
        catalogMonitor = Task { [weak self, weak camera] in
            while !Task.isCancelled {
                guard let camera, self?.sampleCatalogProgress(on: camera) == true else { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func sampleCatalogProgress(on camera: ICCameraDevice) -> Bool {
        guard self.camera === camera, phase == .loading else { return false }
        let progress = min(Double(camera.contentCatalogPercentCompleted) / 100, 0.99)
        if progress > (latestCatalogFraction ?? 0) {
            latestCatalogFraction = progress
            if showsCatalogProgress { catalogProgress = progress }
            lastCatalogProgress = .now
        }
        let slow = ContinuousClock.now - lastCatalogProgress >= .seconds(12)
        if isCatalogSlow != slow {
            isCatalogSlow = slow
            if slow { reportCatalog("waiting for camera") }
        }
        return true
    }

    private func readCatalogPreview(from camera: ICCameraDevice) {
        guard let items = camera.mediaFiles, items.count != previewSnapshotCount else { return }
        previewSnapshotCount = items.count
        receiveCatalogItems(items, from: camera)
    }

    private func finishCatalog(on camera: ICCameraDevice) {
        guard self.camera === camera, camera.hasOpenSession, phase == .connecting || phase == .loading else { return }
        openTimeout?.cancel()
        openTimeout = nil
        catalogMonitor?.cancel()
        catalogMonitor = nil
        useOriginalMediaIfAvailable(on: camera)
        latestCatalogFraction = 1
        if showsCatalogProgress { catalogProgress = 1 }
        isCatalogSlow = false
        errorMessage = nil
        needsCatalogReconciliation = true
        isCatalogIndexing = wantsCatalog
        phase = .ready
        reportCatalog("ready")
        if wantsCatalog { scheduleCatalogUpdate(for: camera) }
    }

    private func useOriginalMediaIfAvailable(on camera: ICCameraDevice) {
        if camera.capabilities.contains(ICDeviceCapability.cameraDeviceSupportsHEIF.rawValue),
           camera.mediaPresentation != .originalAssets {
            camera.mediaPresentation = .originalAssets
        }
    }

    private func failSession(_ message: String) {
        stopBrowsing()
        detachCamera(closeSession: true)
        phase = .failed
        errorMessage = message
    }

    private func detachCamera(closeSession: Bool) {
        guard let device = camera else { return }
        let awaitingOpen = isOpeningSession
        isOpeningSession = false
        camera = nil
        device.delegate = nil
        openTimeout?.cancel()
        openTimeout = nil
        catalogMonitor?.cancel()
        catalogMonitor = nil
        catalogUpdate?.cancel()
        catalogUpdate = nil
        needsCatalogReconciliation = true
        isCatalogIndexing = false
        latestCatalogFraction = nil
        if catalogProgress != nil { catalogProgress = nil }
        isCatalogSlow = false
        previewSnapshotCount = 0
        catalog.reset()
        photos.removeAll()
        downloader.cancelForDisconnection()
        ptp.reset()

        guard closeSession else { return }
        closingCamera = device
        let deviceID = ObjectIdentifier(device)
        closeTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.finishClosing(id: deviceID)
        }
        if !awaitingOpen || device.hasOpenSession { requestClose(device) }
    }

    private func requestClose(_ device: ICCameraDevice) {
        let deviceID = ObjectIdentifier(device)
        guard device.hasOpenSession else {
            finishClosing(id: deviceID)
            return
        }
        device.requestCloseSession(options: nil) { @Sendable [weak self] error in
            Task { @MainActor in self?.finishClosing(id: deviceID, error: error) }
        }
    }

    private func finishClosing(id: ObjectIdentifier, error: (any Error)? = nil) {
        guard closingCamera.map(ObjectIdentifier.init) == id else { return }
        closingCamera = nil
        closeTimeout?.cancel()
        closeTimeout = nil
        if phase == .searching {
            beginBrowsing()
        } else if phase == .disconnected, let error {
            errorMessage = Self.describe(error, operation: "关闭相机会话时出错")
        }
    }

    private func removeCamera(_ device: ICDevice) {
        if camera === device {
            reportCatalog("USB camera removed")
            detachCamera(closeSession: false)
            phase = .disconnected
            errorMessage = "USB 相机已断开。重新插入数据线后会自动尝试连接。"
        }
    }

    private func receiveCatalogItems(_ items: [ICCameraItem], from camera: ICCameraDevice) {
        guard self.camera === camera else { return }
        lastCatalogProgress = .now
        guard wantsCatalog else {
            needsCatalogReconciliation = true
            return
        }
        if catalog.merge(items, from: camera) { scheduleCatalogUpdate(for: camera) }
    }

    private func refreshCatalogAfterEdit(on camera: ICCameraDevice) {
        guard self.camera === camera else { return }
        needsCatalogReconciliation = true
        if phase == .ready { scheduleCatalogUpdate(for: camera) }
    }

    private func scheduleCatalogUpdate(for camera: ICCameraDevice) {
        guard self.camera === camera, wantsCatalog, phase == .ready || phase == .loading else { return }
        if phase == .ready && needsCatalogReconciliation && photos.isEmpty { isCatalogIndexing = true }
        guard catalogUpdate == nil else { return }
        catalogUpdate = Task { [weak self, weak camera] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, let camera, self.camera === camera, !Task.isCancelled else { return }
            self.catalogUpdate = nil
            if self.phase == .ready && self.needsCatalogReconciliation {
                self.photos = self.catalog.update(from: camera)
                self.needsCatalogReconciliation = false
            } else {
                self.photos = self.catalog.sortedPhotos()
            }
            self.isCatalogIndexing = false
            self.reportCatalog("published")
        }
    }

    private func reportCatalog(_ event: String) {
        #if DEBUG
        let mode = ProcessInfo.processInfo.environment["PHOTO_BRIDGE_LOG_CATALOG"]
        guard mode == "1" || mode == "observe" else { return }
        let percent = latestCatalogFraction.map { Int(($0 * 100).rounded()) } ?? 0
        FileHandle.standardError.write(Data("PhotoBridge catalog \(event): \(percent)% / \(photos.count) photos\n".utf8))
        #endif
    }

    private static func describe(_ error: any Error, operation: String) -> String {
        let underlying = error as NSError
        return "\(operation)：\(underlying.localizedDescription)（\(underlying.domain) \(underlying.code)）"
    }
}

extension CameraConnection: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.browser === browser, let camera = device as? ICCameraDevice,
                  device.transportType == nil || device.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
            self.foundCamera(camera)
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.browser === browser else { return }
            self.removeCamera(device)
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, deviceDidChangeName device: ICDevice) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.browser === browser, self.camera === device else { return }
            self.modelName = device.name ?? self.modelName
        }
    }
}

extension CameraConnection: ICCameraDeviceDelegate {
    nonisolated func didRemove(_ device: ICDevice) {
        DispatchQueue.main.async { [weak self] in self?.removeCamera(device) }
    }

    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}

    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let camera = self.camera, camera === device, !camera.hasOpenSession else { return }
            self.reportCatalog("session closed by system")
            if let error {
                self.failSession(Self.describe(error, operation: "相机会话已结束"))
            } else if self.browser?.devices?.contains(where: { $0 === device }) == true {
                self.detachCamera(closeSession: false)
                self.camera = camera
                self.phase = .detected
                self.errorMessage = "USB 相机仍已连接。可重新准备拍摄或读取存储卡。"
            } else {
                self.removeCamera(device)
            }
        }
    }

    nonisolated func device(_ device: ICDevice, didEncounterError error: (any Error)?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.camera === device, let error else { return }
            self.errorMessage = Self.describe(error, operation: "相机通信出错")
        }
    }

    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        DispatchQueue.main.async { [weak self] in self?.finishCatalog(on: device) }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        DispatchQueue.main.async { [weak self] in self?.receiveCatalogItems(items, from: camera) }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {
        DispatchQueue.main.async { [weak self] in self?.refreshCatalogAfterEdit(on: camera) }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {
        DispatchQueue.main.async { [weak self] in self?.refreshCatalogAfterEdit(on: camera) }
    }

    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.camera === camera else { return }
            self.useOriginalMediaIfAvailable(on: camera)
        }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}

    nonisolated func cameraDevice(_ camera: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool {
        catalog.allowsThumbnail(of: item)
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool { false }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}

    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}

    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

private enum CameraControlAccessError: LocalizedError {
    case sessionNotReady
    case ptpUnavailable
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .sessionNotReady: "请等待相机会话准备完成后重试。"
        case .ptpUnavailable: "这条连接未报告可用的 PTP 相机控制能力。"
        case .permissionDenied: "影桥未获得相机控制权限。请在 iPhone 设置中检查权限。"
        }
    }
}
