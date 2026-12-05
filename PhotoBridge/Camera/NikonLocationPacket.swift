import CommonCrypto
import CoreLocation
import Foundation

// Nikon Z Smart Device GATT wire format:
// https://github.com/hurui200320/nsg/blob/master/doc/nikon-z-gps.md
enum NikonLocationPacket {
    enum Failure: LocalizedError {
        case invalidFix
        case invalidPairingReply
        case unsupportedChallenge
        case cipherFailure

        var errorDescription: String? {
            switch self {
            case .invalidFix: "本次位置数据超出相机支持的范围。"
            case .invalidPairingReply: "相机返回的定位配对数据无效。"
            case .unsupportedChallenge: "无法验证相机的定位配对响应。"
            case .cipherFailure: "无法计算相机的定位配对响应。"
            }
        }
    }

    struct PairingStart {
        private let challenge = UInt64.random(in: 0 ... .max)
        let identity: Data

        var data: Data {
            Self.header(stage: 1, challenge: challenge) + identity
        }

        static func newIdentity() -> Data {
            var random = SystemRandomNumberGenerator()
            // The wire format reserves the first device-ID byte for the controller type.
            return Data([1] + (0..<7).map { _ in UInt8.random(in: 0 ... .max, using: &random) })
        }

        func answer(to message: Data) throws -> Data {
            guard message.count == 17, message.first == 2 else { throw Failure.invalidPairingReply }
            let camera = Data(message.dropFirst().prefix(8))
            let local = Data(littleEndianBytes(challenge))
            let received = Data(message.suffix(8))
            for (left, right) in NikonLocationPacket.salts {
                let salt = Data(withUnsafeBytes(of: left.bigEndian, Array.init)
                                + withUnsafeBytes(of: right.bigEndian, Array.init))
                if try NikonLocationPacket.digest(salt + camera + local) == received {
                    return try Self.header(stage: 3, challenge: challenge)
                        + NikonLocationPacket.digest(salt + local + camera)
                }
            }
            throw Failure.unsupportedChallenge
        }

        private static func header(stage: UInt8, challenge: UInt64) -> Data {
            Data([stage] + littleEndianBytes(challenge))
        }
    }

    static let cameraName: Data = {
        let name = Data("PhotoBridge".utf8)
        return name + Data(repeating: 0, count: 32 - name.count)
    }()
    static let locationSize = 41

    static func location(_ fix: CLLocation) throws -> Data {
        let coordinate = fix.coordinate
        let altitude = fix.altitude.rounded(.towardZero)
        guard CLLocationCoordinate2DIsValid(coordinate), fix.horizontalAccuracy.isFinite, fix.horizontalAccuracy >= 0,
              fix.verticalAccuracy.isFinite, fix.verticalAccuracy >= 0,
              altitude.isFinite, abs(altitude) <= Double(UInt16.max),
              fix.timestamp.timeIntervalSince1970.isFinite else { throw Failure.invalidFix }

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let time = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fix.timestamp)
        guard let year = time.year.flatMap(UInt16.init(exactly:)), year > 0,
              let month = time.month, let day = time.day, let hour = time.hour,
              let minute = time.minute, let second = time.second else { throw Failure.invalidFix }

        var data = Data([0x7f, 0])
        data.append(contentsOf: coordinateBytes(coordinate.latitude, northOrEast: 0x4e, southOrWest: 0x53))
        data.append(contentsOf: coordinateBytes(coordinate.longitude, northOrEast: 0x45, southOrWest: 0x57))
        // Core Location does not report a satellite count. Use the compatible Nikon GPS packet value.
        data.append(contentsOf: [8, altitude < 0 ? 0x4d : 0x50])
        data.append(contentsOf: littleEndianBytes(UInt16(abs(altitude))))
        data.append(contentsOf: littleEndianBytes(year))
        data.append(contentsOf: [UInt8(month), UInt8(day), UInt8(hour), UInt8(minute), UInt8(second), 0, 1])
        data.append(contentsOf: "WGS-84".utf8)
        data.append(Data(repeating: 0, count: 10))
        return data
    }

    private static func coordinateBytes(_ value: Double, northOrEast: UInt8, southOrWest: UInt8) -> [UInt8] {
        let subdivisions = Int(abs(value) * 600_000)
        return [value < 0 ? southOrWest : northOrEast, UInt8(subdivisions / 600_000),
                UInt8(subdivisions / 10_000 % 60), UInt8(subdivisions / 100 % 100), UInt8(subdivisions % 100)]
    }

    private static let salts: [(UInt32, UInt32)] = [
        (0x704066e4, 0x0433d552), (0xed4b8fac, 0x15f7e47b), (0x24471f11, 0x8b5ea1fc),
        (0x05960c31, 0x2b8c7f41), (0xfda588c1, 0xeba8b1f3), (0x99166056, 0x1bd3d550),
        (0xcd32687f, 0xa9e28a30), (0x2a8fe834, 0xdec7ebf4)
    ]

    private static func digest(_ bytes: Data) throws -> Data {
        // The protocol chains three standard Blowfish blocks with this fixed initialization vector.
        let protocolKey: [UInt8] = [0xff, 0xff, 0xaa, 0x55, 0x11, 0x22, 0x33, 0x00]
        let initializationVector: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        let outputSize = bytes.count
        var ciphertext = Data(count: outputSize)
        var written = 0
        let result = ciphertext.withUnsafeMutableBytes { output in
            bytes.withUnsafeBytes { input in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmBlowfish), 0,
                        protocolKey, protocolKey.count, initializationVector,
                        input.baseAddress, input.count, output.baseAddress, outputSize, &written)
            }
        }
        guard result == kCCSuccess, written == outputSize else { throw Failure.cipherFailure }
        return Data(ciphertext.suffix(8))
    }

    private static func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian, Array.init)
    }
}
