import Foundation
import Photos
import UniformTypeIdentifiers

struct SystemPhotoLibrary {
    func saveOriginal(_ file: ImportedFile, originalFilename: String, captureDate: Date?) async throws {
        try Task.checkCancellation()
        let currentStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        let status: PHAuthorizationStatus
        if currentStatus == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        } else {
            status = currentStatus
        }

        switch status {
        case .authorized, .limited:
            break
        case .restricted:
            throw LibraryError.restricted
        case .notDetermined, .denied:
            throw LibraryError.permissionDenied
        @unknown default:
            throw LibraryError.permissionDenied
        }
        try Task.checkCancellation()

        let originalURL = file.url
        let isNikonHEIF = originalURL.pathExtension.lowercased() == "hif"
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                if let captureDate { request.creationDate = captureDate }

                let options = PHAssetResourceCreationOptions()
                options.originalFilename = originalFilename
                options.shouldMoveFile = false
                if isNikonHEIF {
                    if #available(iOS 26, *) {
                        options.contentType = .heif
                    } else {
                        options.uniformTypeIdentifier = UTType.heif.identifier
                    }
                }
                request.addResource(with: .photo, fileURL: originalURL, options: options)
            }
        } catch let error as PHPhotosError {
            switch error.code {
            case .accessRestricted:
                throw LibraryError.restricted
            case .accessUserDenied:
                throw LibraryError.permissionDenied
            case .invalidResource:
                throw LibraryError.saveFailed("系统照片暂时无法识别这份原文件。")
            case .notEnoughSpace:
                throw LibraryError.saveFailed("iPhone 储存空间不足。")
            default:
                throw LibraryError.saveFailed(error.localizedDescription)
            }
        } catch {
            throw LibraryError.saveFailed(error.localizedDescription)
        }
    }

    private enum LibraryError: LocalizedError {
        case restricted
        case permissionDenied
        case saveFailed(String)

        var errorDescription: String? {
            switch self {
            case .restricted:
                "系统限制了影桥添加照片。"
            case .permissionDenied:
                "未获准添加到系统照片。可以在设置中允许影桥添加照片。"
            case .saveFailed(let reason):
                "未能保存到系统照片。\(reason)"
            }
        }
    }
}
