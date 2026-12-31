import Combine
import Foundation

@MainActor
final class MeloSyncModel: ObservableObject {
    let service: MeloSyncService
    @Published private(set) var config: MeloSyncConfig
    @Published private(set) var status = MeloSyncStatus()
    @Published private(set) var hasToken = false
    @Published private(set) var isSaving = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var revision = 0

    private let defaults: UserDefaults
    private weak var store: ListeningStatsStore?
    private var observation: Task<Void, Never>?
    private var submission: Task<Void, Never>?
    private var recordingGeneration = 0

    init(store: ListeningStatsStore, defaults: UserDefaults = .standard, service: MeloSyncService? = nil) {
        let config = MeloSyncConfig.load(defaults)
        self.defaults = defaults
        self.store = store
        self.config = config
        self.service = service ?? MeloSyncService(config: config, statsURL: store.storageURL)
        store.onClear = { [weak self] in
            self?.submit { await $0.clearRecords() }
            self?.revision &+= 1
        }
        if config.isEnabled {
            Task { [weak self] in _ = await self?.save(config) }
        }
    }

    deinit { observation?.cancel() }

    func checkSavedToken() async {
        guard !isSaving, !status.isConfigured, !config.serverURL.isEmpty else { return }
        do { hasToken = try await service.hasToken() }
        catch { errorMessage = MeloSyncError.keychain.message }
    }

    @discardableResult
    func save(_ value: MeloSyncConfig, token: String? = nil) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        let next = value.normalized
        do {
            if observation == nil {
                observation = Task { [weak self, updates = service.updates] in
                    for await update in updates { self?.status = update }
                }
            }
            await submission?.value
            try await service.configure(next, token: token)
            if !next.isEnabled || next.serverURL != config.serverURL { recordingGeneration &+= 1 }
            config = next
            config.save(defaults)
            status = await service.status
            if next.isEnabled { hasToken = true }
            errorMessage = nil
            revision &+= 1
            if next.isEnabled {
                store?.onPlay = { [weak self, generation = recordingGeneration] play, finished in
                    guard let self, generation == self.recordingGeneration else { return }
                    self.submit { await $0.record(play, finished: finished, server: next.serverURL) }
                }
            } else {
                store?.onPlay = nil
            }
            return true
        } catch {
            errorMessage = (error as? MeloSyncError ?? .keychain).message
            return false
        }
    }

    func clearToken() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            await submission?.value
            try await service.deleteToken()
            config.isEnabled = false
            config.save(defaults)
            store?.onPlay = nil
            recordingGeneration &+= 1
            revision &+= 1
            hasToken = false
            status = await service.status
            errorMessage = nil
        } catch { errorMessage = MeloSyncError.keychain.message }
    }

    // Preserve the order of qualification, pause, completion and clear across actor hops.
    private func submit(_ operation: @escaping @Sendable (MeloSyncService) async -> Void) {
        submission = Task { [previous = submission, service] in
            await previous?.value
            await operation(service)
        }
    }

    func waitForStorage() async { await submission?.value }
}

@MainActor
final class MeloSyncStatsModel: ObservableObject {
    enum Scope: String, CaseIterable { case local = "本机", all = "全部设备" }
    struct Snapshot {
        let summary: MeloSyncSummary
        let date: Date
    }

    @Published var scope = Scope.local
    @Published var period = ListeningStatsPeriod.range(.week7)
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private var cache: [ListeningStatsPeriod: Snapshot] = [:]
    private var request = 0

    var snapshot: Snapshot? { scope == .all ? cache[period] : nil }

    func reset() {
        request &+= 1
        scope = .local
        cache.removeAll()
        loading = false
        error = nil
    }

    func refresh(from service: MeloSyncService) async {
        request &+= 1
        let current = request
        error = nil
        loading = scope == .all
        guard loading else { return }
        let selected = period
        defer { if request == current { loading = false } }
        do {
            let summary = try await service.summary(selected)
            guard request == current, scope == .all, period == selected, !Task.isCancelled else { return }
            cache[selected] = Snapshot(summary: summary, date: Date())
        } catch is CancellationError {
            return
        } catch {
            guard request == current, scope == .all, period == selected else { return }
            let reason = (error as? MeloSyncError ?? .unavailable).message
            self.error = reason + (snapshot == nil ? "。可切回本机查看。" : "。当前显示上次的汇总。")
        }
    }
}
