import Foundation
import Network

struct GeoHopError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Runs a C function that reports errors through a text buffer.
func runCore(_ body: (UnsafeMutablePointer<CChar>, Int) -> Int32) throws {
    var message = ""
    let status: Int32 = withUnsafeTemporaryAllocation(of: CChar.self, capacity: 512) { buffer in
        let base = buffer.baseAddress!
        base.initialize(repeating: 0, count: 512)
        let rc = body(base, 512)
        if rc != 0 {
            message = String(cString: base)
        }
        return rc
    }
    if status != 0 {
        throw GeoHopError(message.isEmpty ? "Unknown error" : message)
    }
}

/// Talks to this iPhone's developer service. All calls block, so run them off the main thread.
enum DeviceLink {
    /// LocalDevVPN routes this address back to the phone itself.
    static let deviceAddress = "10.7.0.1"
    static let fallbackPort: UInt16 = 49152

    static func connect(pairing: Data) throws {
        let port = RemotePairingPortFinder.find() ?? fallbackPort
        do {
            try pairing.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                try runCore { err, len in
                    gh_loc_connect(bytes.baseAddress, bytes.count, deviceAddress, port, err, len)
                }
            }
        } catch {
            throw GeoHopError(friendly(error))
        }
    }

    static func setLocation(latitude: Double, longitude: Double, pairing: Data) throws {
        if gh_loc_is_connected() == 0 {
            try connect(pairing: pairing)
        }
        do {
            try runCore { gh_loc_set(latitude, longitude, $0, $1) }
        } catch {
            // The tunnel may have gone stale: reconnect once and retry.
            try connect(pairing: pairing)
            try runCore { gh_loc_set(latitude, longitude, $0, $1) }
        }
    }

    static func clearLocation(pairing: Data) throws {
        if gh_loc_is_connected() == 0 {
            try connect(pairing: pairing)
        }
        do {
            try runCore { gh_loc_clear($0, $1) }
        } catch {
            try connect(pairing: pairing)
            try runCore { gh_loc_clear($0, $1) }
        }
    }

    static func validate(pairing: Data) throws {
        try pairing.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            try runCore { gh_pairing_check(bytes.baseAddress, bytes.count, $0, $1) }
        }
    }

    private static func friendly(_ error: Error) -> String {
        let text = error.localizedDescription
        if text.contains("Could not reach") {
            return text + "\n\nCheck that LocalDevVPN is turned on (connected), that Wi-Fi is on, and that Developer Mode is enabled."
        }
        if text.contains("Pairing file") {
            return text + "\n\nOpen Setup and pair this iPhone again."
        }
        return text
    }
}

/// Finds the port of the phone's Remote Pairing service by looking it up on Bonjour.
enum RemotePairingPortFinder {
    static func find(timeout: TimeInterval = 4) -> UInt16? {
        let queue = DispatchQueue(label: "geohop.portfinder")
        let done = DispatchSemaphore(value: 0)
        var found: UInt16?
        var finished = false
        var connection: NWConnection?
        var picked = false

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: parameters)

        func finish(_ port: UInt16?) {
            guard !finished else { return }
            finished = true
            found = port
            done.signal()
        }

        browser.browseResultsChangedHandler = { results, _ in
            guard !picked else { return }
            // Prefer the copy of the service that lives on this phone (loopback).
            let services = results.filter {
                if case .service = $0.endpoint { return true }
                return false
            }
            let local = services.first { result in result.interfaces.contains { $0.type == .loopback } }
            guard let chosen = local ?? services.first else { return }
            picked = true
            let conn = NWConnection(to: chosen.endpoint, using: parameters)
            connection = conn
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case let .hostPort(_, port)? = conn.currentPath?.remoteEndpoint {
                        finish(port.rawValue)
                    } else {
                        finish(nil)
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
        browser.stateUpdateHandler = { state in
            if case .failed = state { queue.async { finish(nil) } }
        }
        browser.start(queue: queue)

        _ = done.wait(timeout: .now() + timeout)
        queue.sync {
            finished = true
            browser.cancel()
            connection?.cancel()
        }
        return found
    }
}
