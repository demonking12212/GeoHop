import CoreLocation
import Foundation
import MapKit

final class AppModel: ObservableObject {
    enum Status: Equatable {
        case idle
        case working(String)
        case active
        case error(String)
    }

    @Published private(set) var pairingData: Data?
    @Published private(set) var pairedDeviceName: String?
    @Published private(set) var status: Status = .idle
    /// The fake location currently set on the phone, if any.
    @Published private(set) var fakeLocation: CLLocationCoordinate2D?

    private var refreshTimer: Timer?
    private let defaults = UserDefaults.standard
    private let work = DispatchQueue(label: "geohop.device", qos: .userInitiated)

    // MARK: Drive mode state
    enum DriveState: Equatable { case idle, driving, paused, finished }
    @Published private(set) var driveState: DriveState = .idle
    /// Metres travelled along the current route.
    @Published private(set) var driveDistance: Double = 0
    private(set) var drivePath: [CLLocationCoordinate2D] = []
    private var driveCumulative: [Double] = []
    private var driveSpeed: Double = 13.9 // metres per second
    private var driveTimer: Timer?
    private var lastTick = Date()
    private var sendInFlight = false
    var driveLength: Double { driveCumulative.last ?? 0 }

    var isPaired: Bool { pairingData != nil }
    var isBusy: Bool { if case .working = status { return true } else { return false } }

    static var pairingFileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GeoHop-pairing.plist")
    }

    init() {
        pairingData = try? Data(contentsOf: Self.pairingFileURL)
        pairedDeviceName = defaults.string(forKey: "pairedDeviceName")
        if defaults.object(forKey: "fakeLat") != nil {
            // The app was closed while a fake location was set. It may still be active.
            fakeLocation = CLLocationCoordinate2D(latitude: defaults.double(forKey: "fakeLat"),
                                                  longitude: defaults.double(forKey: "fakeLon"))
        }
    }

    // MARK: - Pairing file

    func savePairing(_ data: Data, deviceName: String) {
        do {
            try data.write(to: Self.pairingFileURL, options: .atomic)
            pairingData = data
            pairedDeviceName = deviceName
            defaults.set(deviceName, forKey: "pairedDeviceName")
            status = .idle
        } catch {
            status = .error("Could not save the pairing file: \(error.localizedDescription)")
        }
    }

    func importPairingFile(from url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            try DeviceLink.validate(pairing: data)
            savePairing(data, deviceName: "Imported file")
        } catch {
            status = .error("That file is not a pairing file GeoHop can use. (\(error.localizedDescription))")
        }
    }

    func forgetPairing() {
        try? FileManager.default.removeItem(at: Self.pairingFileURL)
        pairingData = nil
        pairedDeviceName = nil
        defaults.removeObject(forKey: "pairedDeviceName")
        work.async { gh_loc_disconnect() }
    }

    // MARK: - Location

    func setLocation(_ coordinate: CLLocationCoordinate2D) {
        guard let pairing = pairingData else {
            status = .error("Pair this iPhone first (tap the gear button).")
            return
        }
        stopDrive()
        status = .working("Setting location…")
        work.async {
            do {
                try DeviceLink.setLocation(latitude: coordinate.latitude, longitude: coordinate.longitude, pairing: pairing)
                DispatchQueue.main.async {
                    self.fakeLocation = coordinate
                    self.defaults.set(coordinate.latitude, forKey: "fakeLat")
                    self.defaults.set(coordinate.longitude, forKey: "fakeLon")
                    self.status = .active
                    KeepAlive.shared.acquire("location")
                    self.startRefreshing()
                }
            } catch {
                DispatchQueue.main.async { self.status = .error(error.localizedDescription) }
            }
        }
    }

    func resetLocation() {
        guard let pairing = pairingData else {
            status = .error("Pair this iPhone first (tap the gear button).")
            return
        }
        stopDrive()
        driveState = .idle
        status = .working("Going back to your real location…")
        stopRefreshing()
        work.async {
            do {
                try DeviceLink.clearLocation(pairing: pairing)
                gh_loc_disconnect()
                DispatchQueue.main.async {
                    self.markCleared()
                    self.status = .idle
                }
            } catch {
                DispatchQueue.main.async { self.status = .error(error.localizedDescription) }
            }
        }
    }

    private func markCleared() {
        fakeLocation = nil
        defaults.removeObject(forKey: "fakeLat")
        defaults.removeObject(forKey: "fakeLon")
        KeepAlive.shared.release("location")
    }

    /// Re-sends the fake location now and then so the tunnel stays alive.
    private func startRefreshing() {
        stopRefreshing()
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            guard let self, let coordinate = self.fakeLocation, let pairing = self.pairingData,
                  !self.isBusy else { return }
            self.work.async {
                try? DeviceLink.setLocation(latitude: coordinate.latitude, longitude: coordinate.longitude, pairing: pairing)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func stopRefreshing() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    // MARK: - Drive mode

    /// Starts moving the fake location along `path` at `kmh` km/h.
    func startDrive(path: [CLLocationCoordinate2D], kmh: Double) {
        guard pairingData != nil else {
            status = .error("Pair this iPhone first (tap the gear button).")
            return
        }
        guard path.count >= 2 else { return }
        stopDrive()
        stopRefreshing()

        drivePath = path
        var cumulative: [Double] = [0]
        for index in 1..<path.count {
            let a = CLLocation(latitude: path[index - 1].latitude, longitude: path[index - 1].longitude)
            let b = CLLocation(latitude: path[index].latitude, longitude: path[index].longitude)
            cumulative.append(cumulative[index - 1] + b.distance(from: a))
        }
        driveCumulative = cumulative
        driveDistance = 0
        setDriveSpeed(kmh: kmh)

        KeepAlive.shared.acquire("location")
        driveState = .driving
        status = .active
        lastTick = Date()
        send(path[0])
        startDriveTimer()
    }

    func setDriveSpeed(kmh: Double) {
        driveSpeed = max(kmh, 0.5) / 3.6
    }

    func pauseDrive() {
        guard driveState == .driving else { return }
        driveTimer?.invalidate()
        driveTimer = nil
        driveState = .paused
        startRefreshing() // keep the current spot alive while paused
    }

    func resumeDrive() {
        guard driveState == .paused else { return }
        stopRefreshing()
        driveState = .driving
        lastTick = Date()
        startDriveTimer()
    }

    /// Stops moving; the fake location stays where it is.
    func stopDrive() {
        driveTimer?.invalidate()
        driveTimer = nil
        if driveState == .driving || driveState == .paused {
            driveState = .finished
            startRefreshing()
        }
    }

    func clearRoute() {
        stopDrive()
        drivePath = []
        driveCumulative = []
        driveDistance = 0
        driveState = .idle
    }

    private func startDriveTimer() {
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.driveTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        driveTimer = timer
    }

    private func driveTick() {
        let now = Date()
        let elapsed = min(now.timeIntervalSince(lastTick), 5)
        lastTick = now
        driveDistance = min(driveDistance + driveSpeed * elapsed, driveLength)
        let position = coordinate(atDistance: driveDistance)
        send(position)
        if driveDistance >= driveLength {
            driveTimer?.invalidate()
            driveTimer = nil
            driveState = .finished
            startRefreshing()
        }
    }

    private func coordinate(atDistance distance: Double) -> CLLocationCoordinate2D {
        guard let last = drivePath.last else { return CLLocationCoordinate2D() }
        for index in 1..<driveCumulative.count where driveCumulative[index] >= distance {
            let start = driveCumulative[index - 1]
            let length = driveCumulative[index] - start
            let t = length > 0 ? (distance - start) / length : 1
            let a = drivePath[index - 1], b = drivePath[index]
            return CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                          longitude: a.longitude + (b.longitude - a.longitude) * t)
        }
        return last
    }

    /// Sends one position to the phone, skipping it if the previous one is still being sent.
    private func send(_ coordinate: CLLocationCoordinate2D) {
        fakeLocation = coordinate
        defaults.set(coordinate.latitude, forKey: "fakeLat")
        defaults.set(coordinate.longitude, forKey: "fakeLon")
        guard !sendInFlight, let pairing = pairingData else { return }
        sendInFlight = true
        work.async {
            var failure: String?
            do {
                try DeviceLink.setLocation(latitude: coordinate.latitude, longitude: coordinate.longitude, pairing: pairing)
            } catch {
                failure = error.localizedDescription
            }
            DispatchQueue.main.async {
                self.sendInFlight = false
                if let failure {
                    self.pauseDrive()
                    self.status = .error(failure)
                } else if case .error = self.status {
                    self.status = .active
                }
            }
        }
    }
}

/// Finds a road route between two points with Apple Maps.
enum RoutePlanner {
    struct Plan {
        let path: [CLLocationCoordinate2D]
        let meters: Double
        let followsRoads: Bool
    }

    static func plan(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D, walking: Bool) async -> Plan {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = walking ? .walking : .automobile
        if let route = try? await MKDirections(request: request).calculate().routes.first {
            let polyline = route.polyline
            let points = polyline.points()
            let path = (0..<polyline.pointCount).map { points[$0].coordinate }
            if path.count >= 2 {
                return Plan(path: path, meters: route.distance, followsRoads: true)
            }
        }
        // No road route (for example across water): go in a straight line.
        let meters = CLLocation(latitude: start.latitude, longitude: start.longitude)
            .distance(from: CLLocation(latitude: end.latitude, longitude: end.longitude))
        return Plan(path: [start, end], meters: meters, followsRoads: false)
    }
}

extension CLLocationCoordinate2D {
    var shortText: String {
        String(format: "%.5f, %.5f", latitude, longitude)
    }
}
