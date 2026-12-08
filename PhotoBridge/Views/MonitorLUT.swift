import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

struct MonitorLUT: Sendable {
    let id: UUID
    let title: String
    fileprivate let dimension: Int
    fileprivate let samples: Data
    fileprivate let inputScale: SIMD3<Double>
    fileprivate let inputBias: SIMD3<Double>

    func apply(to frame: CGImage) throws -> CGImage {
        let input = CIImage(cgImage: frame)
        let adjusted: CIImage
        if inputScale == SIMD3(repeating: 1) && inputBias == .zero {
            adjusted = input
        } else {
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = input
            matrix.rVector = CIVector(x: CGFloat(inputScale.x), y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: CGFloat(inputScale.y), z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: CGFloat(inputScale.z), w: 0)
            matrix.biasVector = CIVector(x: CGFloat(inputBias.x), y: CGFloat(inputBias.y), z: CGFloat(inputBias.z), w: 0)
            guard let output = matrix.outputImage else { throw MonitorLUTError.cannotRender }
            adjusted = output
        }

        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = adjusted
        filter.cubeDimension = Float(dimension)
        filter.cubeData = samples
        filter.colorSpace = MonitorLUTRenderer.colorSpace
        filter.extrapolate = false
        guard let output = filter.outputImage,
              let rendered = MonitorLUTRenderer.context.createCGImage(
                output, from: input.extent, format: .RGBA8, colorSpace: MonitorLUTRenderer.colorSpace
              ) else { throw MonitorLUTError.cannotRender }
        return rendered
    }
}

struct MonitorLUTPreset: Identifiable, Sendable {
    let id: UUID
    let title: String
}

@MainActor
final class MonitorLUTLibrary: ObservableObject {
    @Published private(set) var presets: [MonitorLUTPreset] = []
    @Published private(set) var activeLUT: MonitorLUT?
    @Published private(set) var isLoading = false

    private static let selectionKey = "wiredMonitor.lutID"
    private let store = MonitorLUTStore()
    private var entries: [MonitorLUTStore.Entry] = []
    private var didLoad = false

    func load() async {
        guard !didLoad, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        guard let stored = try? await store.list() else { return }
        entries = stored
        presets = stored.map(\.preset)
        didLoad = true

        guard let savedID = UserDefaults.standard.string(forKey: Self.selectionKey).flatMap(UUID.init(uuidString:)),
              let entry = entries.first(where: { $0.preset.id == savedID }) else { return }
        activeLUT = try? await store.read(entry)
    }

    func select(_ id: UUID?) async throws {
        guard !isLoading else { throw MonitorLUTError.busy }
        guard let id else {
            setActive(nil)
            return
        }
        guard activeLUT?.id != id else { return }
        guard let entry = entries.first(where: { $0.preset.id == id }) else { throw MonitorLUTError.fileUnavailable }

        isLoading = true
        defer { isLoading = false }
        let lut = try await store.read(entry)
        setActive(lut)
    }

    func importFile(at url: URL) async throws {
        guard !isLoading else { throw MonitorLUTError.busy }
        isLoading = true
        defer { isLoading = false }
        let (entry, lut) = try await store.importFile(at: url)
        entries.append(entry)
        entries.sort(by: MonitorLUTStore.isOrdered)
        presets = entries.map(\.preset)
        setActive(lut)
    }

    private func setActive(_ lut: MonitorLUT?) {
        activeLUT = lut
        if let lut {
            UserDefaults.standard.set(lut.id.uuidString, forKey: Self.selectionKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.selectionKey)
        }
    }
}

private enum MonitorLUTRenderer {
    // A display LUT is evaluated in the sRGB preview space.
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let context = CIContext(options: [.workingColorSpace: colorSpace, .cacheIntermediates: false])
}

private actor MonitorLUTStore {
    struct Entry: Sendable {
        let preset: MonitorLUTPreset
        let url: URL
    }

    private static let maximumFileBytes = 32 * 1024 * 1024

    func list() throws -> [Entry] {
        let directory = try folder()
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles
        )
        return files.compactMap { file -> Entry? in
            guard file.pathExtension.lowercased() == "cube",
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else { return nil }
            let name = file.deletingPathExtension().lastPathComponent
            guard let id = UUID(uuidString: String(name.prefix(36))), name.dropFirst(36).hasPrefix("--") else { return nil }
            let title = String(name.dropFirst(38))
            guard !title.isEmpty else { return nil }
            return Entry(preset: MonitorLUTPreset(id: id, title: title), url: file)
        }
        .sorted(by: Self.isOrdered)
    }

    nonisolated static func isOrdered(_ lhs: Entry, _ rhs: Entry) -> Bool {
        let order = lhs.preset.title.localizedStandardCompare(rhs.preset.title)
        if order == .orderedSame { return lhs.preset.id.uuidString < rhs.preset.id.uuidString }
        return order == .orderedAscending
    }

    func read(_ entry: Entry) throws -> MonitorLUT {
        let data = try Self.readRegularFile(at: entry.url)
        return try MonitorCubeFile.parse(data, id: entry.preset.id, fallbackTitle: entry.preset.title)
    }

    func importFile(at url: URL) throws -> (Entry, MonitorLUT) {
        guard url.isFileURL, url.pathExtension.lowercased() == "cube" else { throw MonitorLUTError.fileType }
        let data = try Self.readPickedFile(at: url)
        let lut = try MonitorCubeFile.parse(data, id: UUID(), fallbackTitle: url.deletingPathExtension().lastPathComponent)
        let file = try folder().appendingPathComponent(lut.id.uuidString + "--" + lut.title + ".cube")
        // The UUID gives each import a new path in app-owned storage.
        try data.write(to: file, options: .atomic)
        let entry = Entry(preset: MonitorLUTPreset(id: lut.id, title: lut.title), url: file)
        return (entry, lut)
    }

    private func folder() throws -> URL {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let folder = directory.appendingPathComponent("MonitorLUTs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func readPickedFile(at url: URL) throws -> Data {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var result: Result<Data, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { resolvedURL in
            result = Result { try readRegularFile(at: resolvedURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw MonitorLUTError.fileUnavailable }
        return try result.get()
    }

    private static func readRegularFile(at url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true else { throw MonitorLUTError.fileUnavailable }
        if let size = info.fileSize, size > maximumFileBytes { throw MonitorLUTError.fileTooLarge }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(256 * 1024, maximumFileBytes + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= maximumFileBytes else { throw MonitorLUTError.fileTooLarge }
        }
        return data
    }
}

private enum MonitorCubeFile {
    static func parse(_ data: Data, id: UUID, fallbackTitle: String) throws -> MonitorLUT {
        guard var text = String(data: data, encoding: .utf8) else { throw MonitorLUTError.invalidText }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        var dimension: Int?
        var title: String?
        var minimum: SIMD3<Double>?
        var maximum: SIMD3<Double>?
        var uniformRange: SIMD2<Double>?
        var samples: [Float] = []
        var expectedValues = 0

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.drop(while: \.isWhitespace)
            guard let directive = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).first,
                  !directive.hasPrefix("#") else { continue }
            if directive == "TITLE" {
                let value = line.dropFirst(directive.count).drop(while: \.isWhitespace).prefix(256)
                if value.first == "\"" {
                    title = String(value.dropFirst().prefix(while: { $0 != "\"" }))
                } else {
                    title = String(value.prefix(while: { $0 != "#" }))
                }
                continue
            }

            let fields = line.prefix(while: { $0 != "#" }).split(maxSplits: 4, whereSeparator: \.isWhitespace)
            switch fields.first {
            case "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE":
                throw MonitorLUTError.unsupportedTable
            case "LUT_3D_SIZE":
                guard dimension == nil, fields.count == 2,
                      let size = Int(fields[1]), (2...65).contains(size) else { throw MonitorLUTError.invalidDimension }
                dimension = size
                expectedValues = size * size * size * 4
                samples.reserveCapacity(expectedValues)
            case "DOMAIN_MIN":
                guard minimum == nil else { throw MonitorLUTError.invalidDomain }
                minimum = try domainVector(fields)
            case "DOMAIN_MAX":
                guard maximum == nil else { throw MonitorLUTError.invalidDomain }
                maximum = try domainVector(fields)
            case "LUT_3D_INPUT_RANGE":
                guard uniformRange == nil, fields.count == 3,
                      let lower = Double(fields[1]), let upper = Double(fields[2]) else { throw MonitorLUTError.invalidDomain }
                uniformRange = SIMD2(lower, upper)
            default:
                guard dimension != nil, fields.count == 3, samples.count < expectedValues,
                      let red = Float(fields[0]), let green = Float(fields[1]), let blue = Float(fields[2]),
                      red.isFinite, green.isFinite, blue.isFinite else { throw MonitorLUTError.invalidTable }
                samples.append(red)
                samples.append(green)
                samples.append(blue)
                samples.append(1)
            }
        }
        guard let dimension else { throw MonitorLUTError.invalidDimension }
        guard samples.count == expectedValues else { throw MonitorLUTError.invalidTable }

        let lower = minimum ?? SIMD3(repeating: uniformRange?.x ?? 0)
        let upper = maximum ?? SIMD3(repeating: uniformRange?.y ?? 1)
        if let uniformRange, lower != SIMD3(repeating: uniformRange.x) || upper != SIMD3(repeating: uniformRange.y) {
            throw MonitorLUTError.invalidDomain
        }
        guard (0..<3).allSatisfy({ lower[$0].isFinite && upper[$0].isFinite && lower[$0] < upper[$0] }) else {
            throw MonitorLUTError.invalidDomain
        }
        let scale = SIMD3(repeating: 1) / (upper - lower)
        let bias = -lower * scale
        guard (0..<3).allSatisfy({ Float(scale[$0]).isNormal && Float(bias[$0]).isFinite }) else {
            throw MonitorLUTError.invalidDomain
        }
        let name = cleanTitle(title ?? "") ?? cleanTitle(fallbackTitle) ?? "LUT"
        return MonitorLUT(
            id: id, title: name, dimension: dimension, samples: samples.withUnsafeBytes { Data($0) },
            inputScale: scale, inputBias: bias
        )
    }

    private static func domainVector(_ fields: [Substring]) throws -> SIMD3<Double> {
        guard fields.count == 4,
              let red = Double(fields[1]), let green = Double(fields[2]), let blue = Double(fields[3]) else {
            throw MonitorLUTError.invalidDomain
        }
        return SIMD3(red, green, blue)
    }

    private static func cleanTitle(_ title: String) -> String? {
        let prohibited = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let clean = title.components(separatedBy: prohibited).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var name = ""
        for character in clean {
            guard name.utf8.count + String(character).utf8.count <= 120 else { break }
            name.append(character)
        }
        return name.isEmpty ? nil : name
    }
}

private enum MonitorLUTError: LocalizedError {
    case fileType, fileUnavailable, fileTooLarge, invalidText, unsupportedTable
    case invalidDimension, invalidDomain, invalidTable, cannotRender, busy

    var errorDescription: String? {
        switch self {
        case .fileType: "请选择扩展名为 .cube 的文件。"
        case .fileUnavailable: "无法读取这个 LUT 文件。"
        case .fileTooLarge: "这个 LUT 文件超过 32 MB。"
        case .invalidText: "无法读取 .cube 文件内容。请使用 UTF-8 文本格式。"
        case .unsupportedTable: "请选择纯 3D .cube LUT。此文件包含 1D 色彩表。"
        case .invalidDimension: "无法读取 LUT_3D_SIZE。支持每边 2 到 65 个采样点。"
        case .invalidDomain: "LUT 的输入范围无效。"
        case .invalidTable: "LUT 采样数据不完整或格式无效。"
        case .cannotRender: "无法在当前取景画面上应用这个 LUT。"
        case .busy: "正在读取 LUT，请稍等。"
        }
    }
}
