import Foundation

// MARK: - Signaling over Nostr

/// What one Nostr event carries, sealed with the pair's end-to-end key
/// before it leaves the device. Relays only ever see ciphertext.
struct NostrBody: Codable {
    enum Kind: String, Codable {
        /// "I'm online and want a link with you."
        case hello
        case offer
        case answer
    }

    var v: Int = 1
    var kind: Kind
    /// Unix seconds when it was made. Anything older than a few minutes is
    /// dropped, so a recorded event can't be replayed later.
    var ts: Int
    /// The sender's stable ID. Must match the peer the event's tag belongs to.
    var from: String
    var signal: LinkSignal?
}

/// Finds trusted contacts over the internet and passes WebRTC offers and
/// answers to them, with no server of ours: public Nostr relays act as a
/// message board.
///
/// How a message finds its reader: every pair of devices that has met shares
/// a secret (Curve25519 ECDH). From it both sides derive a tag that changes
/// every day. A device publishes "hello" / offer / answer events carrying the
/// pair's tag for today, and listens for the tags of its trusted contacts.
/// Without the secret, the tag looks like random bytes: a relay can't tell
/// who is talking to whom, and nobody else can address a contact. Event
/// contents are AES-GCM sealed with the pair's key, and every event is signed
/// with a throwaway key, so relays can't link events to a device either.
///
/// Events are short-lived (an "ephemeral" kind relays don't store), so both
/// sides must be online at the same moment. That is why devices say hello
/// when they come online and again every minute or two while they still want
/// a link.
@MainActor
final class NostrRendezvous {
    /// An ephemeral event kind (20000-29999): relays pass it to current
    /// subscribers and don't keep it.
    static let eventKind = 24710
    /// How far a message's timestamp may be from now.
    private static let maxClockDifference = 5 * 60

    /// The pair-specific pieces, supplied by MeshManager (they need the
    /// device identity and the contact's public key).
    struct Crypto {
        /// Hex tag for this contact on a given day (days since 1970, UTC).
        var tag: @MainActor (_ peerID: String, _ day: Int) -> String?
        var seal: @MainActor (_ plain: Data, _ peerID: String) -> Data?
        var open: @MainActor (_ sealed: Data, _ peerID: String) -> Data?
    }

    var onHello: (@MainActor (String) -> Void)?
    var onSignal: (@MainActor (String, LinkSignal) -> Void)?
    var onStatus: (@MainActor (NostrRelayPool.Status) -> Void)?
    var onLog: (@MainActor (String) -> Void)?
    /// Whether a contact still needs a link (not linked, not reachable
    /// another way). Decides who gets hellos.
    var wantsLink: @MainActor (String) -> Bool = { _ in true }

    private let pool = NostrRelayPool()
    private let myID: @MainActor () -> String
    private let crypto: Crypto

    private(set) var isRunning = false
    private var peers: [String] = []
    private var tagOwners: [String: String] = [:]
    private var subscribedDay = 0
    private var lastHello: [String: Date] = [:]
    private var maintenance: Task<Void, Never>?

    init(myID: @escaping @MainActor () -> String, crypto: Crypto) {
        self.myID = myID
        self.crypto = crypto
        pool.onEvent = { [weak self] event in self?.receive(event) }
        pool.onStatus = { [weak self] status in self?.onStatus?(status) }
        pool.onLog = { [weak self] text in self?.onLog?(text) }
    }

    static func dayIndex(_ date: Date = Date()) -> Int {
        Int(date.timeIntervalSince1970 / 86_400)
    }

    // MARK: Lifecycle

    /// Connects to the relays and listens for these contacts. Safe to call
    /// again with a changed contact or relay list.
    func start(relays: [String], peers: [String]) {
        let wasRunning = isRunning
        isRunning = true
        let previous = Set(self.peers)
        self.peers = peers
        pool.start(relays: relays, kind: Self.eventKind)
        refreshSubscription()
        if !wasRunning { startMaintenance() }
        // Say hello to anyone new right away.
        for peer in peers where !previous.contains(peer) || !wasRunning {
            if wantsLink(peer) { sendHello(to: peer, minInterval: 10) }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        maintenance?.cancel()
        maintenance = nil
        pool.stop()
        lastHello.removeAll()
    }

    /// Recomputes the tags to listen for (new contact, new day, new key).
    func refreshSubscription() {
        let today = Self.dayIndex()
        var owners: [String: String] = [:]
        // Yesterday and tomorrow too, so a clock that's a bit off still lines up.
        for peer in peers {
            for day in (today - 1)...(today + 1) {
                if let tag = crypto.tag(peer, day) { owners[tag] = peer }
            }
        }
        tagOwners = owners
        subscribedDay = today
        pool.setTags(owners.keys.sorted())
    }

    private func startMaintenance() {
        maintenance = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        if Self.dayIndex() != subscribedDay { refreshSubscription() }
        for peer in peers where wantsLink(peer) {
            sendHello(to: peer, minInterval: 85)
        }
    }

    // MARK: Sending

    /// Says "I'm here" to one contact, at most once per `minInterval`.
    func sendHello(to peerID: String, minInterval: TimeInterval = 85) {
        guard isRunning else { return }
        let now = Date()
        if let last = lastHello[peerID], now.timeIntervalSince(last) < minInterval { return }
        lastHello[peerID] = now
        publish(NostrBody(kind: .hello, ts: Int(now.timeIntervalSince1970), from: myID(), signal: nil), to: peerID)
    }

    /// Sends a WebRTC offer or answer to one contact.
    func send(_ signal: LinkSignal, to peerID: String) {
        guard isRunning else { return }
        let kind: NostrBody.Kind = signal.kind == .offer ? .offer : .answer
        publish(NostrBody(kind: kind, ts: Int(Date().timeIntervalSince1970), from: myID(), signal: signal), to: peerID)
    }

    private func publish(_ body: NostrBody, to peerID: String) {
        guard let tag = crypto.tag(peerID, Self.dayIndex()),
              let json = try? JSONEncoder().encode(body),
              let sealed = crypto.seal(Self.compress(json), peerID) else {
            onLog?("Couldn't prepare a \(body.kind.rawValue) for \(peerID)")
            return
        }
        let now = Int(Date().timeIntervalSince1970)
        let tags = [["t", tag], ["expiration", String(now + 300)]]
        guard let event = NostrEvent.signed(kind: Self.eventKind, tags: tags, content: sealed.base64EncodedString(), createdAt: now) else {
            onLog?("Couldn't sign a Nostr event")
            return
        }
        pool.publish(event)
    }

    // MARK: Receiving

    private func receive(_ event: NostrEvent) {
        guard event.kind == Self.eventKind,
              let peerID = event.tagValues(named: "t").compactMap({ tagOwners[$0] }).first,
              event.content.utf8.count < 64_000,
              let sealed = Data(base64Encoded: event.content),
              let packed = crypto.open(sealed, peerID),
              let body = try? JSONDecoder().decode(NostrBody.self, from: Self.decompress(packed)) else { return }

        // Our own events come back to us (same tag): they name us as sender.
        guard body.v == 1, body.from == peerID else { return }
        let age = abs(Int(Date().timeIntervalSince1970) - body.ts)
        guard age <= Self.maxClockDifference else {
            onLog?("Dropped a stale message from \(peerID) (\(age)s off: check both devices' clocks)")
            return
        }

        switch body.kind {
        case .hello:
            onHello?(peerID)
        case .offer, .answer:
            guard let signal = body.signal, signal.fromID == peerID,
                  (body.kind == .offer) == (signal.kind == .offer) else { return }
            onSignal?(peerID, signal)
        }
    }

    // MARK: Compression

    private static func compress(_ data: Data) -> Data {
        (try? (data as NSData).compressed(using: .zlib) as Data) ?? data
    }

    private static func decompress(_ data: Data) -> Data {
        (try? (data as NSData).decompressed(using: .zlib) as Data) ?? data
    }
}
