import Foundation
@preconcurrency import ImageCaptureCore
import os
import UIKit

@MainActor
final class CameraCatalog {
    private var sessionPrefix = UUID().uuidString + ":"
    private var entries: [String: CatalogEntry] = [:]
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private var thumbnailRequests: [String: ThumbnailRequest] = [:]
    private var thumbnailQueue: [String] = []
    private var loadingThumbnail: String?
    private var thumbnailsPaused = false
    nonisolated private let thumbnailTarget = OSAllocatedUnfairLock<ThumbnailTarget?>(initialState: nil)

    private struct ThumbnailTarget: Sendable {
        let identity: ObjectIdentifier
        let handle: UInt32
    }

    private struct CatalogEntry {
        let file: ICCameraFile
        let photo: CameraPhoto
    }

    private struct ThumbnailRequest {
        let token = UUID()
        var waiters: [UUID: CheckedContinuation<UIImage?, Never>]
        var timeout: Task<Void, Never>?
    }

    init() {
        thumbnailCache.countLimit = 96
    }

    func file(for photo: CameraPhoto) -> ICCameraFile? {
        entries[photo.id]?.file
    }

    func reset() {
        sessionPrefix = UUID().uuidString + ":"
        entries.removeAll()
        thumbnailCache.removeAllObjects()
        let requests = thumbnailRequests.values
        thumbnailRequests.removeAll()
        thumbnailQueue.removeAll()
        loadingThumbnail = nil
        thumbnailTarget.withLock { $0 = nil }
        for request in requests {
            request.timeout?.cancel()
            for waiter in request.waiters.values { waiter.resume(returning: nil) }
        }
    }

    func setThumbnailsPaused(_ paused: Bool) {
        thumbnailsPaused = paused
        if !paused { loadNextThumbnail() }
    }

    nonisolated func allowsThumbnail(of item: ICCameraItem) -> Bool {
        let identity = ObjectIdentifier(item)
        let handle = item.ptpObjectHandle
        return thumbnailTarget.withLock { target in
            guard let target else { return false }
            return target.identity == identity || (handle != 0 && target.handle == handle)
        }
    }

    func thumbnail(for photo: CameraPhoto) async -> UIImage? {
        guard entries[photo.id] != nil, !Task.isCancelled else { return nil }
        if let image = thumbnailCache.object(forKey: photo.id as NSString) { return image }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if thumbnailRequests[photo.id] != nil {
                    thumbnailRequests[photo.id]?.waiters[waiterID] = continuation
                } else {
                    thumbnailRequests[photo.id] = ThumbnailRequest(waiters: [waiterID: continuation])
                    thumbnailQueue.append(photo.id)
                }
                loadNextThumbnail()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelThumbnailWaiter(photoID: photo.id, waiterID: waiterID)
            }
        }
    }

    @discardableResult
    func merge(_ items: [ICCameraItem]) -> Bool {
        var changed = false
        for (id, entry) in makeEntries(from: items) {
            let previous = entries.updateValue(entry, forKey: id)
            guard previous?.photo != entry.photo else { continue }
            changed = true
            if previous != nil {
                invalidateThumbnail(for: id)
            }
        }
        return changed
    }

    func update(from camera: ICCameraDevice) -> [CameraPhoto] {
        guard let media = camera.mediaFiles else { return sortedPhotos() }
        let updatedEntries = makeEntries(from: media)
        let staleIDs = entries.compactMap { id, entry in
            updatedEntries[id]?.photo == entry.photo ? nil : id
        }
        entries = updatedEntries
        for id in staleIDs { invalidateThumbnail(for: id) }
        return sortedPhotos()
    }

    func sortedPhotos() -> [CameraPhoto] {
        entries.values.lazy.map(\.photo).sorted { first, second in
            let firstDate = first.date ?? .distantPast
            let secondDate = second.date ?? .distantPast
            if firstDate != secondDate { return firstDate > secondDate }
            if first.filename != second.filename {
                let order = first.filename.localizedStandardCompare(second.filename)
                if order != .orderedSame { return order == .orderedDescending }
            }
            return first.id < second.id
        }
    }

    private func makeEntries(from items: [ICCameraItem]) -> [String: CatalogEntry] {
        var result: [String: CatalogEntry] = [:]
        result.reserveCapacity(items.count)
        for case let file as ICCameraFile in items {
            add(file, to: &result)
            // Some cameras expose the RAW companion through its JPEG or HEIF item.
            if let raw = file.pairedRawImage { add(raw, to: &result) }
        }
        return result
    }

    private func add(_ file: ICCameraFile, to result: inout [String: CatalogEntry]) {
        let handle = file.ptpObjectHandle
        let objectID = handle == 0 ? String(describing: ObjectIdentifier(file)) : String(handle)
        let id = sessionPrefix + objectID
        guard result[id] == nil,
              let name = file.originalFilename ?? file.name,
              CameraPhoto.isSafeFilename(name),
              let format = CameraPhotoFormat(filename: name) else { return }

        let photo = CameraPhoto(
            id: id,
            filename: name,
            date: file.exifCreationDate ?? file.fileCreationDate ?? file.creationDate,
            size: file.fileSize,
            format: format
        )
        result[id] = CatalogEntry(file: file, photo: photo)
    }

    private func invalidateThumbnail(for id: String) {
        thumbnailCache.removeObject(forKey: id as NSString)
        finishThumbnail(id: id, data: nil)
    }

    private func loadNextThumbnail() {
        guard !thumbnailsPaused, loadingThumbnail == nil, let id = thumbnailQueue.first else { return }
        thumbnailQueue.removeFirst()
        guard let file = entries[id]?.file, let token = thumbnailRequests[id]?.token else {
            finishThumbnail(id: id, data: nil)
            return
        }
        loadingThumbnail = id
        let target = ThumbnailTarget(identity: ObjectIdentifier(file), handle: file.ptpObjectHandle)
        thumbnailTarget.withLock { $0 = target }
        thumbnailRequests[id]?.timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.receiveThumbnail(id: id, token: token, data: nil)
        }
        file.requestThumbnailData(options: nil) { @Sendable [weak self] data, _ in
            Task { @MainActor in self?.receiveThumbnail(id: id, token: token, data: data) }
        }
    }

    private func cancelThumbnailWaiter(photoID: String, waiterID: UUID) {
        thumbnailRequests[photoID]?.waiters.removeValue(forKey: waiterID)?.resume(returning: nil)
        if loadingThumbnail != photoID, thumbnailRequests[photoID]?.waiters.isEmpty == true {
            finishThumbnail(id: photoID, data: nil)
        }
    }

    private func receiveThumbnail(id: String, token: UUID, data: Data?) {
        guard thumbnailRequests[id]?.token == token else { return }
        finishThumbnail(id: id, data: data)
    }

    private func finishThumbnail(id: String, data: Data?) {
        thumbnailQueue.removeAll { $0 == id }
        if loadingThumbnail == id {
            loadingThumbnail = nil
            thumbnailTarget.withLock { $0 = nil }
        }
        if let request = thumbnailRequests.removeValue(forKey: id) {
            request.timeout?.cancel()
            let image = data.flatMap { UIImage(data: $0) }
            if let image { thumbnailCache.setObject(image, forKey: id as NSString) }
            for waiter in request.waiters.values { waiter.resume(returning: image) }
        }
        loadNextThumbnail()
    }
}
