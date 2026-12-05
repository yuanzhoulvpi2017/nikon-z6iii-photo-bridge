import Foundation

enum PTPError: LocalizedError {
    case disconnected
    case busy
    case timedOut
    case invalidCommand
    case malformedData
    case unsupportedDataType(UInt16)
    case invalidValue
    case response(UInt16)

    var errorDescription: String? {
        switch self {
        case .disconnected: "相机会话已断开。"
        case .busy: "相机仍在处理上一条命令。"
        case .timedOut: "等待相机返回结果超时。若相机持续忙碌，请重新连接。"
        case .invalidCommand: "相机命令参数无效。"
        case .malformedData: "相机返回了无法解析的数据。"
        case .unsupportedDataType(let type):
            "暂不支持相机返回的数值类型（\(String(format: "0x%04X", type))）。"
        case .invalidValue: "这个设置值不适用于当前相机。"
        case .response(let code):
            switch code {
            case 0x2003: "相机报告会话未打开。"
            case 0x2005, 0x200A: "相机在当前模式下不支持此操作或设置。"
            case 0x200C: "相机报告存储卡已满。"
            case 0x200E: "相机报告存储卡为只读。"
            case 0x200F: "相机拒绝了此操作。请检查机身档位、镜头和当前状态。"
            case 0x2013: "相机报告存储卡不可用。"
            case 0x2019: "相机忙。请等待当前操作完成后重试。"
            case 0x201C, 0x201D: "相机拒绝了这个值。可选值可能受机身档位或镜头限制。"
            default: "相机拒绝了操作（PTP \(String(format: "0x%04X", code))）。"
            }
        }
    }
}

struct PTPDataReader {
    private let data: Data
    private var offset = 0

    init(_ data: Data) {
        self.data = data
    }

    private var remaining: Int { data.count - offset }

    mutating func read<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        guard remaining >= size else { throw PTPError.malformedData }
        let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
        offset += size
        return T(littleEndian: value)
    }

    mutating func readUInt32Array() throws -> [UInt32] {
        try readArray(UInt32.self)
    }

    mutating func readArray<T: FixedWidthInteger>(_ type: T.Type) throws -> [T] {
        let count = Int(try read(UInt32.self))
        guard count <= remaining / MemoryLayout<T>.size else { throw PTPError.malformedData }
        return try (0..<count).map { _ in try read(type) }
    }

    mutating func readString() throws -> String {
        let count = Int(try read(UInt8.self))
        guard count > 0 else { return "" }
        guard count <= remaining / MemoryLayout<UInt16>.size else { throw PTPError.malformedData }
        let characters = try (0..<count).map { _ in try read(UInt16.self) }
        guard characters.last == 0 else { throw PTPError.malformedData }
        return String(decoding: characters.dropLast(), as: UTF16.self)
    }
}

extension Data {
    mutating func appendPTP<T: FixedWidthInteger>(_ integer: T) {
        var littleEndian = integer.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}

struct PTPDeviceInfo {
    let manufacturer: String
    let model: String
    let version: String
    let operations: Set<UInt16>
    let properties: Set<UInt16>

    init(data: Data) throws {
        var reader = PTPDataReader(data)
        _ = try reader.read(UInt16.self) // Standard version
        _ = try reader.read(UInt32.self) // Vendor extension ID
        _ = try reader.read(UInt16.self) // Vendor extension version
        _ = try reader.readString() // Vendor extension description
        _ = try reader.read(UInt16.self) // Functional mode
        operations = Set(try reader.readArray(UInt16.self))
        _ = try reader.readArray(UInt16.self) // Events
        properties = Set(try reader.readArray(UInt16.self))
        _ = try reader.readArray(UInt16.self) // Capture formats
        _ = try reader.readArray(UInt16.self) // Image formats
        manufacturer = try reader.readString()
        model = try reader.readString()
        version = try reader.readString()
    }
}

enum PTPValue: Hashable, Sendable {
    case signed(Int64)
    case unsigned(UInt64)
    case string(String)

    var integer: Int64? {
        switch self {
        case .signed(let value): value
        case .unsigned(let value): Int64(exactly: value)
        case .string: nil
        }
    }

    fileprivate func integer<T: FixedWidthInteger>(as type: T.Type) throws -> T {
        let integer: T?
        switch self {
        case .signed(let value): integer = T(exactly: value)
        case .unsigned(let value): integer = T(exactly: value)
        case .string: integer = nil
        }
        guard let integer else { throw PTPError.invalidValue }
        return integer
    }
}

struct PTPPropertyRange: Sendable {
    let minimum: PTPValue
    let maximum: PTPValue
    let step: PTPValue
}

struct PTPPropertyDescriptor: Sendable {
    let code: UInt32
    let value: PTPValue
    let writable: Bool
    let choices: [PTPValue]
    let range: PTPPropertyRange?
    private let type: PTPDataType

    init(data: Data, usesExtendedCode: Bool = false) throws {
        var reader = PTPDataReader(data)
        if usesExtendedCode {
            code = try reader.read(UInt32.self)
        } else {
            code = UInt32(try reader.read(UInt16.self))
        }
        let rawType = try reader.read(UInt16.self)
        guard let type = PTPDataType(rawValue: rawType) else { throw PTPError.unsupportedDataType(rawType) }
        self.type = type
        writable = try reader.read(UInt8.self) == 1
        _ = try type.decode(from: &reader) // Factory default
        value = try type.decode(from: &reader)

        switch try reader.read(UInt8.self) {
        case 0:
            choices = []
            range = nil
        case 1:
            choices = []
            range = PTPPropertyRange(
                minimum: try type.decode(from: &reader),
                maximum: try type.decode(from: &reader),
                step: try type.decode(from: &reader)
            )
        case 2:
            let count = Int(try reader.read(UInt16.self))
            choices = try (0..<count).map { _ in try type.decode(from: &reader) }
            range = nil
        default:
            throw PTPError.malformedData
        }
    }

    func encode(_ value: PTPValue) throws -> Data {
        guard writable else { throw PTPError.invalidValue }
        let data = try type.encode(value)
        var reader = PTPDataReader(data)
        let normalized = try type.decode(from: &reader)
        if !choices.isEmpty, !choices.contains(normalized) { throw PTPError.invalidValue }
        if let range {
            // Check distances with unsigned subtraction so even the full Int64 range is safe.
            guard let min = range.minimum.orderedInteger,
                  let max = range.maximum.orderedInteger,
                  min <= max,
                  let step = range.step.nonnegativeInteger, step > 0,
                  let proposed = normalized.orderedInteger, (min...max).contains(proposed),
                  (proposed - min).isMultiple(of: step) else { throw PTPError.invalidValue }
        }
        return data
    }
}

private extension PTPValue {
    var orderedInteger: UInt64? {
        switch self {
        case .signed(let value): UInt64(bitPattern: value) ^ (1 << 63)
        case .unsigned(let value): value
        case .string: nil
        }
    }

    var nonnegativeInteger: UInt64? {
        switch self {
        case .signed(let value): UInt64(exactly: value)
        case .unsigned(let value): value
        case .string: nil
        }
    }
}

private enum PTPDataType: UInt16, Sendable {
    case int8 = 0x0001, uint8, int16, uint16, int32, uint32, int64, uint64
    case string = 0xFFFF

    func decode(from reader: inout PTPDataReader) throws -> PTPValue {
        switch self {
        case .int8: .signed(Int64(try reader.read(Int8.self)))
        case .uint8: .unsigned(UInt64(try reader.read(UInt8.self)))
        case .int16: .signed(Int64(try reader.read(Int16.self)))
        case .uint16: .unsigned(UInt64(try reader.read(UInt16.self)))
        case .int32: .signed(Int64(try reader.read(Int32.self)))
        case .uint32: .unsigned(UInt64(try reader.read(UInt32.self)))
        case .int64: .signed(try reader.read(Int64.self))
        case .uint64: .unsigned(try reader.read(UInt64.self))
        case .string: .string(try reader.readString())
        }
    }

    func encode(_ value: PTPValue) throws -> Data {
        var data = Data()
        switch self {
        case .int8: data.appendPTP(try value.integer(as: Int8.self))
        case .uint8: data.appendPTP(try value.integer(as: UInt8.self))
        case .int16: data.appendPTP(try value.integer(as: Int16.self))
        case .uint16: data.appendPTP(try value.integer(as: UInt16.self))
        case .int32: data.appendPTP(try value.integer(as: Int32.self))
        case .uint32: data.appendPTP(try value.integer(as: UInt32.self))
        case .int64: data.appendPTP(try value.integer(as: Int64.self))
        case .uint64: data.appendPTP(try value.integer(as: UInt64.self))
        case .string:
            guard case .string(let string) = value, !string.utf16.contains(0) else { throw PTPError.invalidValue }
            guard !string.isEmpty else { return Data([0]) }
            guard let count = UInt8(exactly: string.utf16.count + 1) else { throw PTPError.invalidValue }
            data.appendPTP(count)
            for character in string.utf16 { data.appendPTP(character) }
            data.appendPTP(UInt16(0))
        }
        return data
    }
}

struct PTPStorageInfo: Sendable {
    let capacity: UInt64
    let freeSpace: UInt64
    let label: String

    init(data: Data) throws {
        var reader = PTPDataReader(data)
        _ = try reader.read(UInt16.self) // Storage type
        _ = try reader.read(UInt16.self) // Filesystem type
        _ = try reader.read(UInt16.self) // Access capability
        capacity = try reader.read(UInt64.self)
        freeSpace = try reader.read(UInt64.self)
        _ = try reader.read(UInt32.self) // Free images
        let description = try reader.readString()
        let volumeLabel = try reader.readString()
        label = volumeLabel.isEmpty ? description : volumeLabel
    }
}
