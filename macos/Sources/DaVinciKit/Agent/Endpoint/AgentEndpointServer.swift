import AppKit
import CDavinci
import Darwin
import Foundation

/// The app endpoint's advertised limits (docs/protocol.md#app-endpoint).
public enum AgentEndpointLimits {
    public static let framePayloadBytes = 256 * 1024
    public static let controlJSONDepth = 16
    public static let queuedEvents = 256
    public static let writeQueueBytes = 1024 * 1024
    public static let handshakeSeconds = 2.0
    public static let frameSeconds = 10.0
    public static let maxConnections = 64
}

enum AgentEndpointError: Error, Sendable {
    case socketPathTooLong
    case alreadyRunning
    case system(String)
}

/// Accepts connections on `app.sock`. Every connection has its own serial
/// queue; nothing here touches the main thread or blocks on a peer.
final class AgentEndpointServer: @unchecked Sendable {
    let socketPath: String
    private let listenFD: Int32
    private let acceptQueue = DispatchQueue(label: "davinci.agent-endpoint.accept")
    private let lock = NSLock()
    private var acceptSource: DispatchSourceRead?
    private var connections: [UInt64: AgentEndpointConnection] = [:]
    private var nextID: UInt64 = 1
    private var stopped = false

    init(socketPath: String) throws {
        self.socketPath = socketPath
        try Self.prepareDirectory(for: socketPath)
        try Self.removeStaleSocket(at: socketPath)

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw AgentEndpointError.system("socket failed")
        }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)

        do {
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            let pathBytes = Array(socketPath.utf8)
            let capacity = MemoryLayout.size(ofValue: address.sun_path)
            guard pathBytes.count < capacity else {
                throw AgentEndpointError.socketPathTooLong
            }
            withUnsafeMutableBytes(of: &address.sun_path) { raw in
                raw.copyBytes(from: pathBytes)
                raw[pathBytes.count] = 0
            }
            let length = socklen_t(MemoryLayout<sockaddr_un>.size)
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
                    bind(descriptor, sock, length)
                }
            }
            guard bound == 0 else {
                throw AgentEndpointError.system("bind failed: \(errno)")
            }
        } catch {
            close(descriptor)
            throw error
        }

        guard chmod(socketPath, 0o600) == 0 else {
            close(descriptor)
            unlink(socketPath)
            throw AgentEndpointError.system("could not set the socket mode")
        }
        guard listen(descriptor, SOMAXCONN) == 0 else {
            close(descriptor)
            unlink(socketPath)
            throw AgentEndpointError.system("listen failed: \(errno)")
        }
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        listenFD = descriptor
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptConnections()
        }
        source.setCancelHandler { [self] in
            close(listenFD)
            unlink(socketPath)
        }
        lock.lock()
        acceptSource = source
        lock.unlock()
        source.resume()
    }

    func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        let source = acceptSource
        acceptSource = nil
        let active = Array(connections.values)
        connections.removeAll()
        lock.unlock()
        for connection in active {
            connection.requestClose()
        }
        source?.cancel()
    }

    /// Sends an event to every connection subscribed to its kind. Safe from
    /// any thread; each connection queues its own frames.
    func publish(kind: String, data: JSONValue) {
        lock.lock()
        let active = Array(connections.values)
        lock.unlock()
        for connection in active {
            connection.enqueueEvent(kind: kind, data: data)
        }
    }

    var connectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return connections.count
    }

    private func acceptConnections() {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                return
            }
            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
                close(fd)
                continue
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            var on: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

            lock.lock()
            if stopped || connections.count >= AgentEndpointLimits.maxConnections {
                lock.unlock()
                close(fd)
                continue
            }
            let id = nextID
            nextID += 1
            let connection = AgentEndpointConnection(id: id, fd: fd, server: self)
            connections[id] = connection
            lock.unlock()
            connection.start()
        }
    }

    fileprivate func removeConnection(_ id: UInt64) {
        lock.lock()
        connections.removeValue(forKey: id)
        lock.unlock()
    }

    private static func prepareDirectory(for socketPath: String) throws {
        let directory = URL(fileURLWithPath: socketPath).deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(
                atPath: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw AgentEndpointError.system("could not create the run directory")
        }
        guard chmod(directory, 0o700) == 0 else {
            throw AgentEndpointError.system("could not set the run directory mode")
        }
    }

    /// A stale socket file is removed only after connecting to it fails.
    private static func removeStaleSocket(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else {
            throw AgentEndpointError.alreadyRunning
        }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw AgentEndpointError.system("socket failed") }
        defer { close(probe) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let pathBytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count < capacity else { throw AgentEndpointError.socketPathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
                connect(probe, sock, length)
            }
        }
        if connected == 0 {
            throw AgentEndpointError.alreadyRunning
        }
        unlink(path)
    }
}

/// One accepted connection. All reads, frame parsing and writes run on its own
/// serial queue; the router hops to the main actor only for the handler body.
final class AgentEndpointConnection: @unchecked Sendable {
    struct Subscription {
        let id: UInt64
        let kinds: Set<String>
        var nextSequence: UInt64 = 1
    }

    private struct PendingFrame {
        let data: Data
        var offset: Int
        let isEvent: Bool
    }

    private struct Handshake {
        let clientKind: String
        let agentName: String?
        let pane: String?
    }

    let id: UInt64
    private let fd: Int32
    private weak var server: AgentEndpointServer?
    private let queue: DispatchQueue

    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var incoming = Data()
    private var handshaked = false
    private var handshake: Handshake?
    private var closed = false
    private var outstanding: Set<UInt64> = []
    private var handshakeDeadline: DispatchWorkItem?
    private var frameDeadline: DispatchWorkItem?
    private var frameDeadlineArmed = false

    private var pending: [PendingFrame] = []
    private var pendingBytes = 0
    private var queuedEvents = 0

    private let subscriptionLock = NSLock()
    private var subscriptions: [Subscription] = []
    private var nextSubscriptionID: UInt64 = 1

    init(id: UInt64, fd: Int32, server: AgentEndpointServer) {
        self.id = id
        self.fd = fd
        self.server = server
        self.queue = DispatchQueue(label: "davinci.agent-endpoint.conn.\(id)")
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { [fd] in Darwin.close(fd) }
        readSource = source
        source.resume()

        let deadline = DispatchWorkItem { [weak self] in
            guard let self, !self.handshaked else { return }
            self.close()
        }
        handshakeDeadline = deadline
        queue.asyncAfter(
            deadline: .now() + AgentEndpointLimits.handshakeSeconds,
            execute: deadline
        )
    }

    /// Safe from any thread.
    func requestClose() {
        queue.async { [weak self] in self?.close() }
    }

    // MARK: - Reading

    private func readAvailable() {
        guard !closed else { return }
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                incoming.append(contentsOf: buffer[0..<count])
                processIncoming()
                if closed { return }
                if incoming.count > AgentFrameCodec.headerLength + AgentFrameCodec.payloadLimit {
                    close()
                    return
                }
                continue
            }
            if count == 0 {
                close()
                return
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { return }
            close()
            return
        }
    }

    private func processIncoming() {
        while !closed {
            guard incoming.count >= AgentFrameCodec.headerLength else {
                // The deadline runs from a frame's first byte; an idle
                // connection between frames has none (docs/protocol.md).
                if incoming.isEmpty {
                    disarmFrameDeadline()
                } else {
                    armFrameDeadlineIfNeeded()
                }
                return
            }
            let header: AgentFrameHeader
            do {
                header = try AgentFrameCodec.decodeHeader(incoming.prefix(AgentFrameCodec.headerLength))
            } catch {
                close()
                return
            }
            let total = AgentFrameCodec.headerLength + Int(header.payloadLength)
            guard incoming.count >= total else {
                armFrameDeadlineIfNeeded()
                return
            }
            disarmFrameDeadline()
            let payload = incoming.subdata(
                in: (incoming.startIndex + AgentFrameCodec.headerLength)..<(incoming.startIndex + total)
            )
            incoming.removeFirst(total)
            handle(header: header, payload: payload)
        }
    }

    private func armFrameDeadlineIfNeeded() {
        guard !frameDeadlineArmed else { return }
        frameDeadlineArmed = true
        let deadline = DispatchWorkItem { [weak self] in self?.close() }
        frameDeadline = deadline
        queue.asyncAfter(deadline: .now() + AgentEndpointLimits.frameSeconds, execute: deadline)
    }

    private func disarmFrameDeadline() {
        frameDeadlineArmed = false
        frameDeadline?.cancel()
        frameDeadline = nil
    }

    // MARK: - Frames

    private func handle(header: AgentFrameHeader, payload: Data) {
        if !handshaked {
            guard header.type == .hello else {
                close()
                return
            }
            guard let parsed = decodeHandshake(payload) else {
                close()
                return
            }
            handshaked = true
            handshake = parsed
            handshakeDeadline?.cancel()
            handshakeDeadline = nil
            sendWelcome()
            return
        }
        switch header.type {
        case .request:
            handleRequest(payload)
        case .hello, .welcome, .response, .event, .resync:
            close()
        }
    }

    private func decodeHandshake(_ payload: Data) -> Handshake? {
        guard let object = try? AgentJSON.parseObject(payload),
              let members = object.objectValue
        else { return nil }
        guard let versions = members["versions"]?.arrayValue, !versions.isEmpty else {
            return nil
        }
        var offersZero = false
        for entry in versions {
            guard case .number(let number) = entry,
                  number.isFinite,
                  number == number.rounded(),
                  number >= 0,
                  number <= Double(UInt32.max)
            else { return nil }
            if number == 0 { offersZero = true }
        }
        guard offersZero else { return nil }

        guard let clientKind = members["client_kind"]?.stringValue,
              ["cli", "mcp", "test"].contains(clientKind)
        else { return nil }

        var agentName: String?
        if let raw = members["agent_name"] {
            guard case .string(let name) = raw,
                  name.utf8.count <= 128,
                  !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
            else { return nil }
            agentName = name.isEmpty ? nil : name
        }

        var pane: String?
        if let raw = members["pane"] {
            guard case .string(let paneID) = raw,
                  paneID.count == 32,
                  paneID.allSatisfy({ $0.isHexDigit && !$0.isUppercase })
            else { return nil }
            pane = paneID
        }
        return Handshake(clientKind: clientKind, agentName: agentName, pane: pane)
    }

    private func sendWelcome() {
        let limits: JSONValue = .object([
            "frame_payload_bytes": .number(Double(AgentEndpointLimits.framePayloadBytes)),
            "control_json_depth": .number(Double(AgentEndpointLimits.controlJSONDepth)),
            "queued_events": .number(Double(AgentEndpointLimits.queuedEvents)),
        ])
        let welcome: JSONValue = .object([
            "version": .number(0),
            "app_build": .string(AppEndpoint.appBuild),
            "limits": limits,
        ])
        enqueueFrame(type: .welcome, payload: AgentJSON.encode(welcome), isEvent: false)
    }

    private func handleRequest(_ payload: Data) {
        let document: AgentJSONDocument
        let object: JSONValue
        do {
            document = try AgentJSON.parseObjectWithTokens(payload)
            guard case .object(let members) = document.value else { close(); return }
            object = .object(members)
        } catch {
            close()
            return
        }
        guard let requestID = document.unsignedInteger("request_id") else {
            close()
            return
        }
        guard let method = object["method"] else {
            close()
            return
        }
        guard case .string(let methodName) = method else {
            close()
            return
        }
        guard let params = object["params"], case .object = params else {
            close()
            return
        }
        guard outstanding.insert(requestID).inserted else {
            close()
            return
        }
        guard let parsed = handshake else {
            close()
            return
        }
        if methodName.isEmpty {
            let error = AgentError(code: "invalid_request", message: "the method name is empty")
            finish(requestID: requestID, result: .failure(error))
            return
        }
        let context = AgentCallContext(
            clientKind: parsed.clientKind,
            agentName: parsed.agentName,
            pane: parsed.pane
        )
        _ = Self.$currentConnection.withValue(self) {
            Task { [weak self] in
                let result = await AppEndpoint.perform(
                    method: methodName,
                    params: params,
                    context: context
                )
                guard let self else { return }
                self.queue.async {
                    self.finish(requestID: requestID, result: result)
                }
            }
        }
    }

    private func finish(requestID: UInt64, result: Result<JSONValue, AgentError>) {
        outstanding.remove(requestID)
        guard !closed else { return }
        let payload: Data
        switch result {
        case .success(let value):
            var data = Data("{\"request_id\":\(requestID),\"result\":".utf8)
            data.append(AgentJSON.encode(value))
            data.append(UInt8(ascii: "}"))
            payload = data
        case .failure(let error):
            var data = Data("{\"request_id\":\(requestID),\"error\":".utf8)
            data.append(AgentJSON.encode(Self.errorObject(error)))
            data.append(UInt8(ascii: "}"))
            payload = data
        }
        enqueueFrame(type: .response, payload: payload, isEvent: false)
    }

    /// A `denied` error carries the gate's reason (`needs_grant`,
    /// `needs_person`, `person_only`) in its message so the response can put
    /// it in the protocol's `reason` field without changing `AgentError`.
    static func errorObject(_ error: AgentError) -> JSONValue {
        if error.code == "denied" {
            return .object([
                "code": .string(error.code),
                "message": .string("The consent gate refused this call."),
                "reason": .string(error.message),
            ])
        }
        return .object([
            "code": .string(error.code),
            "message": .string(error.message),
        ])
    }

    // MARK: - Subscription events

    @TaskLocal static var currentConnection: AgentEndpointConnection?

    /// Registers a subscription for `kinds` and returns its ID. Called by the
    /// `events.subscribe` handler while a request is in flight.
    func addSubscription(kinds: [String]) -> UInt64? {
        guard !kinds.isEmpty, kinds.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 64 }) else {
            return nil
        }
        subscriptionLock.lock()
        defer { subscriptionLock.unlock() }
        let id = nextSubscriptionID
        nextSubscriptionID += 1
        subscriptions.append(Subscription(id: id, kinds: Set(kinds)))
        return id
    }

    /// Safe from any thread.
    func enqueueEvent(kind: String, data: JSONValue) {
        queue.async { [weak self] in
            self?.deliverEvent(kind: kind, data: data)
        }
    }

    private func deliverEvent(kind: String, data: JSONValue) {
        guard !closed, handshaked else { return }
        subscriptionLock.lock()
        let subscribed = subscriptions.contains { $0.kinds.contains(kind) }
        subscriptionLock.unlock()
        guard subscribed else { return }

        if queuedEvents >= AgentEndpointLimits.queuedEvents {
            overrunSubscriptions()
            return
        }

        subscriptionLock.lock()
        var chosen: (id: UInt64, sequence: UInt64)?
        for index in subscriptions.indices where subscriptions[index].kinds.contains(kind) {
            let sequence = subscriptions[index].nextSequence
            subscriptions[index].nextSequence &+= 1
            chosen = (subscriptions[index].id, sequence)
            break
        }
        subscriptionLock.unlock()
        guard let chosen else { return }

        let event: JSONValue = .object([
            "kind": .string(kind),
            "subscription": .number(Double(chosen.id)),
            "sequence": .number(Double(chosen.sequence)),
            "data": data,
        ])
        enqueueFrame(type: .event, payload: AgentJSON.encode(event), isEvent: true)
    }

    private func overrunSubscriptions() {
        subscriptionLock.lock()
        subscriptions.removeAll()
        subscriptionLock.unlock()
        var removedBytes = 0
        pending.removeAll { frame in
            guard frame.isEvent else { return false }
            removedBytes += frame.data.count - frame.offset
            return true
        }
        pendingBytes -= removedBytes
        queuedEvents = 0
        let resync: JSONValue = .object(["reason": .string("overrun")])
        enqueueFrame(type: .resync, payload: AgentJSON.encode(resync), isEvent: false)
    }

    // MARK: - Writing

    private func enqueueFrame(type: AgentFrameType, payload: Data, isEvent: Bool) {
        guard !closed else { return }
        guard let frame = try? AgentFrameCodec.encode(type: type, payload: payload) else {
            close()
            return
        }
        if pendingBytes + frame.count > AgentEndpointLimits.writeQueueBytes {
            close()
            return
        }
        pending.append(PendingFrame(data: frame, offset: 0, isEvent: isEvent))
        pendingBytes += frame.count
        if isEvent { queuedEvents += 1 }
        flush()
    }

    private func flush() {
        guard !closed else { return }
        while !pending.isEmpty {
            let remaining = pending[0].data.count - pending[0].offset
            let written: Int = pending[0].data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: pending[0].offset), remaining)
            }
            if written > 0 {
                pending[0].offset += written
                if pending[0].offset >= pending[0].data.count {
                    let frame = pending.removeFirst()
                    pendingBytes -= frame.data.count
                    if frame.isEvent { queuedEvents -= 1 }
                }
                continue
            }
            if written == 0 {
                close()
                return
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                armWriteSource()
                return
            }
            close()
            return
        }
        disarmWriteSource()
    }

    private func armWriteSource() {
        guard writeSource == nil, !closed else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.flush() }
        writeSource = source
        source.resume()
    }

    private func disarmWriteSource() {
        writeSource?.cancel()
        writeSource = nil
    }

    private func close() {
        guard !closed else { return }
        closed = true
        handshakeDeadline?.cancel()
        handshakeDeadline = nil
        disarmFrameDeadline()
        disarmWriteSource()
        pending.removeAll()
        pendingBytes = 0
        queuedEvents = 0
        subscriptionLock.lock()
        subscriptions.removeAll()
        subscriptionLock.unlock()
        readSource?.cancel()
        readSource = nil
        server?.removeConnection(id)
    }
}
