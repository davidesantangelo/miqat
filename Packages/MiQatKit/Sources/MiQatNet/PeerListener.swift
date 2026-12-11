import Foundation
import Network

/// Accepts incoming TCP connections and, optionally, advertises them over Bonjour.
public final class PeerListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "miqat.listener")
    public let connections: AsyncStream<FramedConnection>
    private let continuation: AsyncStream<FramedConnection>.Continuation

    /// - Parameters:
    ///   - port: fixed port, or nil for any free port.
    ///   - bonjourName: service name to advertise, or nil to stay off Bonjour.
    ///   - txt: TXT record entries for the Bonjour service.
    public init(port: UInt16? = nil, bonjourName: String? = nil, txt: [String: String] = [:]) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if let port, let nwPort = NWEndpoint.Port(rawValue: port) {
            listener = try NWListener(using: parameters, on: nwPort)
        } else {
            listener = try NWListener(using: parameters)
        }
        if let bonjourName {
            listener.service = NWListener.Service(
                name: bonjourName, type: MiQatNet.bonjourServiceType, domain: nil, txtRecord: NWTXTRecord(txt)
            )
        }
        (connections, continuation) = AsyncStream.makeStream(of: FramedConnection.self)
    }

    /// Starts listening and returns the port in use.
    public func start() async throws -> UInt16 {
        let continuation = self.continuation
        listener.newConnectionHandler = { connection in
            continuation.yield(FramedConnection(connection: connection))
        }
        let listener = self.listener
        let queue = self.queue
        return try await withCheckedThrowingContinuation { (start: CheckedContinuation<UInt16, Error>) in
            let once = Once(start)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(with: .success(listener.port?.rawValue ?? 0))
                case .failed(let error): once.resume(with: .failure(ConnectionError.failed("\(error)")))
                case .cancelled: once.resume(with: .failure(ConnectionError.closed))
                case .waiting(let error):
                    // For example the port is still taken: fail now instead of waiting forever.
                    once.resume(with: .failure(ConnectionError.failed("\(error)")))
                    listener.cancel()
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func cancel() {
        listener.cancel()
        continuation.finish()
    }
}

/// Finds MiQat peers on the local network. Yields the identity key (from the TXT record) and endpoint.
public final class PeerBrowser: @unchecked Sendable {
    public struct Peer: @unchecked Sendable, Hashable {
        public let identityKey: Data
        public let endpoint: NWEndpoint
        public var deviceKey: Data? = nil
    }

    private let browser = NWBrowser(
        for: .bonjourWithTXTRecord(type: MiQatNet.bonjourServiceType, domain: nil), using: .tcp
    )
    private let queue = DispatchQueue(label: "miqat.browser")
    public let peers: AsyncStream<[Peer]>
    private let continuation: AsyncStream<[Peer]>.Continuation

    public init() {
        (peers, continuation) = AsyncStream.makeStream(of: [Peer].self, bufferingPolicy: .bufferingNewest(1))
    }

    public func start() {
        let continuation = self.continuation
        browser.browseResultsChangedHandler = { results, _ in
            let found: [Peer] = results.compactMap { result in
                guard case .bonjour(let txt) = result.metadata,
                      let id = txt[MiQatNet.identityTXTKey],
                      let key = Self.decode(id)
                else { return nil }
                return Peer(identityKey: key, endpoint: result.endpoint,
                            deviceKey: txt[MiQatNet.deviceTXTKey].flatMap(Self.decode))
            }
            continuation.yield(found)
        }
        browser.start(queue: queue)
    }

    public func cancel() {
        browser.cancel()
        continuation.finish()
    }

    static func decode(_ base64url: String) -> Data? {
        var s = base64url.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}
