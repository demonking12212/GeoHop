import Darwin
import Foundation
import UserNotifications

/// On-device pairing (iOS 27+). GeoHop advertises itself as a "computer" that
/// wants to pair; the user picks it in Settings › Privacy & Security ›
/// Developer Mode and types the six-digit code GeoHop shows. The result is a
/// pairing file that lets GeoHop open the developer tunnel later.
final class PairingService: ObservableObject {
    static let shared = PairingService()

    enum Phase: Equatable {
        case idle
        case waiting(hostName: String)
        case code(String, hostName: String)
        case success(deviceName: String)
        case failed(String)

        var isRunning: Bool {
            switch self {
            case .waiting, .code: return true
            default: return false
            }
        }
    }

    @Published private(set) var phase: Phase = .idle

    private var netService: NetService?
    private var listenSocket: Int32 = -1
    private var runID = UUID()
    private var hostName = ""

    /// Starts pairing. `onPaired` runs on the main thread with the new pairing file.
    func start(onPaired: @escaping (Data, String) -> Void) {
        guard !phase.isRunning else { return }
        let id = UUID()
        runID = id
        hostName = Self.makeHostName()
        let hostName = self.hostName
        phase = .waiting(hostName: hostName)

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        KeepAlive.shared.acquire("pairing")

        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.runPairing(id: id, hostName: hostName)
            DispatchQueue.main.async {
                guard self.runID == id else { return }
                self.cleanUp()
                switch result {
                case .success(let (data, name)):
                    self.phase = .success(deviceName: name)
                    onPaired(data, name)
                case .failure(let error):
                    self.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    func cancel() {
        runID = UUID()
        cleanUp()
        phase = .idle
    }

    func reset() {
        if !phase.isRunning { phase = .idle }
    }

    // Called from the C pairing callback.
    fileprivate func showCode(_ code: String) {
        guard phase.isRunning else { return }
        phase = .code(code, hostName: hostName)

        let content = UNMutableNotificationContent()
        content.title = "GeoHop pairing code"
        content.body = "Type \(code) in Settings to finish pairing."
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "geohop.pairing.code", content: content, trigger: nil)
        )
    }

    private func cleanUp() {
        netService?.stop()
        netService = nil
        if listenSocket >= 0 {
            Darwin.shutdown(listenSocket, SHUT_RDWR)
            Darwin.close(listenSocket)
            listenSocket = -1
        }
        KeepAlive.shared.release("pairing")
    }

    // MARK: - Background work

    private func runPairing(id: UUID, hostName: String) -> Result<(Data, String), Error> {
        // 1. Create the pairing identity.
        var host: UnsafeMutableRawPointer?
        var serviceID: UnsafeMutablePointer<CChar>?
        var txt: UnsafeMutablePointer<UInt8>?
        var txtLength = 0
        do {
            try runCore { gh_pair_prepare(hostName, &host, &serviceID, &txt, &txtLength, $0, $1) }
        } catch {
            return .failure(error)
        }
        defer {
            gh_pair_free(host)
            gh_free_string(serviceID)
            gh_free_bytes(txt, txtLength)
        }
        guard let serviceID, let txt else { return .failure(GeoHopError("Pairing could not start.")) }
        let serviceName = String(cString: serviceID)
        let txtRecords = Self.txtRecords(from: Data(bytes: txt, count: txtLength))

        // 2. Listen for the phone's Settings app to connect.
        let listener: Int32
        do {
            listener = try Self.makeListener()
        } catch {
            return .failure(GeoHopError("Could not open a network port: \(error.localizedDescription)"))
        }
        let port = Self.port(of: listener)

        let stillCurrent: Bool = DispatchQueue.main.sync {
            guard self.runID == id else { return false }
            self.listenSocket = listener
            let service = NetService(domain: "", type: "_remotepairing-pairable-host._tcp.", name: serviceName, port: Int32(port))
            service.setTXTRecord(NetService.data(fromTXTRecord: txtRecords))
            service.publish()
            self.netService = service
            return true
        }
        guard stillCurrent else {
            Darwin.close(listener)
            return .failure(GeoHopError("Pairing was cancelled."))
        }

        // 3. Wait for the connection (cancel() closes the socket to stop this).
        let connection = Darwin.accept(listener, nil, nil)
        guard connection >= 0 else { return .failure(GeoHopError("Pairing was cancelled.")) }
        defer { Darwin.close(connection) }

        // 4. Run the pairing handshake. The code is shown through the callback.
        var pairing: UnsafeMutablePointer<UInt8>?
        var pairingLength = 0
        var deviceName = [CChar](repeating: 0, count: 256)
        do {
            try deviceName.withUnsafeMutableBufferPointer { nameBuffer in
                try runCore { err, len in
                    gh_pair_accept(host, connection, geoHopPinCallback, nil,
                                   &pairing, &pairingLength,
                                   nameBuffer.baseAddress, nameBuffer.count, err, len)
                }
            }
        } catch {
            return .failure(error)
        }
        guard let pairing else { return .failure(GeoHopError("Pairing finished without a pairing file.")) }
        let data = Data(bytes: pairing, count: pairingLength)
        gh_free_bytes(pairing, pairingLength)
        let name = deviceName.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return .success((data, name.isEmpty ? "iPhone" : name))
    }

    private static func makeHostName() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let suffix = String((0..<4).map { _ in letters[Int.random(in: 0..<letters.count)] })
        return "GeoHop-\(suffix)"
    }

    private static func txtRecords(from plistData: Data) -> [String: Data] {
        guard let object = try? PropertyListSerialization.propertyList(from: plistData, format: nil),
              let dictionary = object as? [String: Any] else { return [:] }
        var records: [String: Data] = [:]
        for (key, value) in dictionary {
            if let text = value as? String {
                records[key] = Data(text.utf8)
            } else if let data = value as? Data {
                records[key] = data
            } else if let number = value as? NSNumber {
                records[key] = Data(number.stringValue.utf8)
            }
        }
        return records
    }

    private static func makeListener() throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 1) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(fd)
            throw POSIXError(code)
        }
        return fd
    }

    private static func port(of fd: Int32) -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &length)
            }
        }
        return result == 0 ? UInt16(bigEndian: address.sin_port) : 0
    }
}

/// C callback: receives the six-digit code to type into Settings.
private let geoHopPinCallback: gh_pin_callback = { pin, _ in
    guard let pin else { return }
    let code = String(cString: pin)
    DispatchQueue.main.async {
        PairingService.shared.showCode(code)
    }
}
