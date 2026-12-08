import Combine
import CoreLocation
import Foundation

enum CameraLocationSyncStatus: Equatable {
    case off
    case paused
    case waitingForCamera
    case requestingPermission
    case locationPermissionRequired
    case waitingForLocation
    case waitingForAccuracy
    case sending
    case delivered
    case stale
    case failed(String)
}

@MainActor
final class CameraLocationSync: NSObject, ObservableObject {
    @Published private(set) var devices: [NikonLocationDevice] = []
    @Published private(set) var linkState: NikonLocationLinkState = .idle
    @Published private(set) var selectedCameraName: String?
    @Published private(set) var status: CameraLocationSyncStatus = .off
    @Published private(set) var isEnabled = false
    @Published private(set) var lastDeliveryAt: Date?

    private let link = NikonLocationLink()
    private let locationManager = CLLocationManager()
    private var subscriptions = Set<AnyCancellable>()
    private var isSceneActive = false
    private var isRequestingPermission = false
    private var updateTask: Task<Void, Never>?
    private var generation = UUID()
    private var latestLocation: CLLocation?
    private var hasInaccurateFix = false
    private var lastAttemptAt: ContinuousClock.Instant?
    private var lastDeliveryFixTimestamp: Date?

    private static let sendInterval: Duration = .seconds(5)
    private static let maximumFixAge: TimeInterval = 20
    private static let maximumHorizontalError: CLLocationAccuracy = 100

    var isLinkReady: Bool {
        if case .ready = linkState { return true }
        return false
    }

    var hasRecentDelivery: Bool {
        guard isEnabled, isSceneActive, isLinkReady, let timestamp = lastDeliveryFixTimestamp else { return false }
        return Self.isRecent(timestamp, relativeTo: .now)
    }

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.pausesLocationUpdatesAutomatically = false

        link.$devices.sink { [weak self] devices in
            self?.devices = devices
        }.store(in: &subscriptions)

        link.$state.sink { [weak self] state in
            self?.linkState = state
            self?.refreshLocationSession()
        }.store(in: &subscriptions)
    }

    func beginDiscovery() {
        selectedCameraName = nil
        link.scan()
    }

    func connect(to id: UUID) {
        guard let device = devices.first(where: { $0.id == id }) else { return }
        selectedCameraName = device.name
        link.connect(to: id)
    }

    func disconnectCamera() {
        setEnabled(false)
        cancelConnection()
    }

    func cancelConnection() {
        selectedCameraName = nil
        link.stop()
    }

    func setSceneActive(_ active: Bool) {
        guard isSceneActive != active else { return }
        isSceneActive = active
        refreshLocationSession()
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if !enabled { lastDeliveryAt = nil }
        refreshLocationSession()
    }

    private func refreshLocationSession() {
        let authorization = locationManager.authorizationStatus
        if authorization != .notDetermined { isRequestingPermission = false }

        guard isEnabled else {
            stopLocationUpdates()
            updateStatus(.off)
            return
        }
        guard isSceneActive else {
            stopLocationUpdates()
            updateStatus(.paused)
            return
        }
        guard isLinkReady else {
            stopLocationUpdates()
            updateStatus(.waitingForCamera)
            return
        }

        switch authorization {
        case .notDetermined:
            stopLocationUpdates()
            updateStatus(.requestingPermission)
            if !isRequestingPermission {
                isRequestingPermission = true
                locationManager.requestWhenInUseAuthorization()
            }
        case .authorizedWhenInUse, .authorizedAlways:
            startLocationUpdates()
        case .denied, .restricted:
            stopLocationUpdates()
            updateStatus(.locationPermissionRequired)
        @unknown default:
            stopLocationUpdates()
            updateStatus(.locationPermissionRequired)
        }
    }

    private func startLocationUpdates() {
        guard updateTask == nil else { return }
        updateStatus(.waitingForLocation)
        locationManager.startUpdatingLocation()
        let session = generation
        updateTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sendRecentFix(session: session)
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }
        }
    }

    private func stopLocationUpdates() {
        if updateTask != nil {
            locationManager.stopUpdatingLocation()
            updateTask?.cancel()
            updateTask = nil
            generation = UUID()
        }
        latestLocation = nil
        lastDeliveryFixTimestamp = nil
        lastAttemptAt = nil
        hasInaccurateFix = false
    }

    private func sendRecentFix(session: UUID) async {
        guard generation == session, isSceneActive, isEnabled, isLinkReady else { return }
        let now = Date.now

        guard let location = latestLocation, Self.isRecent(location.timestamp, relativeTo: now) else {
            updateStatus(lastDeliveryAt != nil ? .stale : (hasInaccurateFix ? .waitingForAccuracy : .waitingForLocation))
            return
        }
        let clock = ContinuousClock()
        if let lastAttemptAt, lastAttemptAt.duration(to: clock.now) < Self.sendInterval {
            if status == .delivered && !hasRecentDelivery { updateStatus(.stale) }
            return
        }

        lastAttemptAt = clock.now
        if !hasRecentDelivery { updateStatus(.sending) }
        do {
            try await link.send(location)
            guard !Task.isCancelled, generation == session, isSceneActive, isEnabled, isLinkReady else { return }
            lastDeliveryAt = .now
            lastDeliveryFixTimestamp = location.timestamp
            updateStatus(hasRecentDelivery ? .delivered : .stale)
        } catch {
            guard !Task.isCancelled, generation == session, isLinkReady else { return }
            lastDeliveryFixTimestamp = nil
            updateStatus(.failed(error.localizedDescription))
        }
    }

    private func acceptLocations(_ locations: [CLLocation]) {
        guard updateTask != nil, isEnabled, isSceneActive, isLinkReady else { return }
        let now = Date.now
        let timely = locations.filter {
            CLLocationCoordinate2DIsValid($0.coordinate) && Self.isRecent($0.timestamp, relativeTo: now)
        }
        guard !timely.isEmpty else { return }

        let usable = timely.filter {
            $0.horizontalAccuracy.isFinite && (0...Self.maximumHorizontalError).contains($0.horizontalAccuracy)
                && $0.verticalAccuracy.isFinite && $0.verticalAccuracy >= 0
                && $0.altitude.isFinite && abs($0.altitude.rounded(.towardZero)) <= Double(UInt16.max)
        }
        if let newest = usable.max(by: { $0.timestamp < $1.timestamp }) {
            if latestLocation.map({ $0.timestamp <= newest.timestamp }) ?? true { latestLocation = newest }
            hasInaccurateFix = false
        } else {
            hasInaccurateFix = true
        }
    }

    private func updateStatus(_ status: CameraLocationSyncStatus) {
        if self.status != status { self.status = status }
    }

    private static func isRecent(_ timestamp: Date, relativeTo now: Date) -> Bool {
        (-2...maximumFixAge).contains(now.timeIntervalSince(timestamp))
    }
}

extension CameraLocationSync: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in self?.refreshLocationSession() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor [weak self] in self?.acceptLocations(locations) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        guard (error as? CLError)?.code == .denied else { return }
        Task { @MainActor [weak self] in self?.refreshLocationSession() }
    }
}
