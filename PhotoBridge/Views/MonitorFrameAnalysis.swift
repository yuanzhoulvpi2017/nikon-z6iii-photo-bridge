import Combine
import CoreGraphics
import Foundation

struct MonitorAnalysisOptions: Equatable, Sendable {
    var histogram = false
    var waveform = false
    var zebras = false
    var zebraThreshold = 95
    var focusPeaking = false
    var falseColor = false
    var measureAfterLUT = false

    var isEnabled: Bool { histogram || waveform || zebras || focusPeaking || falseColor }
}

struct MonitorWaveform: Sendable {
    let columns: Int
    let levels: Int
    // Counts are row-major from darkest to brightest. The display image puts white at the top.
    let counts: [Int]
    let image: CGImage?
}

struct MonitorFalseColorBand: Identifiable, Sendable {
    let lowerPercent: Int
    let upperPercent: Int
    let rgb: SIMD3<UInt8>

    var id: Int { lowerPercent }

    static let bands = [
        Self(lowerPercent: 0, upperPercent: 5, rgb: SIMD3(106, 73, 182)),
        Self(lowerPercent: 5, upperPercent: 20, rgb: SIMD3(62, 109, 214)),
        Self(lowerPercent: 20, upperPercent: 45, rgb: SIMD3(100, 113, 131)),
        Self(lowerPercent: 45, upperPercent: 65, rgb: SIMD3(75, 180, 128)),
        Self(lowerPercent: 65, upperPercent: 85, rgb: SIMD3(229, 208, 98)),
        Self(lowerPercent: 85, upperPercent: 95, rgb: SIMD3(251, 157, 69)),
        Self(lowerPercent: 95, upperPercent: 100, rgb: SIMD3(241, 78, 72))
    ]
}

struct MonitorFrameAnalysis: Sendable {
    let frame: CGImage
    let histogram: [Int]
    let waveform: MonitorWaveform?
    let falseColor: CGImage?
    let overlay: CGImage?

    fileprivate static func analyze(
        frame: CGImage,
        source: CGImage,
        options: MonitorAnalysisOptions
    ) -> MonitorFrameAnalysis {
        let unmarked = MonitorFrameAnalysis(frame: frame, histogram: [], waveform: nil, falseColor: nil, overlay: nil)
        guard options.isEnabled else { return unmarked }

        let dimensionLimit = 384
        let scale = min(1, Double(dimensionLimit) / Double(max(frame.width, frame.height)))
        let width = max(1, Int((Double(frame.width) * scale).rounded()))
        let height = max(1, Int((Double(frame.height) * scale).rounded()))
        let rowBytes = width * 4
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return unmarked }

        let measurementFrame = options.measureAfterLUT ? frame : source
        let exposureLuma = options.histogram || options.waveform || options.zebras || options.falseColor
            ? sampleLuma(measurementFrame, width: width, height: height, space: colorSpace, format: format)
            : nil
        let focusLuma: [UInt8]?
        if options.focusPeaking {
            // Detect edges in the input preview so a look can't create or hide them.
            let sharedLuma = measurementFrame === source ? exposureLuma : nil
            focusLuma = sharedLuma ?? sampleLuma(source, width: width, height: height, space: colorSpace, format: format)
        } else {
            focusLuma = nil
        }
        var histogram: [Int] = []
        if options.histogram, let exposureLuma {
            histogram = [Int](repeating: 0, count: 64)
            for level in exposureLuma { histogram[Int(level) >> 2] += 1 }
        }
        let waveform: MonitorWaveform?
        if options.waveform, let exposureLuma {
            waveform = makeWaveform(exposureLuma, width: width, space: colorSpace, format: format)
        } else {
            waveform = nil
        }
        let falseColor: CGImage?
        if options.falseColor, let exposureLuma {
            falseColor = makeFalseColor(exposureLuma, width: width, height: height, space: colorSpace, format: format)
        } else {
            falseColor = nil
        }
        guard options.zebras || options.focusPeaking else {
            return MonitorFrameAnalysis(frame: frame, histogram: histogram, waveform: waveform,
                                        falseColor: falseColor, overlay: nil)
        }

        var rgba = [UInt8](repeating: 0, count: rowBytes * height)
        var hasMarks = false
        let zebraLimit = max(0, min(100, options.zebraThreshold)) * 255
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let pixel = index * 4
                if let focusLuma, x > 0, y > 0, x + 1 < width, y + 1 < height,
                   hasStrongEdge(focusLuma, at: index, rowWidth: width) {
                    rgba[pixel] = 36
                    rgba[pixel + 1] = 210
                    rgba[pixel + 2] = 85
                    rgba[pixel + 3] = 220
                    hasMarks = true
                } else if options.zebras, let exposureLuma, Int(exposureLuma[index]) * 100 >= zebraLimit {
                    if ((x + y) % 8) < 4 {
                        rgba[pixel + 3] = 180
                    } else {
                        rgba[pixel] = 112
                        rgba[pixel + 1] = 112
                        rgba[pixel + 2] = 112
                        rgba[pixel + 3] = 112
                    }
                    hasMarks = true
                }
            }
        }
        let overlay = hasMarks ? makeImage(rgba, width: width, height: height, space: colorSpace, format: format) : nil
        return MonitorFrameAnalysis(frame: frame, histogram: histogram, waveform: waveform,
                                    falseColor: falseColor, overlay: overlay)
    }

    private static func makeWaveform(
        _ luma: [UInt8],
        width: Int,
        space: CGColorSpace,
        format: UInt32
    ) -> MonitorWaveform {
        let columns = min(width, 96)
        let levels = 64
        var counts = [Int](repeating: 0, count: columns * levels)
        for index in luma.indices {
            let column = (index % width) * columns / width
            let level = Int(luma[index]) * levels / 256
            counts[level * columns + column] += 1
        }

        let peak = max(1, counts.max() ?? 0)
        var rgba = [UInt8](repeating: 0, count: counts.count * 4)
        for index in counts.indices where counts[index] > 0 {
            let row = levels - 1 - index / columns
            let pixel = (row * columns + index % columns) * 4
            let alpha = UInt8(54 + Int(201 * sqrt(Double(counts[index]) / Double(peak))))
            rgba[pixel] = alpha
            rgba[pixel + 1] = alpha
            rgba[pixel + 2] = alpha
            rgba[pixel + 3] = alpha
        }
        let image = makeImage(rgba, width: columns, height: levels, space: space, format: format)
        return MonitorWaveform(columns: columns, levels: levels, counts: counts, image: image)
    }

    private static let falseColorTable = (0...255).map { level in
        let bands = MonitorFalseColorBand.bands
        return (bands.first { level * 100 < $0.upperPercent * 255 } ?? bands[bands.count - 1]).rgb
    }

    private static func makeFalseColor(
        _ luma: [UInt8],
        width: Int,
        height: Int,
        space: CGColorSpace,
        format: UInt32
    ) -> CGImage? {
        var rgba = [UInt8](repeating: 255, count: luma.count * 4)
        for index in luma.indices {
            let color = falseColorTable[Int(luma[index])]
            let pixel = index * 4
            rgba[pixel] = color.x
            rgba[pixel + 1] = color.y
            rgba[pixel + 2] = color.z
        }
        return makeImage(rgba, width: width, height: height, space: space, format: format)
    }

    private static func makeImage(
        _ rgba: [UInt8],
        width: Int,
        height: Int,
        space: CGColorSpace,
        format: UInt32
    ) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: format),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    private static func sampleLuma(
        _ frame: CGImage,
        width: Int,
        height: Int,
        space: CGColorSpace,
        format: UInt32
    ) -> [UInt8]? {
        let rowBytes = width * 4
        var rgba = [UInt8](repeating: 0, count: rowBytes * height)
        let didDraw = rgba.withUnsafeMutableBytes { pixels -> Bool in
            guard let context = CGContext(
                data: pixels.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: rowBytes, space: space, bitmapInfo: format
            ) else { return false }
            context.interpolationQuality = .low
            context.setBlendMode(.copy)
            context.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard didDraw else { return nil }

        // Rec.709 weights applied to the sRGB-encoded preview, expressed as relative Y′.
        var luma = [UInt8](repeating: 0, count: width * height)
        for index in luma.indices {
            let pixel = index * 4
            let level = 2126 * Int(rgba[pixel]) + 7152 * Int(rgba[pixel + 1]) + 722 * Int(rgba[pixel + 2])
            luma[index] = UInt8((level + 5000) / 10000)
        }
        return luma
    }

    private static func hasStrongEdge(_ luma: [UInt8], at index: Int, rowWidth: Int) -> Bool {
        let above = index - rowWidth
        let below = index + rowWidth
        let upperLeft = Int(luma[above - 1])
        let upperRight = Int(luma[above + 1])
        let lowerLeft = Int(luma[below - 1])
        let lowerRight = Int(luma[below + 1])
        let horizontal = upperRight + 2 * Int(luma[index + 1]) + lowerRight
            - upperLeft - 2 * Int(luma[index - 1]) - lowerLeft
        let vertical = lowerLeft + 2 * Int(luma[below]) + lowerRight
            - upperLeft - 2 * Int(luma[above]) - upperRight
        return abs(horizontal) + abs(vertical) >= 224
    }
}

@MainActor
final class MonitorAnalyzer: ObservableObject {
    @Published private(set) var result: MonitorFrameAnalysis?
    @Published private(set) var errorMessage: String?

    private var revision: UInt64 = 0
    private var requestedOptions = MonitorAnalysisOptions()
    private var requestedLUT: MonitorLUT?
    private var latestFrame: CGImage?
    private var pendingFrame: CGImage?
    private var isAnalyzing = false

    func update(frame: CGImage, options: MonitorAnalysisOptions, lut: MonitorLUT? = nil) {
        guard options.isEnabled || lut != nil else {
            reset()
            return
        }
        if requestedOptions == options && requestedLUT?.id == lut?.id {
            guard latestFrame !== frame else { return }
        } else {
            revision &+= 1
            requestedOptions = options
            requestedLUT = lut
            if result != nil { result = nil }
            if errorMessage != nil { errorMessage = nil }
        }
        latestFrame = frame
        pendingFrame = frame
        analyzePendingFrame()
    }

    func reset() {
        guard latestFrame != nil else { return }
        revision &+= 1
        requestedOptions = MonitorAnalysisOptions()
        requestedLUT = nil
        latestFrame = nil
        pendingFrame = nil
        if result != nil { result = nil }
        if errorMessage != nil { errorMessage = nil }
    }

    private func analyzePendingFrame() {
        guard !isAnalyzing, let frame = pendingFrame else { return }
        pendingFrame = nil
        isAnalyzing = true
        let options = requestedOptions
        let lut = requestedLUT
        let analysisRevision = revision

        // Let one analysis finish and replace the queued frame with the newest one.
        Task.detached(priority: .userInitiated) { [weak self] in
            let preview: CGImage
            let errorMessage: String?
            do {
                preview = try lut?.apply(to: frame) ?? frame
                errorMessage = nil
            } catch {
                preview = frame
                errorMessage = error.localizedDescription
            }
            let analysis = MonitorFrameAnalysis.analyze(frame: preview, source: frame, options: options)
            await self?.complete(analysis, errorMessage: errorMessage, revision: analysisRevision)
        }
    }

    private func complete(_ analysis: MonitorFrameAnalysis, errorMessage: String?, revision analysisRevision: UInt64) {
        isAnalyzing = false
        if revision == analysisRevision {
            result = analysis
            if self.errorMessage != errorMessage { self.errorMessage = errorMessage }
        }
        analyzePendingFrame()
    }
}
