import Foundation

/// All access is serialized by MeloSyncService. A server change must never forward the
/// previous server's pending plays. Keep a separate outbox and archive for each endpoint.
struct MeloSyncStorage {
    struct Outbox: Codable {
        var pending: [MeloSyncEvent] = []
        var draft: MeloSyncEvent?
        var blocked = false
        var lastSync: Date?
        var backfill = false
    }

    static let capacity = 5000
    private let statsURL: URL
    private let server: String
    private var directory: URL { statsURL.deletingLastPathComponent() }
    private var queueURL: URL { directory.appending(path: "melosync-queue.json") }
    private var historyRoot: URL { directory.appending(path: "melosync-history", directoryHint: .isDirectory) }
    private var historyURL: URL { historyRoot.appending(path: server, directoryHint: .isDirectory) }
    private var otherServers: [String: Outbox] = [:]
    var queue = Outbox()

    init(statsURL: URL, serverURL: String) {
        self.statsURL = statsURL
        server = MeloSyncEvent.digest(serverURL)
    }

    mutating func load() throws {
        if FileManager.default.fileExists(atPath: queueURL.path) {
            otherServers = try JSONDecoder().decode([String: Outbox].self, from: Data(contentsOf: queueURL))
            queue = otherServers.removeValue(forKey: server) ?? Outbox()
        }
        // A persisted draft belongs to a session interrupted by termination or a crash.
        if let draft = queue.draft { try finish(draft) }
    }

    func persist() throws {
        var all = otherServers
        all[server] = queue
        try write(all, to: queueURL)
    }

    mutating func finish(_ event: MeloSyncEvent) throws {
        queue.draft = nil
        if !queue.pending.contains(where: { $0.clientEventId == event.clientEventId }) {
            queue.pending.append(event)
        }
        if queue.pending.count > Self.capacity {
            queue.pending.removeFirst(queue.pending.count - Self.capacity)
        }
        try persist()

        // Schema 1 of listening-stats.json contains only daily aggregates and pruned rankings.
        // Keep exact opt-in plays separately, one small atomic file per UTC day. Even events
        // evicted by the queue limit remain available for a requested historical replay.
        let day = event.playedAt.prefix(10)
        guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { throw MeloSyncError.storage }
        let url = historyURL.appending(path: "\(day).json")
        var archive: [MeloSyncEvent]
        do {
            archive = FileManager.default.fileExists(atPath: url.path) ? try events(at: url) : []
        } catch {
            // Preserve the unreadable file and keep archiving new plays without overwriting it.
            let recovery = historyURL.appending(path: "\(day)-\(MeloSyncEvent.digest(event.clientEventId)).json")
            try write([event], to: recovery)
            return
        }
        if !archive.contains(where: { $0.clientEventId == event.clientEventId }) {
            archive.append(event)
            try write(archive, to: url)
        }
    }

    func history() throws -> (files: [URL], hasAggregates: Bool) {
        var hasAggregates = false
        if FileManager.default.fileExists(atPath: statsURL.path) {
            let document = try JSONDecoder().decode(ListeningStatsDocument.self, from: Data(contentsOf: statsURL))
            hasAggregates = !document.days.isEmpty
        }
        guard FileManager.default.fileExists(atPath: historyURL.path) else { return ([], hasAggregates) }
        let files = try FileManager.default.contentsOfDirectory(at: historyURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        return (files, hasAggregates)
    }

    func events(at url: URL) throws -> [MeloSyncEvent] {
        try JSONDecoder().decode([MeloSyncEvent].self, from: Data(contentsOf: url))
    }

    mutating func clear() throws {
        let blocked = queue.blocked
        queue = Outbox(blocked: blocked)
        otherServers.removeAll()
        for url in [queueURL, historyRoot] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        if blocked { try persist() }
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
