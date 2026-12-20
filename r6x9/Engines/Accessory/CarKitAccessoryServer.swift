import Foundation
import Network
import os

public final class CarKitAccessoryServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.r6x9.carkit.server", qos: .userInitiated)
    private let lock = NSLock()
    private let logger = Logger(subsystem: R6X9Constants.appBundleIdentifier, category: "CarKitAccessoryServer")

    private var listener: NWListener?
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private var _isRunning: Bool = false
    private var _listeningPort: UInt16 = 0

    public var onStatusChange: (@Sendable (Bool, UInt16, Int) -> Void)?

    public init() {}

    public func start(serviceName: String = "r6x9-CarKit-iAP2") {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopInternal()

            do {
                let tcpOptions = NWProtocolTCP.Options()
                tcpOptions.noDelay = true
                let params = NWParameters(tls: nil, tcp: tcpOptions)
                params.includePeerToPeer = true

                let nwListener = try NWListener(using: params)
                nwListener.service = NWListener.Service(
                    name: serviceName,
                    type: R6X9Constants.carKitIAP2BonjourType
                )

                nwListener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let port = nwListener.port?.rawValue ?? 0
                        self.lock.lock()
                        self._isRunning = true
                        self._listeningPort = port
                        let count = self.clients.count
                        self.lock.unlock()
                        self.onStatusChange?(true, port, count)
                    case .failed(let error):
                        self.logger.error("CarKitAccessoryServer failed: \(error.localizedDescription)")
                        self.stopInternal()
                    case .cancelled:
                        self.lock.lock()
                        self._isRunning = false
                        self._listeningPort = 0
                        self.lock.unlock()
                        self.onStatusChange?(false, 0, 0)
                    default:
                        break
                    }
                }

                nwListener.newConnectionHandler = { [weak self] connection in
                    self?.acceptClient(connection)
                }

                self.listener = nwListener
                nwListener.start(queue: self.queue)
            } catch {
                self.onStatusChange?(false, 0, 0)
            }
        }
    }

    public func broadcastFrame(_ data: Data) {
        lock.lock()
        let activeClients = Array(clients.values)
        lock.unlock()

        for connection in activeClients {
            connection.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.stopInternal()
        }
    }

    private func stopInternal() {
        listener?.cancel()
        listener = nil

        lock.lock()
        let oldClients = Array(clients.values)
        clients.removeAll()
        _isRunning = false
        _listeningPort = 0
        lock.unlock()

        for conn in oldClients { conn.cancel() }
        onStatusChange?(false, 0, 0)
    }

    private func acceptClient(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.lock()
                self.clients[id] = connection
                let count = self.clients.count
                let port = self._listeningPort
                self.lock.unlock()
                self.onStatusChange?(true, port, count)
                self.receiveLoop(on: connection)
            case .failed, .cancelled:
                self.lock.lock()
                self.clients.removeValue(forKey: id)
                let count = self.clients.count
                let port = self._listeningPort
                let running = self._isRunning
                self.lock.unlock()
                self.onStatusChange?(running, port, count)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveLoop(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, data.prefix(2) == Data([0xFF, 0x55]) {
                let ack = Data([0xFF, 0x5A, 0x00, 0x09, 0xC0, 0x01, 0x01, 0x00, 0x35])
                connection.send(content: ack, completion: .contentProcessed { _ in })
            }
            if !isComplete && error == nil {
                self.receiveLoop(on: connection)
            }
        }
    }
}
