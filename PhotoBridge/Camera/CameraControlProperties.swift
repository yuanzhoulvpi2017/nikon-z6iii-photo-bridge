import Foundation

struct CameraControlOption: Identifiable {
    let id: Int
    let title: String
    let isSelected: Bool
}

struct CameraControlSetting: Identifiable {
    let id: UInt16
    let title: String
    let value: String
    let options: [CameraControlOption]
    var limitation: String?

    var canWrite: Bool { !options.isEmpty }
}

struct CameraControlProperty {
    enum Format {
        case raw
        case aperture
        case shutter
        case exposureBias
        case iso
        case imageSize
        case labels([Int64: String])
    }

    let id: UInt16
    let title: String
    let format: Format
    var nikonCode: UInt32?
    var unavailableMessage = "相机当前未报告该参数。"

    // Standard PTP property IDs and the Nikon Z extensions documented by libgphoto2.
    static let supportedSettings: [Self] = [
        .init(id: 0x500D, title: "快门速度", format: .shutter, nikonCode: 0xD100),
        .init(id: 0x5007, title: "光圈", format: .aperture),
        .init(id: 0x500F, title: "ISO", format: .iso),
        .init(id: 0x5010, title: "曝光补偿", format: .exposureBias),
        .init(id: 0x5005, title: "白平衡", format: .labels([
            1: "手动", 2: "自动", 3: "单次自动", 4: "晴天", 5: "荧光灯", 6: "白炽灯", 7: "闪光灯",
            0x8010: "阴天", 0x8011: "背阴", 0x8012: "选择色温", 0x8013: "手动预设",
            0x8014: "关闭", 0x8015: "闪光灯", 0x8016: "自然光自动适应"
        ])),
        .init(id: 0x500B, title: "测光", format: .labels([
            1: "平均测光", 2: "中央重点测光", 3: "矩阵测光", 4: "点测光", 0x8010: "亮部重点测光"
        ])),
        .init(id: 0x500A, title: "对焦模式", format: .labels([1: "手动对焦", 2: "自动对焦", 3: "自动微距"]), nikonCode: 0xD061),
        .init(id: 0x501C, title: "AF 区域", format: .raw, nikonCode: 0xD05D),
        .init(id: 0x5003, title: "图像尺寸", format: .imageSize),
        .init(id: 0x5004, title: "画质", format: .raw),
        .init(id: 0xD138, title: "减震", format: .raw, nikonCode: 0xD138),
        .init(id: 0xD140, title: "优化校准", format: .raw, nikonCode: 0xD200),
        .init(id: 0xFFFF, title: "色调模式", format: .labels([0: "SDR", 2: "HLG"]), nikonCode: 0x0001_D01C,
              unavailableMessage: "当前连接未提供可识别的 SDR / HLG 读写参数。")
    ]

    func deviceCode(in properties: Set<UInt32>, isNikon: Bool) -> UInt32? {
        if isNikon, let nikonCode, properties.contains(nikonCode) { return nikonCode }
        let standardCode = UInt32(id)
        guard id != 0xFFFF, (id < 0xD000 || isNikon), properties.contains(standardCode) else { return nil }
        return standardCode
    }

    func display(_ value: PTPValue, code: UInt32, camera: PTPDeviceInfo?) -> String {
        if case let .string(string) = value {
            if case .imageSize = format { return Self.imageSizeLabel(string) }
            return string.isEmpty ? "—" : string
        }
        guard let number = value.integer else {
            if case let .unsigned(raw) = value { return "机身代码 \(raw)" }
            return "—"
        }

        if let camera, Self.isNikon(camera) {
            if code == 0x500A, let focusMode = Self.nikonStandardFocusMode[number] {
                return focusMode
            }
            if Self.isZ6III(camera), let label = Self.z6IIILabel(for: number, code: code) {
                return label
            }
        }

        switch format {
        case .aperture where number > 0 && number != Int64(UInt16.max):
            return "f/\((Double(number) / 100).formatted(.number.precision(.fractionLength(0...2))))"
        case .aperture:
            return "—"
        case .shutter where code == 0xD100:
            return Self.nikonShutter(number)
        case .shutter where number > 0 && number != Int64(UInt32.max):
            return Self.shutter(Double(number) / 10_000)
        case .shutter:
            return "—"
        case .exposureBias:
            let ev = (Double(number) / 1_000).formatted(.number.sign(strategy: .always(includingZero: false)).precision(.fractionLength(1...2)))
            return "\(ev) EV"
        case .iso:
            return "ISO \(number)"
        case .labels(let labels) where code == UInt32(id) || code == 0x0001_D01C:
            return labels[number] ?? "机身代码 \(number)"
        case .labels, .raw, .imageSize:
            return "机身代码 \(number)"
        }
    }

    private static func z6IIILabel(for value: Int64, code: UInt32) -> String? {
        switch code {
        case 0x5004: z6IIIQuality[value]
        case 0xD05D, 0x501C: z6IIIAutofocusArea[value]
        case 0xD061: z6IIIFocusMode[value]
        case 0xD138: z6IIIVibrationReduction[value]
        case 0xD200 where (201...209).contains(value): "自定义插槽 C-\(value - 200)"
        case 0xD200: z6IIIPictureControl[value]
        default: nil
        }
    }

    // The Z6III uses the same quality codes for JPEG in SDR and HEIF in HLG.
    private static let z6IIIQuality: [Int64: String] = [
        0x00: "JPEG/HEIF 基本", 0x01: "JPEG/HEIF 基本★",
        0x02: "JPEG/HEIF 标准", 0x03: "JPEG/HEIF 标准★",
        0x04: "JPEG/HEIF 精细", 0x05: "JPEG/HEIF 精细★",
        0x07: "RAW",
        0x08: "RAW + JPEG/HEIF 基本", 0x09: "RAW + JPEG/HEIF 基本★",
        0x0A: "RAW + JPEG/HEIF 标准", 0x0B: "RAW + JPEG/HEIF 标准★",
        0x0C: "RAW + JPEG/HEIF 精细", 0x0D: "RAW + JPEG/HEIF 精细★"
    ]

    private static let nikonStandardFocusMode: [Int64: String] = [
        0x8010: "AF-S", 0x8011: "AF-C", 0x8012: "AF-A", 0x8013: "AF-F"
    ]

    // The still-photo vendor descriptors use a different value table from standard PTP FocusMode.
    // Reference: OpenZCine's stillFocusModeD061 and stillFocusArea decoders.
    private static let z6IIIFocusMode: [Int64: String] = [
        0: "AF-S", 1: "AF-C", 2: "AF-F", 3: "MF（镜头）", 4: "MF", 5: "AF-A"
    ]

    private static let z6IIIAutofocusArea: [Int64: String] = [
        0x0002: "动态区域 AF (S)",
        0x8010: "单点 AF", 0x8011: "自动区域 AF", 0x8012: "3D 跟踪",
        0x8013: "动态区域 AF (M)", 0x8014: "动态区域 AF (L)", 0x8017: "微点 AF",
        0x8018: "宽区域 AF (S)", 0x8019: "宽区域 AF (L)",
        0x801E: "宽区域 AF (C1)", 0x801F: "宽区域 AF (C2)", 0x8033: "对象跟踪 AF"
    ]

    private static let z6IIIVibrationReduction: [Int64: String] = [
        0: "关闭", 1: "标准", 2: "运动"
    ]

    // Nikon ActivePicCtrlItem values as decoded by OpenZCine. Custom names require a separate read.
    private static let z6IIIPictureControl: [Int64: String] = [
        1: "标准", 2: "自然", 3: "鲜艳", 4: "单色", 5: "人像", 6: "风景", 7: "平面",
        8: "自动", 9: "平面单色", 10: "深色调单色", 11: "丰富色调人像",
        101: "梦幻", 102: "清晨", 103: "流行", 104: "星期天", 105: "低沉",
        106: "戏剧", 107: "静寂", 108: "漂白", 109: "忧郁", 110: "纯净",
        111: "牛仔布", 112: "玩具", 113: "棕褐色", 114: "蓝色", 115: "红色",
        116: "粉色", 117: "木炭", 118: "石墨", 119: "双色", 120: "黑碳"
    ]

    private static func imageSizeLabel(_ value: String) -> String {
        let size = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch size.uppercased() {
        case "L", "SIZE L": return "大（L）"
        case "M", "SIZE M": return "中（M）"
        case "S", "SIZE S": return "小（S）"
        case "": return "—"
        default:
            let dimensions = size.split(whereSeparator: { $0 == "x" || $0 == "X" || $0 == "×" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard dimensions.count == 2, dimensions.allSatisfy({ Int($0).map { $0 > 0 } == true }) else {
                return size
            }
            return dimensions.joined(separator: " × ")
        }
    }

    private static func isNikon(_ camera: PTPDeviceInfo) -> Bool {
        ["NIKON", "NIKONCORP", "NIKONCORPORATION"].contains(normalizedDeviceName(camera.manufacturer))
    }

    private static func isZ6III(_ camera: PTPDeviceInfo) -> Bool {
        ["Z6III", "Z63", "NIKONZ6III", "NIKONZ63", "NIKONDSCZ6III", "NIKONDSCZ63"]
            .contains(normalizedDeviceName(camera.model))
    }

    private static func normalizedDeviceName(_ value: String) -> String {
        value.decomposedStringWithCompatibilityMapping.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    static func lensLabel(id: PTPValue?, focalLength: PTPPropertyDescriptor?, camera: PTPDeviceInfo) -> String {
        if case let .string(name) = id {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.allSatisfy(\.isNumber) { return trimmed }
        }

        let current = validFocalLength(focalLength?.value)
        let bounds = focalLength?.range.flatMap { range -> ClosedRange<Int64>? in
            guard let minimum = validFocalLength(range.minimum),
                  let maximum = validFocalLength(range.maximum), minimum <= maximum else { return nil }
            return minimum...maximum
        }

        // Nikon's PTP LensID (0xD0E0) and focal range (0x5008) are reported together in libgphoto2's nikon-z7.txt.
        // ExifTool's Nikon Z LensID table identifies 31 as NIKKOR Z 24-120mm f/4 S. Keep this lookup on the Z6III,
        // and disregard it when the camera reports a different focal range.
        let zoomRange: ClosedRange<Int64> = 2_400...12_000
        if isNikon(camera), isZ6III(camera), id?.integer == 31,
           bounds.map({ $0 == zoomRange }) ?? true, current.map(zoomRange.contains) ?? true {
            return "NIKKOR Z 24–120mm f/4 S"
        }

        if let bounds, bounds.lowerBound != bounds.upperBound {
            return "\(millimeters(bounds.lowerBound))–\(millimeters(bounds.upperBound)) mm"
        }
        if let length = current ?? bounds?.lowerBound { return "\(millimeters(length)) mm" }
        return id == nil ? "相机未返回" : "型号未识别"
    }

    private static func validFocalLength(_ value: PTPValue?) -> Int64? {
        guard let length = value?.integer, length > 0, length < Int64(UInt32.max) else { return nil }
        return length
    }

    private static func millimeters(_ hundredths: Int64) -> String {
        (Double(hundredths) / 100).formatted(.number.precision(.fractionLength(0...2)))
    }

    static func selectableValues(for descriptor: PTPPropertyDescriptor) -> [PTPValue] {
        if !descriptor.choices.isEmpty { return descriptor.choices }
        guard let range = descriptor.range,
              let minimum = range.minimum.integer, let maximum = range.maximum.integer,
              let step = range.step.integer, step > 0, maximum >= minimum else { return [] }
        let (distance, overflow) = maximum.subtractingReportingOverflow(minimum)
        guard !overflow, distance / step < 256 else { return [] }
        return (0...Int(distance / step)).map { index in
            let number = minimum + Int64(index) * step
            if case .unsigned = range.minimum, let unsigned = UInt64(exactly: number) {
                return .unsigned(unsigned)
            }
            return .signed(number)
        }
    }

    private static func nikonShutter(_ number: Int64) -> String {
        switch number {
        case 0xFFFFFFFF: return "B 门"
        case 0xFFFFFFFE: return "X 同步"
        case 0xFFFFFFFD: return "T 门"
        default:
            let numerator = number >> 16
            let denominator = number & 0xFFFF
            guard numerator > 0, denominator > 0 else { return "—" }
            if numerator == 1, denominator > 1 { return "1/\(denominator) 秒" }
            return shutter(Double(numerator) / Double(denominator))
        }
    }

    private static func shutter(_ seconds: Double) -> String {
        if seconds < 0.3 { return "1/\(Int((1 / seconds).rounded())) 秒" }
        return "\(seconds.formatted(.number.precision(.fractionLength(0...2)))) 秒"
    }
}
