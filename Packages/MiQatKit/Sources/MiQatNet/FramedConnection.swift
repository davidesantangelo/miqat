import Foundation
import Network

public enum ConnectionError: Error, Equatable {
    case closed
    case failed(String)
    case frameTooLarge
    case timedOut
}

/// Resumes a continuation at most once, whatever calls it.
final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

    func resume(with result: Result<T, Error>) {
        let c: CheckedContinuation<T, Error>? = lock.withLock {
            let c = continuation
            continuation = nil
            return c
        }
        c?.resume(with: result)
    }
}

/// A TCP connection carrying frames prefixed by a 2-byte big-endian length (max 65535 bytes).
public final class FramedConnection: @unchecked Sendable {
    public static let maxFrame = 65535

    let connection: NWConnection
    private let queue = DispatchQueue(label: "miqat.connection")

    public init(connection: NWConnection) {
        self.connection = connection
    }

    public convenience init(endpoint: NWEndpoint) {
        self.init(connection: NWConnection(to: endpoint, using: .tcp))
    }

    public convenience init(host: String, port: UInt16) {
        self.init(endpoint: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any))
    }

    public var remoteEndpoint: NWEndpoint { connection.endpoint }

    /// Starts the connection and waits until it is ready.
    public func start(timeout: Duration = .seconds(10)) async throws {
        let queue = self.queue
        let connection = self.connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(with: .success(()))
                case .failed(let error): once.resume(with: .failure(ConnectionError.failed("\(error)")))
                case .cancelled: once.resume(with: .failure(ConnectionError.closed))
                case .waiting(let error):
                    once.resume(with: .failure(ConnectionError.failed("\(error)")))
                    connection.cancel()
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + Double(timeout.components.seconds)) {
                once.resume(with: .failure(ConnectionError.timedOut))
            }
        }
    }

    public func send(_ frame: Data) async throws {
        guard frame.count <= Self.maxFrame else { throw ConnectionError.frameTooLarge }
        var packet = Data([UInt8(frame.count >> 8), UInt8(frame.count & 0xff)])
        packet.append(frame)
        let connection = self.connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: packet, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: ConnectionError.failed("\(error)"))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Sends a frame right away, in call order, without waiting for it to be written.
    /// Write errors surface on the next receive, which then fails.
    public func enqueue(_ frame: Data) throws {
        guard frame.count <= Self.maxFrame else { throw ConnectionError.frameTooLarge }
        var packet = Data([UInt8(frame.count >> 8), UInt8(frame.count & 0xff)])
        packet.append(frame)
        connection.send(content: packet, completion: .contentProcessed { _ in })
    }

    public func receive() async throws -> Data {
        let header = try await receiveExactly(2)
        let length = Int(header[header.startIndex]) << 8 | Int(header[header.startIndex + 1])
        if length == 0 { return Data() }
        return try await receiveExactly(length)
    }

    private func receiveExactly(_ count: Int) async throws -> Data {
        let connection = self.connection
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: ConnectionError.failed("\(error)"))
                } else if let data, data.count == count {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(throwing: ConnectionError.closed)
                } else {
                    continuation.resume(throwing: ConnectionError.failed("short read"))
                }
            }
        }
    }

    public func cancel() {
        connection.cancel()
    }
}
