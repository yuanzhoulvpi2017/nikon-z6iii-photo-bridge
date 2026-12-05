import Foundation
@preconcurrency import ImageCaptureCore

@MainActor
final class CameraDownload {
    private var download: Download?

    var isDownloading: Bool { download != nil }

    private struct Download {
        let id: UUID
        let continuation: CheckedContinuation<String, any Error>
        var operation: Progress?
        var updates: Task<Void, Never>?
    }

    func cancelForDisconnection() {
        if let id = download?.id { abortDownload(id: id, error: CameraTransferError.disconnected) }
    }

    func original(
        for photo: CameraPhoto,
        file: ICCameraFile,
        to directory: URL,
        progress: @escaping @MainActor (Double?) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        guard download == nil else { throw CameraTransferError.busy }

        let transferID = UUID()
        progress(nil)
        let filename: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download = Download(id: transferID, continuation: continuation)
                let options: [ICDownloadOption: Any] = [
                    .downloadsDirectoryURL: directory,
                    .saveAsFilename: photo.filename,
                    .overwrite: false,
                    .deleteAfterSuccessfulDownload: false,
                    .sidecarFiles: false,
                    .truncateAfterSuccessfulDownload: false
                ]
                download?.operation = file.requestDownload(options: options) { @Sendable [weak self] savedName, error in
                    Task { @MainActor in
                        if let error {
                            self?.finishDownload(id: transferID, result: .failure(error))
                        } else {
                            let filename = savedName ?? photo.filename
                            let result: Result<String, any Error> = CameraPhoto.isSafeFilename(filename)
                                ? .success(filename)
                                : .failure(CameraTransferError.missingFile)
                            self?.finishDownload(id: transferID, result: result)
                        }
                    }
                }
                download?.updates = monitorDownload(id: transferID, update: progress)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.abortDownload(id: transferID, error: CancellationError())
            }
        }

        try Task.checkCancellation()
        let url = directory.appendingPathComponent(filename, isDirectory: false)
        guard FileManager.default.fileExists(atPath: url.path) else { throw CameraTransferError.missingFile }
        progress(1)
        return url
    }

    private func monitorDownload(id: UUID, update: @escaping @MainActor (Double?) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            let clock = ContinuousClock()
            var lastChange = clock.now
            var lastFraction: Double?
            while !Task.isCancelled, let self, let transfer = self.download, transfer.id == id {
                if let operation = transfer.operation, !operation.isIndeterminate {
                    let fraction = min(max(operation.fractionCompleted, 0), 0.99)
                    if fraction != lastFraction {
                        lastFraction = fraction
                        lastChange = clock.now
                        update(fraction)
                    }
                }
                if clock.now - lastChange > .seconds(90) {
                    self.abortDownload(id: id, error: CameraTransferError.timedOut)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func abortDownload(id: UUID, error: any Error) {
        guard let transfer = download, transfer.id == id else { return }
        transfer.operation?.cancel()
        finishDownload(id: id, result: .failure(error))
    }

    private func finishDownload(id: UUID, result: Result<String, any Error>) {
        guard let transfer = download, transfer.id == id else { return }
        download = nil
        transfer.updates?.cancel()
        transfer.continuation.resume(with: result)
    }
}

enum CameraTransferError: LocalizedError {
    case disconnected
    case missingPhoto
    case busy
    case missingFile
    case timedOut

    var errorDescription: String? {
        switch self {
        case .disconnected: "相机连接已断开。"
        case .missingPhoto: "存储卡上的照片已不可用。"
        case .busy: "相机正在传输另一张照片。"
        case .missingFile: "传输结束后未找到下载文件。"
        case .timedOut: "长时间未收到下载进度，传输超时。"
        }
    }
}
