// xcode: set sdk=iOS

import Combine
import Foundation
import UIKit

struct ImportProgress {
    let total: Int
    let completed: Int
    let filename: String
    var fileFraction: Double?
    var savingToPhotos = false

    var fraction: Double {
        (Double(completed) + (fileFraction ?? 0)) / Double(total)
    }
}

struct ImportResult: Identifiable {
    let id: String
    let filename: String
    var file: ImportedFile? = nil
    var errorMessage: String? = nil
    var photosSaveError: String? = nil

    var wasSavedToPhotos: Bool { file != nil && photosSaveError == nil }
}

@MainActor
final class BridgeModel: ObservableObject {
    @Published private(set) var selectedIDs: Set<String> = []
    @Published private(set) var importProgress: ImportProgress?
    @Published private(set) var importResults: [ImportResult] = []
    @Published private(set) var importedFiles: [ImportedFile] = []
    @Published private(set) var storageErrorMessage: String?

    let camera: CameraConnection
    let control: CameraControl
    let locationSync = CameraLocationSync()
    private let store = OriginalPhotoStore()
    private let systemPhotos = SystemPhotoLibrary()
    private var subscriptions = Set<AnyCancellable>()
    private var hasStarted = false
    private var waitsForShootingSession = false
    private var shootingPreparation: Task<Void, Never>?

    var phase: CameraPhase { camera.phase }
    var modelName: String? { camera.modelName }
    var errorMessage: String? { camera.errorMessage }
    var photos: [CameraPhoto] { camera.photos }
    var catalogProgress: Double? { camera.catalogProgress }
    var isCatalogSlow: Bool { camera.isCatalogSlow }
    var isCatalogIndexing: Bool { camera.isCatalogIndexing }
    var canBrowsePhotos: Bool { phase == .ready || (phase == .loading && !photos.isEmpty) }
    var canImportPhotos: Bool { phase == .ready && !isCatalogIndexing }

    init() {
        let camera = CameraConnection()
        self.camera = camera
        control = CameraControl(connection: camera)

        camera.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)

        camera.$phase.dropFirst().sink { [weak self] phase in
            guard let self else { return }
            switch phase {
            case .ready where self.waitsForShootingSession:
                self.waitsForShootingSession = false
                self.refreshShootingParameters()
            case .detected, .disconnected, .failed, .searching:
                self.waitsForShootingSession = false
                self.shootingPreparation?.cancel()
                self.shootingPreparation = nil
                self.control.disconnect()
            default:
                break
            }
        }.store(in: &subscriptions)

        camera.$photos.sink { [weak self] photos in
            guard let self, !self.selectedIDs.isEmpty else { return }
            let remaining = self.selectedIDs.intersection(photos.lazy.map(\.id))
            if remaining != self.selectedIDs {
                self.selectedIDs = remaining
            }
        }.store(in: &subscriptions)
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        camera.start()
    }

    func prepareShooting() {
        guard importProgress == nil else { return }
        switch phase {
        case .detected:
            waitsForShootingSession = true
            camera.openSession()
        case .ready:
            refreshShootingParameters()
        default:
            break
        }
    }

    private func refreshShootingParameters() {
        guard shootingPreparation == nil else { return }
        shootingPreparation = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            if self.phase == .ready, self.importProgress == nil {
                await self.control.refresh()
            }
            if !Task.isCancelled { self.shootingPreparation = nil }
        }
    }

    func refreshImportedFiles() {
        do {
            importedFiles = try store.list()
            storageErrorMessage = nil
        } catch {
            storageErrorMessage = "无法读取已导入的原图。\(error.localizedDescription)"
        }
    }

    func disconnect() {
        camera.disconnect()
    }

    func reconnect() {
        camera.reconnect()
    }

    func setGalleryActive(_ active: Bool) {
        camera.setCatalogActive(active)
    }

    func toggleSelection(_ photo: CameraPhoto) {
        guard canBrowsePhotos, importProgress == nil else { return }
        if selectedIDs.remove(photo.id) == nil {
            selectedIDs.insert(photo.id)
        }
    }

    func selectPhotos(_ photos: [CameraPhoto]) {
        guard canBrowsePhotos, importProgress == nil else { return }
        selectedIDs.formUnion(photos.lazy.map(\.id))
    }

    func deselectPhotos(_ photos: [CameraPhoto]) {
        guard importProgress == nil else { return }
        selectedIDs.subtract(photos.lazy.map(\.id))
    }

    func commitSweepSelection(_ selection: Set<String>, replacing previousSelection: Set<String>) {
        guard canBrowsePhotos, importProgress == nil, selectedIDs == previousSelection,
              selection != selectedIDs else { return }
        selectedIDs = selection
    }

    func clearSelection() {
        guard importProgress == nil else { return }
        selectedIDs.removeAll()
    }

    func thumbnail(for photo: CameraPhoto) async -> UIImage? {
        await camera.thumbnail(for: photo)
    }

    func importSelected() {
        guard canImportPhotos, importProgress == nil else { return }
        let selection = photos.filter { selectedIDs.contains($0.id) }
        guard let first = selection.first else { return }

        camera.beginImport(selection)
        importResults = []
        importProgress = ImportProgress(total: selection.count, completed: 0, filename: first.filename)
        Task { await importPhotos(selection) }
    }

    private func importPhotos(_ selection: [CameraPhoto]) async {
        defer { camera.endImport() }
        var results = [ImportResult]()
        for (index, photo) in selection.enumerated() {
            importProgress = ImportProgress(total: selection.count, completed: index, filename: photo.filename)
            let original: ImportedFile
            do {
                original = try await importOriginal(photo)
            } catch {
                results.append(ImportResult(id: photo.id, filename: photo.filename, errorMessage: error.localizedDescription))
                continue
            }

            selectedIDs.remove(photo.id)
            importProgress?.savingToPhotos = true
            do {
                try await systemPhotos.saveOriginal(original, originalFilename: photo.filename, captureDate: photo.date)
                results.append(ImportResult(id: photo.id, filename: photo.filename, file: original))
            } catch {
                results.append(ImportResult(id: photo.id, filename: photo.filename, file: original, photosSaveError: error.localizedDescription))
            }
        }

        refreshImportedFiles()
        importResults = results
        importProgress = nil
    }

    private func importOriginal(_ photo: CameraPhoto) async throws -> ImportedFile {
        let staging = try store.makeStagingDirectory()
        defer { store.removeStagingDirectory(staging) }

        let downloaded = try await camera.downloadOriginal(for: photo, to: staging) { [weak self] fraction in
            self?.importProgress?.fileFraction = fraction
        }
        return try store.commit(downloaded, in: staging, originalFilename: photo.filename, expectedSize: photo.size)
    }
}
