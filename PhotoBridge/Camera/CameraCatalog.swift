import Foundation
@preconcurrency import ImageCaptureCore
import os
import UIKit

@MainActor
final class CameraCatalog {
    nonisolated static let recentPhotoLimit = 10

    private var sessionPrefix = UUID().uuidString + ":"
    private var entries: [CatalogEntry] = []
    private var importEntries: [String: ICCameraFile] = [:]
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private var thumbnailRequests: [String: ThumbnailRequest] = [:]
    private var thumbnailQueue: [String] = []
    private var loadingThumbnail: ThumbnailFlight?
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
    }

    private struct ThumbnailFlight {
        let id: String
        let token: UUID
        let timeout: Task<Void, Never>
    }

    init() {
        thumbnailCache.countLimit = Self.recentPhotoLimit
    }

    func file(for photo: CameraPhoto) -> ICCameraFile? {
        importEntries[photo.id] ?? entry(for: photo.id)?.file
    }

    func beginImport(_ photos: [CameraPhoto]) {
        let selectedIDs = Set(photos.map(\.id))
        importEntries = Dictionary(uniqueKeysWithValues: entries.compactMap {
            selectedIDs.contains($0.photo.id) ? ($0.photo.id, $0.file) : nil
        })
    }

    func endImport() {
        importEntries.removeAll()
    }

    private func entry(for id: String) -> CatalogEntry? {
        entries.first { $0.photo.id == id }
    }

    func reset() {
        sessionPrefix = UUID().uuidString + ":"
        entries.removeAll()
        endImport()
        thumbnailCache.removeAllObjects()
        let requests = thumbnailRequests.values
        thumbnailRequests.removeAll()
        thumbnailQueue.removeAll()
        loadingThumbnail?.timeout.cancel()
        loadingThumbnail = nil
        thumbnailTarget.withLock { $0 = nil }
        for request in requests {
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
        guard entry(for: photo.id) != nil, !Task.isCancelled else { return nil }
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
    func merge(_ items: [ICCameraItem], from camera: ICCameraDevice) -> Bool {
        var updated = entries
        let sortRankDecreased = collect(items, into: &updated, replacingKnownEntries: true)
        if sortRankDecreased, let snapshot = camera.mediaFiles {
            updated.removeAll(keepingCapacity: true)
            collect(snapshot, into: &updated, replacingKnownEntries: false)
        }
        return replaceEntries(with: updated)
    }

    func update(from camera: ICCameraDevice) -> [CameraPhoto] {
        if let media = camera.mediaFiles {
            var updated: [CatalogEntry] = []
            collect(media, into: &updated, replacingKnownEntries: false)
            replaceEntries(with: updated)
        }
        return sortedPhotos()
    }

    func sortedPhotos() -> [CameraPhoto] {
        entries.map(\.photo)
    }

    private static func isNewer(_ first: CameraPhoto, than second: CameraPhoto) -> Bool {
        let firstDate = first.date ?? .distantPast
        let secondDate = second.date ?? .distantPast
        if firstDate != secondDate { return firstDate > secondDate }
        if first.filename != second.filename {
            let order = first.filename.localizedStandardCompare(second.filename)
            if order != .orderedSame { return order == .orderedDescending }
        }
        return first.id < second.id
    }

    @discardableResult
    private func collect(_ items: [ICCameraItem], into result: inout [CatalogEntry], replacingKnownEntries: Bool) -> Bool {
        var sortRankDecreased = false
        result.reserveCapacity(Self.recentPhotoLimit)
        for case let file as ICCameraFile in items {
            if add(file, to: &result, replacingKnownEntry: replacingKnownEntries) { sortRankDecreased = true }
            // Some cameras expose the RAW companion through its JPEG or HEIF item.
            if let raw = file.pairedRawImage,
               add(raw, to: &result, replacingKnownEntry: replacingKnownEntries) {
                sortRankDecreased = true
            }
        }
        return sortRankDecreased
    }

    private func add(_ file: ICCameraFile, to result: inout [CatalogEntry], replacingKnownEntry: Bool) -> Bool {
        let handle = file.ptpObjectHandle
        let objectID = handle == 0 ? String(describing: ObjectIdentifier(file)) : String(handle)
        let id = sessionPrefix + objectID
        guard let name = file.originalFilename ?? file.name,
              CameraPhoto.isSafeFilename(name),
              let format = CameraPhotoFormat(filename: name) else { return false }

        let photo = CameraPhoto(
            id: id,
            filename: name,
            date: file.exifCreationDate ?? file.fileCreationDate ?? file.creationDate,
            size: file.fileSize,
            format: format
        )
        let entry = CatalogEntry(file: file, photo: photo)
        var sortRankDecreased = false
        if let previous = result.firstIndex(where: { $0.photo.id == id }) {
            let oldPhoto = result[previous].photo
            if !replacingKnownEntry && !Self.isNewer(photo, than: oldPhoto) { return false }
            sortRankDecreased = Self.isNewer(oldPhoto, than: photo)
            result.remove(at: previous)
        }
        let index = result.firstIndex { Self.isNewer(photo, than: $0.photo) } ?? result.endIndex
        if index < Self.recentPhotoLimit {
            result.insert(entry, at: index)
            if result.count > Self.recentPhotoLimit { result.removeLast() }
        }
        return sortRankDecreased
    }

    @discardableResult
    private func replaceEntries(with updated: [CatalogEntry]) -> Bool {
        let previous = entries
        entries = updated
        guard previous.map(\.photo) != updated.map(\.photo) else { return false }
        for old in previous {
            let id = old.photo.id
            guard entry(for: id)?.photo != old.photo else { continue }
            thumbnailCache.removeObject(forKey: id as NSString)
            finishThumbnailRequest(id: id, data: nil)
        }
        loadNextThumbnail()
        return true
    }

    private func loadNextThumbnail() {
        guard !thumbnailsPaused, loadingThumbnail == nil, let id = thumbnailQueue.first else { return }
        thumbnailQueue.removeFirst()
        guard let file = entry(for: id)?.file, let token = thumbnailRequests[id]?.token else {
            finishThumbnailRequest(id: id, data: nil)
            loadNextThumbnail()
            return
        }
        let target = ThumbnailTarget(identity: ObjectIdentifier(file), handle: file.ptpObjectHandle)
        thumbnailTarget.withLock { $0 = target }
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.receiveThumbnail(id: id, token: token, data: nil)
        }
        loadingThumbnail = ThumbnailFlight(id: id, token: token, timeout: timeout)
        file.requestThumbnailData(options: nil) { @Sendable [weak self] data, _ in
            Task { @MainActor in self?.receiveThumbnail(id: id, token: token, data: data) }
        }
    }

    private func cancelThumbnailWaiter(photoID: String, waiterID: UUID) {
        thumbnailRequests[photoID]?.waiters.removeValue(forKey: waiterID)?.resume(returning: nil)
        if let request = thumbnailRequests[photoID], request.token != loadingThumbnail?.token, request.waiters.isEmpty {
            finishThumbnailRequest(id: photoID, data: nil)
        }
    }

    private func receiveThumbnail(id: String, token: UUID, data: Data?) {
        guard let flight = loadingThumbnail, flight.id == id, flight.token == token else { return }
        flight.timeout.cancel()
        loadingThumbnail = nil
        thumbnailTarget.withLock { $0 = nil }
        // A newer photo can evict an in-flight thumbnail without freeing the camera request slot.
        if thumbnailRequests[id]?.token == token {
            finishThumbnailRequest(id: id, data: data)
        }
        loadNextThumbnail()
    }

    private func finishThumbnailRequest(id: String, data: Data?) {
        thumbnailQueue.removeAll { $0 == id }
        if let request = thumbnailRequests.removeValue(forKey: id) {
            let image = data.flatMap { UIImage(data: $0) }
            if let image { thumbnailCache.setObject(image, forKey: id as NSString) }
            for waiter in request.waiters.values { waiter.resume(returning: image) }
        }
    }
}
