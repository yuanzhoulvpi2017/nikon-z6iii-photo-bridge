import Foundation

enum CameraPhotoFormat: String, Sendable {
    case jpeg = "JPEG"
    case heif = "HEIF"
    case nef = "NEF"

    init?(filename: String) {
        switch (filename as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": self = .jpeg
        case "hif", "heif", "heic": self = .heif
        case "nef": self = .nef
        default: return nil
        }
    }
}

struct CameraPhoto: Identifiable, Equatable, Sendable {
    let id: String
    let filename: String
    let date: Date?
    let size: Int64
    let format: CameraPhotoFormat

    static func isSafeFilename(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }
}
