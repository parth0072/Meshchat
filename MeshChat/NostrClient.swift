import Foundation
import CryptoKit

// MARK: - Event

/// A Nostr event (NIP-01). MeshChat only ever publishes one kind of event:
/// a short-lived, sealed signaling message (see NostrRendezvous). Each is
/// signed with its own throwaway key, so relays can't link two events to
/// one device by their signing key.
struct NostrEvent: Codable, Equatable {
    var id: String
    var pubkey: String
    var createdAt: Int
    var kind: Int
    var tags: [[String]]
    var content: String
    var sig: String

    enum CodingKeys: String, CodingKey {
        case id, pubkey, kind, tags, content, sig
        case createdAt = "created_at"
    }

    /// Builds and signs an event with a fresh single-use key.
    static func signed(kind: Int, tags: [[String]], content: String, createdAt: Int = Int(Date().timeIntervalSince1970)) -> NostrEvent? {
        let secret = BIP340.randomSecretKey()
        guard let publicKey = BIP340.publicKey(secretKey: secret) else { return nil }
        let pubkey = publicKey.hexString
        let digest = digest(pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content)
        guard let signature = BIP340.sign(message: digest, secretKey: secret, aux: BIP340.randomSecretKey()) else { return nil }
        return NostrEvent(
            id: digest.hexString,
            pubkey: pubkey,
            createdAt: createdAt,
            kind: kind,
            tags: tags,
            content: content,
            sig: signature.hexString
        )
    }

    /// SHA-256 of the canonical serialization from NIP-01:
    /// `[0, pubkey, created_at, kind, tags, content]` with no whitespace.
    static func digest(pubkey: String, createdAt: Int, kind: Int, tags: [[String]], content: String) -> Data {
        let tagList = tags.map { "[" + $0.map(jsonString).joined(separator: ",") + "]" }.joined(separator: ",")
        let serialized = "[0,\(jsonString(pubkey)),\(createdAt),\(kind),[\(tagList)],\(jsonString(content))]"
        return Data(SHA256.hash(data: Data(serialized.utf8)))
    }

    /// NIP-01 escaping: only these six characters are escaped.
    private static func jsonString(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// The value of the first tag named `name`, if any.
    func tagValues(named name: String) -> [String] {
        tags.compactMap { $0.count >= 2 && $0[0] == name ? $0[1] : nil }
    }
}

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Relay pool

/// A small Nostr client: keeps WebSocket connections to the user's relays,
/// holds one subscription (events tagged with any of `tags`), and publishes
/// events to every open relay. Reconnects with a growing delay. Relays are
/// only ever used as dumb message boards for sealed signaling; nothing here
/// knows what an event means.
@MainActor
final class NostrRelayPool {
    struct Status: Equatable {
        var connected = 0
        var total = 0
    }

    static let subscriptionID = "mc"
    /// Events kept for a short while so a relay that connects a moment after
    /// they were published still receives them.
    private static let recentLifetime: TimeInterval = 20

    var onEvent: (@MainActor (NostrEvent) -> Void)?
    var onStatus: (@MainActor (Status) -> Void)?
    var onLog: (@MainActor (String) -> Void)?

    private(set) var isRunning = false
    private(set) var tags: [String] = []
    private var kind = 0
    private var connections: [String: NostrRelayConnection] = [:]
    private var seenIDs: Set<String> = []
    private var seenOrder: [String] = []

    private struct Recent {
        let event: NostrEvent
        let queuedAt: Date
        var sentTo: Set<String>
    }
    private var recent: [Recent] = []

    var status: Status {
        Status(connected: connections.values.filter(\.isOpen).count, total: connections.count)
    }

    /// Turns a typed relay address into a `wss://host[/path]` string, or nil
    /// if it can't be one. Plain `ws://` is refused: iOS blocks it, and a
    /// relay should never be reached unencrypted.
    static func normalize(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 200 else { return nil }
        if !text.contains("://") { text = "wss://" + text }
        guard var parts = URLComponents(string: text),
              parts.scheme?.lowercased() == "wss",
              let host = parts.host, host.contains("."),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        parts.scheme = "wss"
        parts.host = host.lowercased()
        if parts.path == "/" { parts.path = "" }
        return parts.string
    }

    func start(relays: [String], kind: Int) {
        self.kind = kind
        isRunning = true
        let wanted = Set(relays.compactMap(Self.normalize))
        for (url, connection) in connections where !wanted.contains(url) {
            connection.stop()
            connections[url] = nil
        }
        for url in wanted where connections[url] == nil {
            guard let parsed = URL(string: url) else { continue }
            let connection = NostrRelayConnection(url: parsed, pool: self)
            connections[url] = connection
            connection.start()
        }
        reportStatus()
    }

    func stop() {
        isRunning = false
        for connection in connections.values { connection.stop() }
        connections.removeAll()
        recent.removeAll()
        reportStatus()
    }

    /// Replaces what we listen for. Open relays are told straight away.
    func setTags(_ newTags: [String]) {
        guard newTags != tags else { return }
        tags = newTags
        for connection in connections.values where connection.isOpen {
            connection.subscribe()
        }
    }

    func publish(_ event: NostrEvent) {
        guard isRunning, let json = try? Self.encoder.encode(event), let text = String(data: json, encoding: .utf8) else { return }
        let frame = "[\"EVENT\",\(text)]"
        pruneRecent()
        var sentTo = Set<String>()
        for (url, connection) in connections where connection.isOpen {
            connection.send(frame)
            sentTo.insert(url)
        }
        recent.append(Recent(event: event, queuedAt: Date(), sentTo: sentTo))
        if recent.count > 12 { recent.removeFirst(recent.count - 12) }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }()

    // MARK: Called by NostrRelayConnection

    func subscriptionFrame() -> String? {
        guard !tags.isEmpty else { return nil }
        let filter: [String: Any] = [
            "kinds": [kind],
            "#t": tags,
            "since": Int(Date().timeIntervalSince1970) - 60
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: ["REQ", Self.subscriptionID, filter]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// A relay just connected: send it the events it missed.
    func relayOpened(_ connection: NostrRelayConnection) {
        pruneRecent()
        for index in recent.indices where !recent[index].sentTo.contains(connection.url.absoluteString) {
            guard let json = try? Self.encoder.encode(recent[index].event), let text = String(data: json, encoding: .utf8) else { continue }
            connection.send("[\"EVENT\",\(text)]")
            recent[index].sentTo.insert(connection.url.absoluteString)
        }
        reportStatus()
    }

    func receivedEvent(_ event: NostrEvent) {
        guard seenIDs.insert(event.id).inserted else { return }
        seenOrder.append(event.id)
        if seenOrder.count > 500 { seenIDs.remove(seenOrder.removeFirst()) }
        onEvent?(event)
    }

    func log(_ text: String) { onLog?(text) }

    func reportStatus() { onStatus?(status) }

    private func pruneRecent() {
        let cutoff = Date().addingTimeInterval(-Self.recentLifetime)
        recent.removeAll { $0.queuedAt < cutoff }
    }
}

// MARK: - One relay

@MainActor
final class NostrRelayConnection: NSObject, URLSessionWebSocketDelegate {
    let url: URL
    private weak var pool: NostrRelayPool?

    private(set) var isOpen = false
    private var wantsConnection = false
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var attempt = 0

    init(url: URL, pool: NostrRelayPool) {
        self.url = url
        self.pool = pool
        super.init()
    }

    func start() {
        wantsConnection = true
        connect()
    }

    func stop() {
        wantsConnection = false
        teardown()
    }

    func send(_ text: String) {
        guard let target = task else { return }
        target.send(.string(text)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor [weak self] in
                guard let self, self.task === target else { return }
                self.lost("send failed: \(error.localizedDescription)")
            }
        }
    }

    func subscribe() {
        guard isOpen, let frame = pool?.subscriptionFrame() else { return }
        send(frame)
    }

    // MARK: Connecting

    private func connect() {
        guard wantsConnection, task == nil else { return }
        // Ephemeral: no cookies, cache or credentials kept between runs.
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let task = session.webSocketTask(with: request)
        self.session = session
        self.task = task
        task.resume()
        receive(on: task)
    }

    private func teardown() {
        let wasOpen = isOpen
        isOpen = false
        receiveTask?.cancel()
        pingTask?.cancel()
        retryTask?.cancel()
        receiveTask = nil
        pingTask = nil
        retryTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        if wasOpen { pool?.reportStatus() }
    }

    /// The socket closed or failed: reconnect after a growing delay.
    private func lost(_ reason: String) {
        guard wantsConnection else { return }
        teardown()
        let delay = min(2.0 * pow(2.0, Double(attempt)), 60.0)
        attempt += 1
        pool?.log("\(url.host ?? "relay"): \(reason); retrying in \(Int(delay))s")
        pool?.reportStatus()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.retryTask = nil
            self?.connect()
        }
    }

    private func didOpen(_ opened: URLSessionWebSocketTask) {
        guard opened === task, !isOpen else { return }
        isOpen = true
        attempt = 0
        pool?.log("\(url.host ?? "relay"): connected")
        subscribe()
        pool?.relayOpened(self)
        startPinging(opened)
    }

    private func startPinging(_ target: URLSessionWebSocketTask) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(40))
                guard !Task.isCancelled, let self, self.task === target else { return }
                self.ping(target)
            }
        }
    }

    private func ping(_ target: URLSessionWebSocketTask) {
        target.sendPing { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, self.task === target else { return }
                self.lost("connection went quiet")
            }
        }
    }

    private func receive(on target: URLSessionWebSocketTask) {
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await target.receive()
                    guard let self, self.task === target else { return }
                    switch message {
                    case .string(let text): self.handle(text)
                    case .data(let data): if let text = String(data: data, encoding: .utf8) { self.handle(text) }
                    @unknown default: break
                    }
                } catch {
                    guard let self, self.task === target else { return }
                    self.lost(error.localizedDescription)
                    return
                }
            }
        }
    }

    // MARK: Messages from the relay

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
              let type = array.first as? String else { return }
        let host = url.host ?? "relay"
        switch type {
        case "EVENT":
            guard array.count >= 3,
                  let object = array[2] as? [String: Any],
                  let eventData = try? JSONSerialization.data(withJSONObject: object),
                  let event = try? JSONDecoder().decode(NostrEvent.self, from: eventData) else { return }
            pool?.receivedEvent(event)
        case "OK":
            if array.count >= 4, let accepted = array[2] as? Bool, !accepted {
                pool?.log("\(host): event rejected: \(array[3])")
            }
        case "NOTICE":
            pool?.log("\(host): notice: \(array.dropFirst().first ?? "")")
        case "CLOSED":
            pool?.log("\(host): subscription closed: \(array.dropFirst(2).first ?? "")")
        default:
            break
        }
    }

    // MARK: URLSessionWebSocketDelegate (called off the main actor)

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        Task { @MainActor [weak self] in self?.didOpen(webSocketTask) }
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        Task { @MainActor [weak self] in
            guard let self, self.task === webSocketTask else { return }
            self.lost("closed by relay")
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor [weak self] in
            guard let self, self.task === task else { return }
            self.lost(error.localizedDescription)
        }
    }
}
