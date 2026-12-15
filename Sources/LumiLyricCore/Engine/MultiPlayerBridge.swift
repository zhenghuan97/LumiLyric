import AppKit
import QuartzCore

public struct MusicSourceArbiter: Sendable {
    public struct Candidate: Sendable {
        public let status: PlaybackStatus
        public let lastActivity: UInt64

        public init(status: PlaybackStatus, lastActivity: UInt64) {
            self.status = status
            self.lastActivity = lastActivity
        }
    }

    public static func activeSource(in candidates: [MusicPlayerSource: Candidate]) -> MusicPlayerSource? {
        MusicPlayerSource.allCases.filter { source in
            guard let candidate = candidates[source] else { return false }
            return candidate.status != .notRunning
        }.max { lhs, rhs in
            guard let left = candidates[lhs], let right = candidates[rhs] else { return false }
            if (left.status == .playing) != (right.status == .playing) { return right.status == .playing }
            if (left.status == .paused) != (right.status == .paused) { return right.status == .paused }
            return left.lastActivity < right.lastActivity
        }
    }
}

struct TrackChangeRecovery {
    static let refreshDelays: [Duration] = [.milliseconds(350), .milliseconds(750), .seconds(1.3), .seconds(2)]

    let previous: SpotifySnapshot

    func hasNewTrack(_ sample: SpotifySnapshot?) -> Bool {
        guard let sample, let track = sample.track, track.id != previous.track?.id else { return false }
        return sample.status == .playing || (previous.status != .playing && sample.status == .paused)
    }
}

@MainActor
final class MultiPlayerBridge {
    private let players: [MusicPlayerSource: SpotifyBridge]
    private let netease = NetEasePlayerBridge()
    private var enabled: Set<MusicPlayerSource> = []
    private var snapshots: [MusicPlayerSource: SpotifySnapshot] = [:]
    private var activity: [MusicPlayerSource: UInt64] = [:]
    private var sequence: UInt64 = 0
    private var trackChangeRefreshes: [MusicPlayerSource: Task<Void, Never>] = [:]
    private(set) var activeSource: MusicPlayerSource?
    var onSnapshot: ((SpotifySnapshot, Bool) -> Void)?
    var onError: ((String) -> Void)?
    var onNetEaseConnectionChange: ((NetEaseConnectionState) -> Void)?
    var netEaseConnection: NetEaseConnectionState { netease.connection }
    var snapshot: SpotifySnapshot {
        activeSource.flatMap { snapshots[$0] }
            ?? SpotifySnapshot(status: .notRunning, track: nil, position: 0, sampledAt: CACurrentMediaTime())
    }

    init(spotify: SpotifyBridge) {
        players = [.spotify: spotify, .appleMusic: SpotifyBridge(source: .appleMusic)]
        for (source, player) in players {
            player.onSnapshotUpdate = { [weak self] sample, force in self?.receive(sample, from: source, force: force) }
            player.onError = { [weak self] message in
                guard let self, self.enabled.contains(source),
                      self.activeSource == nil || self.activeSource == source else { return }
                self.onError?(message)
            }
        }
        netease.onSnapshot = { [weak self] sample in self?.receive(sample, from: .neteaseMusic, force: false) }
        netease.onConnectionChange = { [weak self] state in self?.onNetEaseConnectionChange?(state) }
    }

    func configure(_ config: ThemeConfig) {
        var sources: Set<MusicPlayerSource> = []
        if config.enableSpotifySource != false { sources.insert(.spotify) }
        if config.enableAppleMusicSource != false { sources.insert(.appleMusic) }
        if config.enableNetEaseSource != false { sources.insert(.neteaseMusic) }
        setEnabled(sources)
    }

    func stop() { setEnabled([]) }

    private func setEnabled(_ sources: Set<MusicPlayerSource>) {
        let previous = enabled
        guard previous != sources else { return }
        enabled = sources
        for source in previous.subtracting(sources) {
            trackChangeRefreshes.removeValue(forKey: source)?.cancel()
            snapshots[source] = nil
            activity[source] = nil
            players[source]?.stop()
            if source == .neteaseMusic { netease.stop() }
        }
        publish(from: nil, force: true)
        for source in sources.subtracting(previous) {
            players[source]?.start()
            if source == .neteaseMusic { netease.start() }
        }
    }

    func refresh() {
        for source in enabled { players[source]?.refresh(forceSnap: true) }
        if enabled.contains(.neteaseMusic) { netease.refresh() }
    }

    func playPause() {
        if activeSource == .neteaseMusic { netease.playPause() }
        else { activeSource.flatMap { players[$0] }?.playPause() }
    }

    // Timers must never resume a player that paused after its last snapshot.
    func pause() {
        if activeSource == .neteaseMusic { netease.pause() }
        else { activeSource.flatMap { players[$0] }?.pause() }
    }

    func nextTrack() {
        guard let source = activeSource else { return }
        if source == .neteaseMusic { netease.nextTrack() }
        else { players[source]?.nextTrack() }
        refreshAfterTrackChange(from: source, previous: snapshot)
    }

    func previousTrack() {
        guard let source = activeSource else { return }
        if source == .neteaseMusic { netease.previousTrack() }
        else { players[source]?.previousTrack() }
        refreshAfterTrackChange(from: source, previous: snapshot)
    }

    func seek(to seconds: Double) {
        if activeSource == .neteaseMusic { netease.seek(seconds) }
        else { activeSource.flatMap { players[$0] }?.seek(to: seconds) }
    }

    func playTrack(_ entry: PlaylistEntry) {
        guard let player = players[entry.source] else { return }
        player.playTrack(entry)
        refreshAfterTrackChange(from: entry.source, previous: snapshot)
    }

    func setShuffle(_ enabled: Bool) {
        guard let source = activeSource, let player = players[source] else { return }
        player.setShuffle(enabled)
    }

    func setRepeat(_ mode: RepeatMode) {
        guard let source = activeSource, let player = players[source] else { return }
        player.setRepeat(mode)
    }

    func fetchCurrentPlaylist() async -> PlaylistState? {
        guard let source = activeSource, let player = players[source] else { return nil }
        return await player.fetchCurrentPlaylist()
    }

    private func receive(_ sample: SpotifySnapshot, from source: MusicPlayerSource, force: Bool) {
        guard enabled.contains(source) else { return }
        let previous = snapshots[source]
        if source == activeSource, let previous, previous.status == .playing,
           sample.track == nil, trackChangeRefreshes[source] == nil,
           sample.status != .notRunning || !NSRunningApplication.runningApplications(
               withBundleIdentifier: source.bundleIdentifier
           ).isEmpty {
            refreshAfterTrackChange(from: source, previous: previous)
        }
        if sample.status == .playing, becameActive(sample, after: previous) {
            sequence &+= 1
            activity[source] = sequence
        }
        snapshots[source] = sample
        publish(from: source, force: force)
    }

    private func refreshAfterTrackChange(from source: MusicPlayerSource, previous: SpotifySnapshot) {
        trackChangeRefreshes[source]?.cancel()
        let recovery = TrackChangeRecovery(previous: previous)
        trackChangeRefreshes[source] = Task { @MainActor [weak self] in
            for delay in TrackChangeRecovery.refreshDelays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, self.enabled.contains(source) else { return }
                if recovery.hasNewTrack(self.snapshots[source]) { break }
                if source == .neteaseMusic { self.netease.refresh() }
                else { self.players[source]?.refresh() }
            }
            self?.trackChangeRefreshes[source] = nil
        }
    }

    private func becameActive(_ sample: SpotifySnapshot, after previous: SpotifySnapshot?) -> Bool {
        guard let previous, previous.status == .playing, previous.track?.id == sample.track?.id else {
            return true
        }
        let advance = sample.position - previous.position
        let elapsed = max(0, sample.sampledAt - previous.sampledAt)
        return abs(advance) > 0.05 && abs(advance - elapsed) > 2
    }

    private func publish(from source: MusicPlayerSource?, force: Bool) {
        let previous = activeSource
        activeSource = MusicSourceArbiter.activeSource(in: Dictionary(uniqueKeysWithValues: snapshots.map { source, value in
            (source, .init(status: value.status, lastActivity: activity[source] ?? 0))
        }))
        if previous != activeSource || source == activeSource {
            onSnapshot?(snapshot, force || previous != activeSource)
        }
    }
}

