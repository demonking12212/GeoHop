import CoreLocation
import Foundation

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
}

extension CLLocationCoordinate2D {
    var shortText: String {
        String(format: "%.5f, %.5f", latitude, longitude)
    }
}
