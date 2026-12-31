import Foundation

struct MeloSyncStatus: Sendable, Equatable {
    var isConfigured = false
    var isSyncing = false
    var blocked = false
    var failed = false
    var pending = 0
    var lastSync: Date?
    var message = "尚未启用多端同步"
}

/// Owns Keychain operations, the durable outbox and the single upload loop.
/// No code on the playback path waits for file access, hashing, or network I/O.
actor MeloSyncService {
    nonisolated let updates: AsyncStream<MeloSyncStatus>
    private let continuation: AsyncStream<MeloSyncStatus>.Continuation
    private(set) var status = MeloSyncStatus() {
        didSet { continuation.yield(status) }
    }

    private let credentials: any MeloSyncTokenStore
    private let statsURL: URL
    private let injectedSession: URLSession?
    private lazy var session: URLSession = {
        if let injectedSession { return injectedSession }
        let ephemeral = URLSessionConfiguration.ephemeral
        ephemeral.urlCache = nil
        ephemeral.httpCookieStorage = nil
        ephemeral.urlCredentialStorage = nil
        return URLSession(configuration: ephemeral)
    }()
    private let debounce: Duration
    private let retryDelays: [Duration]
    private var config: MeloSyncConfig
    private var storage: MeloSyncStorage
    private var loaded = false
    private var client: MeloSyncAPI?
    private var generation = 0
    private var failures = 0
    private var timer: Task<Void, Never>?
    private var upload: Task<Void, Never>?

    init(config: MeloSyncConfig, statsURL: URL, credentials: any MeloSyncTokenStore = KeychainStore(),
         session: URLSession? = nil, debounce: Duration = .seconds(2),
         retryDelays: [Duration] = [.seconds(30), .seconds(120), .seconds(300), .seconds(900)]) {
        self.config = config.normalized
        self.statsURL = statsURL
        self.credentials = credentials
        self.debounce = debounce
        self.retryDelays = retryDelays
        storage = MeloSyncStorage(statsURL: statsURL, serverURL: config.normalized.serverURL)
        injectedSession = session
        (updates, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        timer?.cancel()
        upload?.cancel()
        continuation.finish()
    }

    func hasToken() throws -> Bool { try credentials.read()?.serverURL == config.serverURL }

    func configure(_ next: MeloSyncConfig, token: String? = nil) throws {
        let next = next.normalized
        let changedServer = next.serverURL != config.serverURL
        guard next.isEnabled else {
            cancelWork()
            config.isEnabled = false
            client = nil
            loaded = false
            publish("同步已关闭，听歌统计仅保存在本机")
            return
        }
        guard next.validationMessage == nil, !changedServer || token != nil else {
            throw MeloSyncError.configuration
        }
        let replacement = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let credential = try replacement.map { MeloSyncCredential(serverURL: next.serverURL, token: $0) }
            ?? credentials.read()
        guard let credential, credential.serverURL == next.serverURL else { throw MeloSyncError.configuration }
        let api = try MeloSyncAPI(config: next, token: credential.token, session: session)
        var disk = storage
        if !loaded || changedServer {
            disk = MeloSyncStorage(statsURL: statsURL, serverURL: next.serverURL)
            do { try disk.load() } catch { throw MeloSyncError.storage }
        }
        if replacement != nil {
            disk.queue.blocked = false
            do { try disk.persist() } catch { throw MeloSyncError.storage }
            try credentials.save(credential)
        }
        cancelWork()
        storage = disk
        loaded = true
        client = api
        config = next
        publish("多端同步已启用")
        if !storage.queue.pending.isEmpty || storage.queue.backfill { schedule(after: debounce) }
    }

    func deleteToken() throws {
        try credentials.delete()
        cancelWork()
        client = nil
        loaded = false
        config.isEnabled = false
        publish("已清除设备令牌，自动同步已关闭")
    }

    func clearRecords() {
        cancelWork()
        do {
            try storage.clear()
            publish("本机同步记录已清空")
        } catch { publish(MeloSyncError.storage.message, failed: true) }
    }

    func record(_ play: ListeningPlay, finished: Bool, server: String? = nil) {
        guard client != nil, server == nil || server == config.serverURL,
              let event = MeloSyncEvent(play, config: config) else { return }
        do {
            // MeloSync skips an already-seen event ID. Do not submit the 15-second
            // checkpoint as a final play or the rest of the song would never count.
            if finished {
                try storage.finish(event)
                if upload == nil { schedule(after: debounce) }
            } else {
                storage.queue.draft = event
                try storage.persist()
            }
            publish(status.message, failed: status.failed)
        } catch { publish(MeloSyncError.storage.message, failed: true) }
    }

    func summary(_ period: ListeningStatsPeriod) async throws -> MeloSyncSummary {
        guard let client else { throw MeloSyncError.configuration }
        guard !storage.queue.blocked else { throw MeloSyncError.unauthorized }
        let revision = generation
        do {
            let result = try await client.summary(period)
            guard revision == generation else { throw CancellationError() }
            return result
        } catch {
            guard revision == generation else { throw CancellationError() }
            if error as? MeloSyncError == .unauthorized { blockUploads() }
            throw error
        }
    }

    func testConnection() async {
        do {
            _ = try await summary(.today)
            publish("连接成功，设备令牌有效")
        } catch let error as MeloSyncError { publish(error.message, failed: true) }
        catch { /* Superseded by a settings change. */ }
    }

    func flush(includingHistory: Bool = false) async {
        guard client != nil, !storage.queue.blocked else { return }
        if let upload {
            if includingHistory {
                storage.queue.backfill = true
                try? storage.persist()
            }
            await upload.value
            return
        }
        timer?.cancel()
        timer = nil
        if includingHistory { storage.queue.backfill = true }
        let revision = generation
        let job = Task { await self.drain(revision: revision) }
        upload = job
        publish("正在同步…")
        await job.value
    }

    private func drain(revision: Int) async {
        guard revision == generation, let client else { return }
        var uploaded = Set<String>()
        var hasAggregates = false
        var retry: Duration?
        var result: String
        var failed = false
        do {
            try storage.persist()
            // Match acknowledged IDs, not positions. New plays may arrive (and the
            // oldest entry may be evicted) while a request is in flight.
            while !storage.queue.pending.isEmpty {
                let batch = Array(storage.queue.pending.prefix(MeloSyncAPI.batchSize))
                try await client.push(batch)
                guard revision == generation else { return }
                let ids = Set(batch.map(\.clientEventId))
                uploaded.formUnion(ids)
                storage.queue.pending.removeAll { ids.contains($0.clientEventId) }
                storage.queue.lastSync = Date()
                try storage.persist()
            }
            if storage.queue.backfill {
                let history: (files: [URL], hasAggregates: Bool)
                do { history = try storage.history() } catch { throw MeloSyncError.history }
                hasAggregates = history.hasAggregates
                for file in history.files {
                    let events: [MeloSyncEvent]
                    do { events = try storage.events(at: file).filter { !uploaded.contains($0.clientEventId) } }
                    catch { throw MeloSyncError.history }
                    for index in stride(from: 0, to: events.count, by: MeloSyncAPI.batchSize) {
                        let batch = Array(events[index...].prefix(MeloSyncAPI.batchSize))
                        try await client.push(batch)
                        guard revision == generation else { return }
                        uploaded.formUnion(batch.map(\.clientEventId))
                        storage.queue.lastSync = Date()
                    }
                }
                if uploaded.isEmpty {
                    // Even an empty first sync should validate the destination and token.
                    _ = try await client.summary(.today)
                    guard revision == generation else { return }
                    storage.queue.lastSync = Date()
                }
                storage.queue.backfill = false
                try storage.persist()
            }
            failures = 0
            result = uploaded.isEmpty ? "暂无可补传的明细" : "同步完成，已核对 \(uploaded.count) 条播放明细"
            if hasAggregates { result += "。仅按天汇总的旧记录保留在本机。" }
            if !storage.queue.pending.isEmpty { retry = debounce }
        } catch {
            guard revision == generation else { return }
            let failure = error as? MeloSyncError ?? .storage
            failed = true
            result = failure.message
            if failure == .unauthorized { blockUploads(); return }
            if failure == .unavailable, !retryDelays.isEmpty {
                retry = retryDelays[min(failures, retryDelays.count - 1)]
                failures += 1
                result = "暂时无法连接服务器，已保留记录，稍后自动重试"
            }
        }
        upload = nil
        publish(result, failed: failed)
        if let retry { schedule(after: retry) }
    }

    private func cancelWork() {
        generation &+= 1
        timer?.cancel()
        timer = nil
        upload?.cancel()
        upload = nil
        failures = 0
    }

    private func blockUploads() {
        cancelWork()
        storage.queue.blocked = true
        try? storage.persist()
        publish(MeloSyncError.unauthorized.message)
    }

    private func schedule(after delay: Duration) {
        guard client != nil, !storage.queue.blocked else { return }
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    private func publish(_ message: String, failed: Bool = false) {
        let blocked = client != nil && storage.queue.blocked
        status = MeloSyncStatus(isConfigured: client != nil, isSyncing: upload != nil, blocked: blocked,
                                failed: failed || blocked,
                                pending: storage.queue.pending.count + (storage.queue.draft == nil ? 0 : 1),
                                lastSync: storage.queue.lastSync,
                                message: blocked ? MeloSyncError.unauthorized.message : message)
    }
}
