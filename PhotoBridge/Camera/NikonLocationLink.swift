import Combine
import CoreBluetooth
import CoreLocation
import ExternalAccessory
import Foundation
import Security

struct NikonLocationDevice: Equatable, Identifiable {
    let id: UUID
    let name: String
}

enum NikonLocationLinkState: Equatable {
    case idle
    case scanning
    case connecting
    case ready
    case failed(String)
}

@MainActor
final class NikonLocationLink: NSObject, ObservableObject {
    @Published private(set) var devices: [NikonLocationDevice] = []
    @Published private(set) var state: NikonLocationLinkState = .idle

    @MainActor private enum Profile {
        private static func uuid(_ prefix: String) -> CBUUID {
            CBUUID(string: "0000\(prefix)-3DD4-4255-8D62-6DC7B9BD5561")
        }

        static let service = uuid("DE00")
        static let pairing = uuid("2000")
        static let name = uuid("2002")
        static let location = uuid("2007")
        static let success = uuid("2008")
    }

    private enum Phase {
        case none, discovering, subscribingPairing, subscribingSuccess, waitingForChallenge, waitingForFinish
        case waitingForSuccess, writingName, releasingForSystemPairing, systemPairing, rediscovering, ready
    }

    private struct LinkError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Discovery {
        let peripheral: CBPeripheral
        let expectedController: Data?
    }

    private var manager: CBCentralManager?
    private var discoveries: [UUID: Discovery] = [:]
    private var camera: CBPeripheral?
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var phase = Phase.none
    private var pairingStart: NikonLocationPacket.PairingStart?
    private var identity: Identity?
    private var shouldShowSystemPicker = false
    private var receivedPairingSuccess = false
    private var challengeRequestAcknowledged = false
    private var pendingLocation: CheckedContinuation<Void, Error>?
    private var deadline: Task<Void, Never>?
    private var nameDelay: Task<Void, Never>?
    private var systemPicker: Task<Void, Never>?

    func scan() {
        reset(to: .scanning)
        manager = CBCentralManager(delegate: self, queue: .main)
        setDeadline(.seconds(45)) { link in
            if link.devices.isEmpty {
                link.fail("未发现 Z6III。请检查相机已开启蓝牙，并在机身启动配对或选择已配对的 PhotoBridge。")
            }
        }
    }

    func connect(to id: UUID) {
        guard let manager, state == .scanning, let selected = discoveries[id] else { return }
        do {
            let identity = try Identity.load(for: id, advertisedController: selected.expectedController)
            self.identity = identity
            shouldShowSystemPicker = !identity.systemPaired
            manager.stopScan()
            discoveries.removeAll()
            devices.removeAll()
            camera = selected.peripheral
            selected.peripheral.delegate = self
            state = .connecting
            attach(to: selected.peripheral, using: manager)
        } catch {
            fail(error.localizedDescription)
        }
    }

    func stop() {
        reset(to: .idle)
    }

    func send(_ location: CLLocation) async throws {
        try Task.checkCancellation()
        guard state == .ready, let camera, let characteristic = characteristics[Profile.location] else {
            throw LinkError(message: "相机蓝牙定位尚未就绪。")
        }
        guard pendingLocation == nil else { throw LinkError(message: "相机仍在处理上一次定位。") }
        let data = try NikonLocationPacket.location(location)
        try await withCheckedThrowingContinuation { continuation in
            pendingLocation = continuation
            setDeadline(.seconds(8)) { $0.fail("相机未确认定位写入，请重新连接蓝牙。") }
            camera.writeValue(data, for: characteristic, type: .withResponse)
        }
    }

    private func attach(to camera: CBPeripheral, using manager: CBCentralManager) {
        characteristics.removeAll()
        pairingStart = nil
        receivedPairingSuccess = false
        challengeRequestAcknowledged = false
        phase = .discovering
        setDeadline(.seconds(25)) { $0.fail("与相机的蓝牙连接超时。请在相机上确认当前配对设备，再重新搜索。") }
        manager.connect(camera)
    }

    private func writeControllerName() {
        guard phase == .waitingForSuccess, let camera, let characteristic = characteristics[Profile.name] else { return }
        phase = .writingName
        nameDelay?.cancel()
        setDeadline(.seconds(10)) { $0.fail("相机未确认定位配对名称。") }
        camera.writeValue(NikonLocationPacket.cameraName, for: characteristic, type: .withResponse)
    }

    private func recoverPairingChallenge() {
        guard phase == .waitingForChallenge, challengeRequestAcknowledged, let camera,
              let characteristic = characteristics[Profile.pairing], characteristic.properties.contains(.read) else {
            fail("未收到相机的定位配对响应。请确认机身已启用蓝牙配对。")
            return
        }
        camera.readValue(for: characteristic)
        setDeadline(.seconds(5)) { $0.fail("未能读取相机的定位配对响应。") }
    }

    private func finishHandshake() {
        guard let manager, let camera else { return }
        deadline?.cancel()
        if shouldShowSystemPicker {
            phase = .releasingForSystemPairing
            setDeadline(.seconds(10)) { $0.fail("暂时无法切换到系统蓝牙配对。请重新搜索相机。") }
            manager.cancelPeripheralConnection(camera)
        } else {
            phase = .ready
            state = .ready
        }
    }

    private func requestSystemPairing() {
        #if targetEnvironment(simulator)
        fail("系统蓝牙配对需要使用真机。")
        #else
        deadline?.cancel()
        phase = .systemPairing
        systemPicker = Task { [weak self] in
            do {
                // The camera uses a separate Bluetooth Classic name during the passkey confirmation.
                try await EAAccessoryManager.shared().showBluetoothAccessoryPicker(withNameFilter: nil)
                guard let self, !Task.isCancelled else { return }
                self.reconnectAfterSystemPairing(confirmed: true)
            } catch {
                guard let self, !Task.isCancelled else { return }
                let pickerError = error as NSError
                let code = pickerError.domain == EABluetoothAccessoryPickerErrorDomain
                    ? EABluetoothAccessoryPickerError.Code(rawValue: pickerError.code) : nil
                if code == .alreadyConnected || code == .resultNotFound {
                    self.reconnectAfterSystemPairing(confirmed: code == .alreadyConnected)
                } else if code == .resultCancelled {
                    self.fail("系统配对已取消。请在相机重新开始配对，并确认手机和相机上的配对码。")
                } else {
                    self.fail("系统蓝牙配对失败：\(error.localizedDescription)")
                }
            }
        }
        #endif
    }

    private func reconnectAfterSystemPairing(confirmed: Bool) {
        guard phase == .systemPairing, let manager, let camera, var identity else { return }
        systemPicker = nil
        if confirmed {
            do {
                try identity.confirmPairing(for: camera.identifier)
                self.identity = identity
            } catch {
                fail(error.localizedDescription)
                return
            }
        }
        shouldShowSystemPicker = false
        phase = .rediscovering
        setDeadline(.seconds(25)) {
            $0.fail("配对后未重新发现相机。请在机身已配对设备中选择 PhotoBridge，再重新搜索。")
        }
        // The camera can change its BLE address while switching back from Bluetooth Classic.
        manager.scanForPeripherals(withServices: nil)
    }

    private func reattach(to peripheral: CBPeripheral, using manager: CBCentralManager, controller: Data?) {
        guard let previous = camera, let identity,
              controller == identity.controller || (controller == nil && peripheral.identifier == previous.identifier) else { return }
        do {
            if peripheral.identifier != previous.identifier { try identity.save(for: peripheral.identifier) }
            manager.stopScan()
            previous.delegate = nil
            camera = peripheral
            peripheral.delegate = self
            attach(to: peripheral, using: manager)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func setDeadline(_ duration: Duration, then handle: @escaping @MainActor (NikonLocationLink) -> Void) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            handle(self)
        }
    }

    private func fail(_ message: String) {
        reset(to: .failed(message), pendingError: LinkError(message: message))
    }

    private func reset(to state: NikonLocationLinkState, pendingError: Error = CancellationError()) {
        deadline?.cancel()
        nameDelay?.cancel()
        systemPicker?.cancel()
        deadline = nil
        nameDelay = nil
        systemPicker = nil
        if let manager, manager.state == .poweredOn {
            manager.stopScan()
            if let camera { manager.cancelPeripheralConnection(camera) }
        }
        camera?.delegate = nil
        camera = nil
        manager = nil
        discoveries.removeAll()
        devices.removeAll()
        characteristics.removeAll()
        pairingStart = nil
        identity = nil
        phase = .none
        shouldShowSystemPicker = false
        receivedPairingSuccess = false
        let pending = pendingLocation
        pendingLocation = nil
        self.state = state
        pending?.resume(throwing: pendingError)
    }
}

extension NikonLocationLink: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager else { return }
        switch central.state {
        case .poweredOn:
            if state == .scanning || phase == .rediscovering { central.scanForPeripherals(withServices: nil) }
        case .poweredOff:
            fail("请打开 iPhone 或 iPad 的蓝牙。")
        case .unauthorized:
            fail("请在系统设置中允许影桥使用蓝牙。")
        case .unsupported:
            fail("这台设备无法使用相机蓝牙定位。")
        case .unknown, .resetting:
            if state == .ready { fail("蓝牙暂时不可用，请重新连接相机。") }
        @unknown default:
            fail("当前蓝牙状态无法连接相机。")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === manager, state == .scanning || phase == .rediscovering,
              advertisementData[CBAdvertisementDataIsConnectable] as? Bool != false else { return }
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        guard services.contains(Profile.service) || manufacturer?.starts(with: [0x99, 0x03]) == true else { return }
        let controller = Self.controller(in: manufacturer)
        if phase == .rediscovering {
            reattach(to: peripheral, using: central, controller: controller)
            return
        }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        guard let name else { return }
        let model = name.uppercased().filter { $0.isLetter || $0.isNumber }
        guard model.hasPrefix("Z6III") || model.hasPrefix("Z63")
                || model.hasPrefix("NIKONZ6III") || model.hasPrefix("NIKONZ63") else { return }
        let candidate = Discovery(peripheral: peripheral, expectedController: controller)
        guard discoveries.updateValue(candidate, forKey: peripheral.identifier) == nil else { return }
        deadline?.cancel()
        devices.append(NikonLocationDevice(id: peripheral.identifier, name: name))
    }

    private static func controller(in manufacturer: Data?) -> Data? {
        guard let manufacturer, manufacturer.count == 7, manufacturer.starts(with: [0x99, 0x03]),
              manufacturer.last == 0 else { return nil }
        return Data(manufacturer.dropFirst(2).prefix(4))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === manager, peripheral === camera, phase == .discovering else { return }
        peripheral.discoverServices([Profile.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === manager, peripheral === camera else { return }
        fail(error?.localizedDescription ?? "与相机的蓝牙连接失败。")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === manager, peripheral === camera else { return }
        if phase == .releasingForSystemPairing {
            requestSystemPairing()
        } else {
            fail(error?.localizedDescription ?? "相机蓝牙已断开。")
        }
    }
}

extension NikonLocationLink: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === camera, phase == .discovering else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Profile.service }) else {
            fail(error?.localizedDescription ?? "未发现 Nikon 相机定位服务。")
            return
        }
        peripheral.discoverCharacteristics([Profile.pairing, Profile.success, Profile.name, Profile.location], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === camera, phase == .discovering, service.uuid == Profile.service else { return }
        for characteristic in service.characteristics ?? [] { characteristics[characteristic.uuid] = characteristic }
        guard error == nil, let pairing = characteristics[Profile.pairing],
              pairing.properties.contains([.write, .indicate]),
              characteristics[Profile.success]?.properties.contains(.notify) == true,
              characteristics[Profile.name]?.properties.contains(.write) == true,
              characteristics[Profile.location]?.properties.contains(.write) == true,
              peripheral.maximumWriteValueLength(for: .withResponse) >= NikonLocationPacket.locationSize else {
            fail(error?.localizedDescription ?? "相机蓝牙未提供所需的定位配对和写入能力。")
            return
        }
        phase = .subscribingPairing
        setDeadline(.seconds(20)) { $0.fail("相机未响应定位配对，请确认机身当前选择的配对设备。") }
        peripheral.setNotifyValue(true, for: pairing)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === camera else { return }
        guard error == nil, characteristic.isNotifying else {
            fail(error?.localizedDescription ?? "相机蓝牙配对通知不可用。")
            return
        }
        if phase == .subscribingPairing, characteristic.uuid == Profile.pairing,
           let success = characteristics[Profile.success] {
            phase = .subscribingSuccess
            peripheral.setNotifyValue(true, for: success)
        } else if phase == .subscribingSuccess, characteristic.uuid == Profile.success,
                  let identity, let pairing = characteristics[Profile.pairing] {
            let start = NikonLocationPacket.PairingStart(identity: identity.bytes)
            pairingStart = start
            phase = .waitingForChallenge
            setDeadline(.seconds(15)) { $0.recoverPairingChallenge() }
            peripheral.writeValue(start.data, for: pairing, type: .withResponse)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === camera else { return }
        if let error {
            fail(error.localizedDescription)
            return
        }
        guard let data = characteristic.value else { return }
        if characteristic.uuid == Profile.success, data == Data([1, 0]) {
            receivedPairingSuccess = true
            writeControllerName()
        } else if characteristic.uuid == Profile.pairing {
            advancePairing(data, on: peripheral, characteristic: characteristic)
        }
    }

    private func advancePairing(_ data: Data, on peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        if phase == .waitingForChallenge, data.first == 2, let pairingStart {
            do {
                let response = try pairingStart.answer(to: data)
                phase = .waitingForFinish
                setDeadline(.seconds(15)) { $0.fail("相机未完成定位配对握手。") }
                peripheral.writeValue(response, for: characteristic, type: .withResponse)
            } catch {
                fail(error.localizedDescription)
            }
        } else if phase == .waitingForFinish, data.count == 17, data.first == 4 {
            phase = .waitingForSuccess
            if receivedPairingSuccess {
                writeControllerName()
            } else {
                // Some firmware emits the success event only after receiving the controller name.
                nameDelay = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    self?.writeControllerName()
                }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === camera else { return }
        if let error {
            let message = characteristic.uuid == Profile.location
                ? "相机拒绝了定位写入。请确认机身选择 PhotoBridge，且已在手机和相机上完成配对。"
                : error.localizedDescription
            fail(message)
            return
        }
        if characteristic.uuid == Profile.pairing, phase == .waitingForChallenge {
            challengeRequestAcknowledged = true
        } else if characteristic.uuid == Profile.name, phase == .writingName {
            finishHandshake()
        } else if characteristic.uuid == Profile.location, let pending = pendingLocation {
            deadline?.cancel()
            pendingLocation = nil
            if var identity, !identity.systemPaired {
                // If the picker found no new accessory, a confirmed protected write proves the existing bond works.
                try? identity.confirmPairing(for: peripheral.identifier)
                self.identity = identity
            }
            pending.resume()
        }
    }
}

private extension NikonLocationLink {
    struct Identity {
        let bytes: Data
        var systemPaired: Bool
        var controller: Data { Data(bytes.prefix(4)) }

        static func load(for id: UUID, advertisedController: Data?) throws -> Self {
            let stored = try read(for: id)
            if let advertisedController {
                if let stored, stored.controller == advertisedController { return stored }
                if let found = try matching(controller: advertisedController) {
                    try found.save(for: id)
                    return found
                }
                throw LinkError(message: "相机正在等待其他配对设备。请在机身启动影桥配对。")
            }
            if let stored { return stored }
            let fresh = Self(bytes: NikonLocationPacket.PairingStart.newIdentity(), systemPaired: false)
            try fresh.save(for: id)
            return fresh
        }

        private static func read(for id: UUID) throws -> Self? {
            var lookup = query(for: id)
            lookup[kSecReturnData as String] = true
            var result: AnyObject?
            let status = SecItemCopyMatching(lookup as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = result as? Data, let identity = decode(data) else { throw storageError }
            return identity
        }

        private static func matching(controller: Data) throws -> Self? {
            var lookup = query(for: nil)
            lookup[kSecMatchLimit as String] = kSecMatchLimitAll
            lookup[kSecReturnData as String] = true
            var result: AnyObject?
            let status = SecItemCopyMatching(lookup as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let records = result as? [Data] else { throw storageError }
            let found = records.compactMap(decode).filter { $0.controller == controller }
            guard Set(found.map(\.bytes)).count == 1 else { return nil }
            return found.first(where: \.systemPaired) ?? found.first
        }

        private static func decode(_ record: Data) -> Self? {
            guard record.count == 9, record.first == 1 else { return nil }
            return Self(bytes: Data(record.prefix(8)), systemPaired: record.last == 1)
        }

        func save(for id: UUID) throws {
            let record = bytes + Data([systemPaired ? 1 : 0])
            var attributes = Self.query(for: id)
            attributes[kSecValueData as String] = record
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let status = SecItemAdd(attributes as CFDictionary, nil)
            if status == errSecSuccess { return }
            if status == errSecDuplicateItem {
                let update = [kSecValueData as String: record]
                if SecItemUpdate(Self.query(for: id) as CFDictionary, update as CFDictionary) == errSecSuccess { return }
            }
            throw Self.storageError
        }

        mutating func confirmPairing(for id: UUID) throws {
            let confirmed = Self(bytes: bytes, systemPaired: true)
            try confirmed.save(for: id)
            self = confirmed
        }

        private static var storageError: LinkError {
            LinkError(message: "无法读取或保存此相机的影桥蓝牙配对记录。")
        }

        private static func query(for id: UUID?) -> [String: Any] {
            var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: "PhotoBridge.NikonLocation"]
            if let id { query[kSecAttrAccount as String] = id.uuidString }
            return query
        }
    }
}
