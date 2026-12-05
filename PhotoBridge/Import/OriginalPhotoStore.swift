import Foundation

struct ImportedFile: Identifiable {
    var id: URL { url }
    let url: URL
    var filename: String { url.lastPathComponent }
    let size: Int64
    let date: Date?
}

struct OriginalPhotoStore {
    private let manager = FileManager.default
    private let fileKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey]
    private let directory: URL

    init(directory: URL = URL.documentsDirectory.appendingPathComponent("Imports", isDirectory: true)) {
        self.directory = directory
    }

    func list() throws -> [ImportedFile] {
        try ensureLibraryExists()
        let urls = try manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(fileKeys),
            options: .skipsHiddenFiles
        )
        return urls.compactMap { url -> ImportedFile? in
            guard CameraPhotoFormat(filename: url.lastPathComponent) != nil,
                  let values = try? url.resourceValues(forKeys: fileKeys),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let size = values.fileSize, size > 0 else { return nil }
            return ImportedFile(url: url, size: Int64(size), date: values.creationDate)
        }.sorted { first, second in
            let firstDate = first.date ?? .distantPast
            let secondDate = second.date ?? .distantPast
            if firstDate != secondDate { return firstDate > secondDate }
            return first.filename.localizedStandardCompare(second.filename) == .orderedAscending
        }
    }

    func makeStagingDirectory() throws -> URL {
        let folder = manager.temporaryDirectory.appendingPathComponent("PhotoBridge-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    func removeStagingDirectory(_ folder: URL) {
        try? manager.removeItem(at: folder)
    }

    func commit(_ source: URL, in staging: URL, originalFilename: String, expectedSize: Int64) throws -> ImportedFile {
        guard source.isFileURL,
              source.standardizedFileURL.deletingLastPathComponent().path == staging.standardizedFileURL.path,
              CameraPhoto.isSafeFilename(originalFilename),
              CameraPhotoFormat(filename: originalFilename) != nil else {
            throw StorageError.invalidDownload
        }

        let values = try source.resourceValues(forKeys: fileKeys)
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size > 0 else { throw StorageError.invalidDownload }
        guard expectedSize <= 0 || Int64(size) == expectedSize else {
            throw StorageError.incompleteDownload
        }

        try ensureLibraryExists()
        let name = (originalFilename as NSString).deletingPathExtension
        let ext = (originalFilename as NSString).pathExtension
        var copyNumber = 1
        while true {
            let filename = copyNumber == 1 ? originalFilename : "\(name) (\(copyNumber)).\(ext)"
            let destination = directory.appendingPathComponent(filename, isDirectory: false)
            do {
                try manager.moveItem(at: source, to: destination)
                return ImportedFile(url: destination, size: Int64(size), date: values.creationDate)
            } catch CocoaError.fileWriteFileExists {
                copyNumber += 1
            }
        }
    }

    private func ensureLibraryExists() throws {
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private enum StorageError: LocalizedError {
        case invalidDownload
        case incompleteDownload

        var errorDescription: String? {
            switch self {
            case .invalidDownload: "未收到有效的原图文件。"
            case .incompleteDownload: "收到的文件大小与相机报告的大小不一致，请重新导入。"
            }
        }
    }
}
