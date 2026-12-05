import Combine
import Foundation
import UIKit

enum CameraControlPhase: Equatable {
    case idle
    case loading
    case ready
    case failed
}

struct CameraControlDetail: Identifiable {
    let id: String
    let title: String
    let value: String
}

struct CameraControlStorage: Identifiable {
    let id: UInt32
    let title: String
    let value: String
    var capacityBytes: UInt64? = nil
    var freeBytes: UInt64? = nil

    var usedBytes: UInt64? {
        guard let capacityBytes, let freeBytes,
              capacityBytes > 0, capacityBytes != UInt64.max,
              freeBytes <= capacityBytes else { return nil }
        return capacityBytes - freeBytes
    }

    var usedFraction: Double? {
        guard let usedBytes, let capacityBytes else { return nil }
        return Double(usedBytes) / Double(capacityBytes)
    }
}

@MainActor
final class CameraControl: ObservableObject {
    @Published private(set) var phase: CameraControlPhase = .idle
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var details: [CameraControlDetail] = []
    @Published private(set) var storage: [CameraControlStorage] = []
    @Published private(set) var settings: [CameraControlSetting] = []
    @Published private(set) var canCapture = false
    @Published private(set) var canAutofocus = false
    @Published private(set) var canLiveView = false
    @Published private(set) var isLiveViewOn = false
    @Published private(set) var liveViewFrame: UIImage?
    @Published private(set) var countdownRemaining: Int?

    private enum Operation {
        static let getDeviceInfo: UInt16 = 0x1001
        static let getStorageIDs: UInt16 = 0x1004
        static let getStorageInfo: UInt16 = 0x1005
        static let initiateCapture: UInt16 = 0x100E
        static let getPropertyDescriptor: UInt16 = 0x1014
        static let setProperty: UInt16 = 0x1016
        static let nikonAutofocus: UInt16 = 0x90C1
        static let nikonStartLiveView: UInt16 = 0x9201
        static let nikonStopLiveView: UInt16 = 0x9202
        static let nikonLiveViewFrame: UInt16 = 0x9203
        static let nikonCaptureToCard: UInt16 = 0x9207
        static let nikonStorageIDs: UInt16 = 0x9209
        static let nikonLiveViewFrameEx: UInt16 = 0x9428
        static let nikonVendorCodes: UInt16 = 0x9439
        static let nikonGetPropertyDescriptorEx: UInt16 = 0x943A
        static let nikonSetPropertyEx: UInt16 = 0x943C
    }

    private struct SettingBinding {
        let property: CameraControlProperty
        let deviceCode: UInt32
        let options: [Int: PTPValue]
    }

    private let connection: CameraConnection
    private var generation = UUID()
    private var deviceInfo: PTPDeviceInfo?
    private var exposureMode: Int64?
    private var settingBindings: [UInt16: SettingBinding] = [:]
    private var lastOptionID = 0
    private var countdownID: UUID?
    private var wantsLiveView = false
    private var liveViewFrameOperation = Operation.nikonLiveViewFrame
    private var liveViewTask: Task<Void, Never>?
    private var frameRequest: Task<Data, Error>?

    init(connection: CameraConnection) {
        self.connection = connection
    }

    func disconnect() {
        generation = UUID()
        cancelCountdown()
        wantsLiveView = false
        liveViewTask?.cancel()
        liveViewTask = nil
        frameRequest?.cancel()
        frameRequest = nil
        deviceInfo = nil
        exposureMode = nil
        settingBindings.removeAll()
        phase = .idle
        isBusy = false
        canCapture = false
        canAutofocus = false
        canLiveView = false
        isLiveViewOn = false
        liveViewFrame = nil
        errorMessage = nil
        settings = []
        details = []
        storage = []
    }

    func refresh() async {
        guard let session = beginOperation() else { return }
        defer { finishOperation(session) }
        phase = .loading

        do {
            _ = await frameRequest?.result
            try checkSession(session)
            try await connection.authorizeControl()
            let reply = try await send(Operation.getDeviceInfo, session: session)
            let info = try PTPDeviceInfo(data: reply)
            let isNikon = info.manufacturer.localizedCaseInsensitiveContains("Nikon")
            let properties = try await supportedProperties(info: info, isNikon: isNikon, session: session)

            let battery = try await readIfSupported(0x5001, properties: properties, session: session)
            let lensID = isNikon ? try await readIfSupported(0xD0E0, properties: properties, session: session) : nil
            let focalLength = try await readOptionalDescriptor(0x5008, properties: properties, session: session)
            let lens = CameraControlProperty.lensLabel(id: lensID, focalLength: focalLength, camera: info)
            let mode = try await readIfSupported(0x500E, properties: properties, session: session)
            let cards = try await readStorage(info: info, isNikon: isNikon, session: session)
            try checkSession(session)

            deviceInfo = info
            exposureMode = mode?.integer
            details = [
                .init(id: "model", title: "相机型号", value: info.model.isEmpty ? "相机未返回" : info.model),
                .init(id: "version", title: "固件", value: info.version.isEmpty ? "相机未返回" : info.version),
                .init(id: "battery", title: "电量", value: Self.batteryLabel(battery)),
                .init(id: "lens", title: "镜头", value: lens),
                .init(id: "mode", title: "拍摄档位", value: Self.modeLabel(exposureMode))
            ]
            storage = cards
            let operations = info.operations
            canCapture = operations.contains(Operation.initiateCapture) || (isNikon && operations.contains(Operation.nikonCaptureToCard))
            canAutofocus = isNikon && operations.contains(Operation.nikonAutofocus)
            liveViewFrameOperation = operations.contains(Operation.nikonLiveViewFrameEx) ? Operation.nikonLiveViewFrameEx : Operation.nikonLiveViewFrame
            canLiveView = isNikon && Set([Operation.nikonStartLiveView, Operation.nikonStopLiveView, liveViewFrameOperation]).isSubset(of: operations)

            settingBindings.removeAll()
            var rows: [CameraControlSetting] = []
            for property in CameraControlProperty.supportedSettings {
                guard let code = property.deviceCode(in: properties, isNikon: isNikon),
                      code <= UInt16.max || operations.contains(Operation.nikonGetPropertyDescriptorEx) else {
                    rows.append(unavailableSetting(property, explanation: property.unavailableMessage))
                    continue
                }
                do {
                    let descriptor = try await readDescriptor(code, session: session)
                    rows.append(makeSetting(property, descriptor: descriptor))
                } catch is CancellationError {
                    throw CancellationError()
                } catch PTPError.timedOut {
                    throw PTPError.timedOut
                } catch {
                    rows.append(unavailableSetting(property, explanation: error.localizedDescription))
                }
            }
            try checkSession(session)
            settings = rows
            phase = .ready
        } catch is CancellationError {
            if session == generation { phase = deviceInfo == nil ? .idle : .ready }
        } catch {
            if session == generation {
                phase = .failed
                errorMessage = "无法读取相机控制信息。\(error.localizedDescription)"
            }
        }
    }

    func set(settingID: UInt16, optionID: Int) async {
        guard phase == .ready,
              let binding = settingBindings[settingID], let value = binding.options[optionID],
              let session = beginOperation() else { return }
        defer { finishOperation(session) }
        _ = await frameRequest?.result

        do {
            let current = try await readDescriptor(binding.deviceCode, session: session)
            let supportedValues = CameraControlProperty.selectableValues(for: current)
            guard current.writable, supportedValues.contains(value) else {
                replaceSetting(makeSetting(binding.property, descriptor: current))
                throw ControlError.settingChanged
            }
            guard current.value != value else {
                replaceSetting(makeSetting(binding.property, descriptor: current))
                return
            }

            let payload = try current.encode(value)
            _ = try await send(Self.writeOperation(for: binding.deviceCode), parameters: [binding.deviceCode], data: payload, session: session)
            let reported = try await readDescriptor(binding.deviceCode, session: session)
            replaceSetting(makeSetting(binding.property, descriptor: reported))
            guard reported.value == value else { throw ControlError.readbackMismatch }
        } catch is CancellationError {
            return
        } catch {
            if session == generation {
                if let latest = try? await readDescriptor(binding.deviceCode, session: session) {
                    replaceSetting(makeSetting(binding.property, descriptor: latest))
                }
                guard session == generation else { return }
                if let index = settings.firstIndex(where: { $0.id == settingID }), settings[index].limitation == nil {
                    settings[index].limitation = "未能更改。\(error.localizedDescription)"
                }
            }
        }
    }

    func capture(after seconds: Int = 0) async {
        guard phase == .ready, canCapture, let info = deviceInfo, let session = beginOperation() else { return }
        defer {
            if session == generation { cancelCountdown() }
            finishOperation(session)
        }

        let countdown = UUID()
        countdownID = countdown
        do {
            let delay = min(max(seconds, 0), 30)
            if delay > 0 {
                for second in stride(from: delay, through: 1, by: -1) {
                    try checkSession(session)
                    guard countdownID == countdown else { return }
                    countdownRemaining = second
                    try await Task.sleep(for: .seconds(1))
                }
            }
            _ = await frameRequest?.result
            try checkSession(session)
            guard countdownID == countdown else { return }
            countdownRemaining = nil

            if info.manufacturer.localizedCaseInsensitiveContains("Nikon"), info.operations.contains(Operation.nikonCaptureToCard) {
                // Nikon's media capture uses 0 for the memory card, never the transient SDRAM destination.
                let autofocus: UInt32 = isLiveViewOn ? 0xFFFFFFFF : 0xFFFFFFFE
                _ = try await send(Operation.nikonCaptureToCard, parameters: [autofocus, 0], session: session)
            } else {
                _ = try await send(Operation.initiateCapture, parameters: [0, 0], session: session)
            }
        } catch is CancellationError {
            return
        } catch {
            if session == generation { errorMessage = "快门释放失败。\(error.localizedDescription)" }
        }
    }

    func cancelCountdown() {
        countdownID = nil
        countdownRemaining = nil
    }

    func autofocus() async {
        guard phase == .ready, canAutofocus, let session = beginOperation() else { return }
        defer { finishOperation(session) }
        _ = await frameRequest?.result
        do {
            _ = try await send(Operation.nikonAutofocus, session: session)
        } catch is CancellationError {
            return
        } catch {
            if session == generation { errorMessage = "AF-ON 失败。\(error.localizedDescription)" }
        }
    }

    func startLiveView() async {
        guard phase == .ready, canLiveView, !isLiveViewOn, let session = beginOperation() else { return }
        defer { finishOperation(session) }
        wantsLiveView = true

        do {
            _ = try await send(Operation.nikonStartLiveView, session: session)
            isLiveViewOn = true
            if wantsLiveView {
                liveViewTask = Task { [weak self] in await self?.receiveLiveViewFrames(session: session) }
            }
        } catch is CancellationError {
            if session == generation { wantsLiveView = false }
        } catch {
            if session == generation {
                wantsLiveView = false
                errorMessage = "无法开启实时取景。\(error.localizedDescription)"
            }
        }
    }

    func stopLiveView() async {
        guard wantsLiveView || isLiveViewOn else { return }
        wantsLiveView = false
        let session = generation
        while isBusy && session == generation {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        }
        guard session == generation, isLiveViewOn, let operationSession = beginOperation() else { return }
        defer { finishOperation(operationSession) }
        _ = await frameRequest?.result

        do {
            _ = try await send(Operation.nikonStopLiveView, session: operationSession)
            isLiveViewOn = false
            liveViewFrame = nil
            liveViewTask = nil
        } catch is CancellationError {
            return
        } catch {
            if session == generation { errorMessage = "无法关闭实时取景。\(error.localizedDescription)" }
        }
    }

    private func receiveLiveViewFrames(session: UUID) async {
        var failures = 0
        while session == generation, wantsLiveView, isLiveViewOn, !Task.isCancelled {
            if !isBusy {
                let request = Task { try await send(liveViewFrameOperation, session: session) }
                frameRequest = request
                let result = await request.result
                guard session == generation else { return }
                frameRequest = nil
                guard wantsLiveView, !Task.isCancelled else { return }
                do {
                    let data = try result.get()
                    guard let frame = Self.liveImage(from: data) else { throw ControlError.liveFrameInvalid }
                    liveViewFrame = frame
                    failures = 0
                } catch is CancellationError {
                    return
                } catch {
                    failures += 1
                    if failures >= 8 {
                        await stopLiveView()
                        if session == generation { errorMessage = "实时取景画面中断。\(error.localizedDescription)" }
                        return
                    }
                }
            }
            do { try await Task.sleep(for: .milliseconds(failures > 0 ? 250 : 125)) } catch { return }
        }
    }

    private func supportedProperties(info: PTPDeviceInfo, isNikon: Bool, session: UUID) async throws -> Set<UInt32> {
        var properties = Set(info.properties.map(UInt32.init))
        guard isNikon, info.operations.contains(Operation.nikonVendorCodes) else { return properties }
        do {
            // Gen 3 Nikon bodies return vendor property codes for selector 0x0D.
            let data = try await send(Operation.nikonVendorCodes, parameters: [0x0D], session: session)
            var reader = PTPDataReader(data)
            properties.formUnion(try reader.readUInt32Array())
        } catch is CancellationError {
            throw CancellationError()
        } catch PTPError.timedOut {
            throw PTPError.timedOut
        } catch {
            // Some firmware versions expose only the properties from DeviceInfo over USB.
        }
        return properties
    }

    private func readStorage(info: PTPDeviceInfo, isNikon: Bool, session: UUID) async throws -> [CameraControlStorage] {
        let operations = info.operations
        let storageIDs = isNikon && operations.contains(Operation.nikonStorageIDs) ? Operation.nikonStorageIDs : Operation.getStorageIDs
        guard operations.contains(storageIDs), operations.contains(Operation.getStorageInfo) else { return [] }
        do {
            let data = try await send(storageIDs, session: session)
            var reader = PTPDataReader(data)
            let ids = try reader.readUInt32Array()
            var cards: [CameraControlStorage] = []
            for id in Set(ids).sorted() where storageIDs == Operation.nikonStorageIDs || id & 0xFFFF != 0 {
                do {
                    let data = try await send(Operation.getStorageInfo, parameters: [id], session: session)
                    let card = try PTPStorageInfo(data: data)
                    let title = card.label.isEmpty ? "存储卡 \(cards.count + 1)" : card.label
                    cards.append(.init(
                        id: id,
                        title: title,
                        value: "可用 \(Self.capacityLabel(card.freeSpace)) / 共 \(Self.capacityLabel(card.capacity))",
                        capacityBytes: card.capacity,
                        freeBytes: card.freeSpace
                    ))
                } catch is CancellationError {
                    throw CancellationError()
                } catch PTPError.timedOut {
                    throw PTPError.timedOut
                } catch {
                    cards.append(.init(id: id, title: "存储卡 \(cards.count + 1)", value: "无法读取容量"))
                }
            }
            return cards
        } catch is CancellationError {
            throw CancellationError()
        } catch PTPError.timedOut {
            throw PTPError.timedOut
        } catch {
            return []
        }
    }

    private func readIfSupported(_ code: UInt32, properties: Set<UInt32>, session: UUID) async throws -> PTPValue? {
        try await readOptionalDescriptor(code, properties: properties, session: session)?.value
    }

    private func readOptionalDescriptor(_ code: UInt32, properties: Set<UInt32>, session: UUID) async throws -> PTPPropertyDescriptor? {
        guard properties.contains(code) else { return nil }
        do {
            return try await readDescriptor(code, session: session)
        } catch is CancellationError {
            throw CancellationError()
        } catch PTPError.timedOut {
            throw PTPError.timedOut
        } catch {
            return nil
        }
    }

    private func readDescriptor(_ code: UInt32, session: UUID) async throws -> PTPPropertyDescriptor {
        let extended = code > UInt16.max
        let operation = extended ? Operation.nikonGetPropertyDescriptorEx : Operation.getPropertyDescriptor
        let data = try await send(operation, parameters: [code], session: session)
        let descriptor = try PTPPropertyDescriptor(data: data, usesExtendedCode: extended)
        guard descriptor.code == code else { throw ControlError.unexpectedProperty }
        return descriptor
    }

    private func makeSetting(_ property: CameraControlProperty, descriptor: PTPPropertyDescriptor) -> CameraControlSetting {
        let values = CameraControlProperty.selectableValues(for: descriptor)
        let value = property.display(descriptor.value, code: descriptor.code, camera: deviceInfo)
        #if DEBUG
        if ProcessInfo.processInfo.environment["PHOTO_BRIDGE_LOG_CAMERA_CODES"] == "1" {
            let code = String(descriptor.code, radix: 16, uppercase: true)
            let current = descriptor.value.integer.map { "\($0)=\(value)" } ?? "text"
            let options = values.prefix(64).map { option in
                guard let raw = option.integer else { return "text" }
                return "\(raw)=\(property.display(option, code: descriptor.code, camera: deviceInfo))"
            }.joined(separator: ",")
            let line = "PhotoBridge camera property \(property.title) 0x\(code): \(current), options [\(options)]\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        #endif
        guard descriptor.writable, deviceInfo?.operations.contains(Self.writeOperation(for: descriptor.code)) == true else {
            settingBindings[property.id] = nil
            return .init(id: property.id, title: property.title, value: value, options: [], limitation: restriction(for: property.id))
        }
        guard !values.isEmpty else {
            settingBindings[property.id] = nil
            return .init(id: property.id, title: property.title, value: value, options: [], limitation: "相机未返回可供选择的值。")
        }

        var mapped: [Int: PTPValue] = [:]
        var seen = Set<PTPValue>()
        let options: [CameraControlOption] = values.compactMap { choice in
            guard seen.insert(choice).inserted else { return nil }
            lastOptionID += 1
            mapped[lastOptionID] = choice
            let title = property.display(choice, code: descriptor.code, camera: deviceInfo)
            return .init(id: lastOptionID, title: title, isSelected: choice == descriptor.value)
        }
        settingBindings[property.id] = SettingBinding(property: property, deviceCode: descriptor.code, options: mapped)
        return .init(id: property.id, title: property.title, value: value, options: options, limitation: nil)
    }

    private func unavailableSetting(_ property: CameraControlProperty, explanation: String) -> CameraControlSetting {
        .init(id: property.id, title: property.title, value: "—", options: [], limitation: explanation)
    }

    private func replaceSetting(_ setting: CameraControlSetting) {
        guard let index = settings.firstIndex(where: { $0.id == setting.id }) else { return }
        settings[index] = setting
    }

    private func restriction(for property: UInt16) -> String {
        if property == 0x500D && exposureMode == 3 { return "光圈优先档由机身决定快门速度。" }
        if property == 0x5007 && exposureMode == 4 { return "快门优先档由机身决定光圈。" }
        if (property == 0x500D || property == 0x5007) && exposureMode == 2 { return "程序自动档由机身决定曝光组合。" }
        return "当前机身状态仅允许读取。"
    }

    private func beginOperation() -> UUID? {
        guard !isBusy else { return nil }
        isBusy = true
        errorMessage = nil
        return generation
    }

    private func finishOperation(_ session: UUID) {
        if session == generation { isBusy = false }
    }

    private func checkSession(_ session: UUID) throws {
        try Task.checkCancellation()
        guard session == generation else { throw CancellationError() }
    }

    private func send(_ operation: UInt16, parameters: [UInt32] = [], data: Data? = nil, session: UUID) async throws -> Data {
        try checkSession(session)
        let result = try await connection.sendPTP(operation, parameters: parameters, data: data)
        try checkSession(session)
        return result
    }

    private static func batteryLabel(_ value: PTPValue?) -> String {
        guard let charge = value?.integer, (0...100).contains(charge) else { return "相机未返回" }
        return "\(charge)%"
    }

    private static func modeLabel(_ value: Int64?) -> String {
        switch value {
        case 1: "M 手动"
        case 2: "P 程序自动"
        case 3: "A 光圈优先"
        case 4: "S 快门优先"
        case let number?: "代码 \(number)"
        default: "相机未返回"
        }
    }

    private static func capacityLabel(_ bytes: UInt64) -> String {
        guard bytes != UInt64.max else { return "未知" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    private static func writeOperation(for code: UInt32) -> UInt16 {
        code > UInt16.max ? Operation.nikonSetPropertyEx : Operation.setProperty
    }

    private static func liveImage(from data: Data) -> UIImage? {
        guard let start = data.range(of: Data([0xFF, 0xD8, 0xFF])) else { return nil }
        return UIImage(data: data[start.lowerBound...])
    }

    private enum ControlError: LocalizedError {
        case unexpectedProperty
        case settingChanged
        case readbackMismatch
        case liveFrameInvalid

        var errorDescription: String? {
            switch self {
            case .unexpectedProperty: "相机返回了不同的参数。"
            case .settingChanged: "机身状态已更新，请重新选择。"
            case .readbackMismatch: "相机回读的值与所选值不同，界面已显示机身当前值。"
            case .liveFrameInvalid: "相机暂未返回可显示的画面。"
            }
        }
    }
}
