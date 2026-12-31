import AppKit
import Combine
import Foundation
import QuartzCore
import ServiceManagement
import UniformTypeIdentifiers

enum PlaybackTransport: Hashable {
    case playPause, next, previous
}

struct PlaybackTransportGate {
    private var lastDispatch: [PlaybackTransport: TimeInterval] = [:]
    private var lastMouseRelease: [PlaybackTransport: TimeInterval] = [:]

    mutating func accepts(_ action: PlaybackTransport, at now: TimeInterval,
                          mouseReleaseTimestamp: TimeInterval? = nil) -> Bool {
        if let mouseReleaseTimestamp {
            guard lastMouseRelease[action] != mouseReleaseTimestamp else { return false }
            lastMouseRelease[action] = mouseReleaseTimestamp
        }
        guard lastDispatch[action].map({ now - $0 >= 0.16 }) ?? true else { return false }
        lastDispatch[action] = now
        return true
    }
}

public enum PlayerLaunchPolicy {
    public static func targetSource(
        active: MusicPlayerSource?,
        track: TrackInfo?,
        enabled: Set<MusicPlayerSource>,
        running: Set<MusicPlayerSource>,
        installed: Set<MusicPlayerSource>
    ) -> MusicPlayerSource? {
        if let active { return active }
        if let track, !track.isDemo { return track.source }
        if let runningEnabled = MusicPlayerSource.allCases.first(where: { enabled.contains($0) && running.contains($0) }) {
            return runningEnabled
        }
        if let installedEnabled = MusicPlayerSource.allCases.first(where: { enabled.contains($0) && installed.contains($0) }) {
            return installedEnabled
        }
        return nil
    }
}

@MainActor
public final class LyricsViewModel: ObservableObject {
    public let themeStore: ThemeStore
    public let spotifyBridge: SpotifyBridge
    private let players: MultiPlayerBridge
    private var isStarted = false
    private var transportGate = PlaybackTransportGate()
    public let artworkManager: ArtworkManager
    public let lyricsService: LyricsService
    public let backdropSampler: DesktopLuminanceSampler
    public let audioDeviceManager: AudioDeviceManager
    public let sleepTimer: SleepTimerController
    public let quotesStore: LyricQuotesStore
    public let statsStore: ListeningStatsStore
    let meloSync: MeloSyncModel
    public var listeningStatsStore: ListeningStatsStore { statsStore }
    private var listeningTracker: ListeningSessionTracker

    /// Live listening seconds accumulated today (in-memory, updated without extra timers).
    public var todayListeningSeconds: Double {
        statsStore.todaySeconds()
    }

    /// Monotonic revision for UI subscribers that do not observe `statsStore` directly.
    public var statsVersion: Int {
        statsStore.revision
    }

    @Published public var isDemoMode: Bool = false {
        didSet {
            if isDemoMode != oldValue {
                handleModeSwitch()
            }
        }
    }

    @Published public private(set) var currentTrack: TrackInfo? {
        didSet { updateDisplayMetadata() }
    }
    @Published public private(set) var playbackStatus: PlaybackStatus = .notRunning
    @Published public private(set) var timeline: PlaybackTimeline = PlaybackTimeline() {
        didSet { if isDemoMode { scheduleDemoEnd() } }
    }
    @Published public private(set) var lyricDocument: LyricDocument? {
        didSet {
            if oldValue != lyricDocument { clearLoop(silently: true) }
            updateDisplayLyrics()
        }
    }
    @Published public private(set) var displayLyrics: LyricDocument?
    public private(set) var displayTitle = ""
    public private(set) var displayArtist = ""
    public private(set) var displayAlbum = ""

    public var displaySubtitle: String {
        displayAlbum.isEmpty ? displayArtist : "\(displayArtist) · \(displayAlbum)"
    }

    private func updateDisplayMetadata() {
        displayTitle = displayText(currentTrack?.title ?? "")
        displayArtist = displayText(currentTrack?.artist ?? "")
        displayAlbum = displayText(currentTrack?.album ?? "")
    }
    private var simplifiesText = false

    public var activePlayerSource: MusicPlayerSource? { players.activeSource }
    public var playerConnectionStatus: PlaybackStatus { players.snapshot.status }
    /// How Melo currently reads NetEase Music, shown in Settings.
    @Published public private(set) var netEaseConnection: NetEaseConnectionState = .disabled

    public func displayText(_ text: String) -> String {
        simplifiesText ? LyricTextConverter.toSimplified(text) : text
    }

    private func updateDisplayLyrics() {
        guard let doc = lyricDocument, simplifiesText else {
            displayLyrics = lyricDocument
            return
        }
        displayLyrics = LyricDocument(
            trackKey: doc.trackKey, source: doc.source, sourceLabel: doc.sourceLabel,
            lines: doc.lines.map { line in
                LyricLine(id: line.id, startTime: line.startTime, endTime: line.endTime,
                          text: displayText(line.text), translation: line.translation.map(displayText),
                          words: line.words.map { LyricWord(startTime: $0.startTime, duration: $0.duration,
                                                           text: displayText($0.text)) },
                          romanization: line.romanization)
            }, offsetFromFile: doc.offsetFromFile, isSynced: doc.isSynced
        )
    }
    @Published public private(set) var candidates: [LyricCandidate] = []
    @Published public private(set) var selectedCandidateIndex: Int = 0
    @Published public private(set) var isLoadingLyrics: Bool = false
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var activeErrorBanner: String?
    @Published public private(set) var playlistState: PlaylistState = PlaylistState()
    @Published public private(set) var isShuffling: Bool = false
    @Published public private(set) var repeatMode: RepeatMode = .off
    @Published public private(set) var loopingLine: LyricLine?
    @Published public private(set) var frontmostAppBundleID: String? {
        didSet { updateExclusion(for: themeStore.config) }
    }
    @Published public private(set) var isSuppressedByExcludedApp = false {
        didSet { updateMenuBarTickerState() }
    }
    @Published public var isImmersiveModeActive: Bool = false {
        didSet { updateMenuBarTickerState() }
    }
    var overlaysSuppressed: Bool { isImmersiveModeActive || isSuppressedByExcludedApp }
    var menuBarLyricsEnabled: Bool { themeStore.config.showMenuBarLyrics && !overlaysSuppressed }
    public var isControlPanelOpen: Bool { controlPanelFrame != nil }
    weak var controlPanelWindow: NSWindow? {
        didSet { controlPanelGeometryDidChange.send() }
    }
    var controlPanelFrame: CGRect? {
        guard let window = controlPanelWindow, window.isVisible, window.isOnActiveSpace,
              window.alphaValue > 0 else { return nil }
        return window.frame
    }
    let controlPanelGeometryDidChange = PassthroughSubject<Void, Never>()
    var onCloseControls: (() -> Void)?
    @Published var floatingLyricsStatusMessage: String?
    @Published var raisedNotchFrame: CGRect?
    @Published var compactNotchLyricFrame: CGRect?

    /// Light snapshot for AppKit menu bar text & demo wrap-around (timer ONLY runs while actively playing)
    @Published public private(set) var menuBarDisplayText: String = ""

    public var onOpenSettings: (() -> Void)?
    public var onOpenSettingsSection: ((String) -> Void)?
    public var onOpenPopover: (() -> Void)?
    public var onResetFloatingPosition: (() -> Void)?
    public var onToggleImmersiveMode: (() -> Void)?

    private var cancellables = Set<AnyCancellable>()
    private var lyricsTask: Task<Void, Never>?
    private var playlistTask: Task<Void, Never>?
    private var playlistVisible = false
    var playlistReader: @MainActor () async -> PlaylistState?
    private var lyricsGeneration: UInt64 = 0
    private var menuBarTickTimer: Timer?
    private var demoEndTask: Task<Void, Never>?
    var isMenuBarTickerRunning: Bool { menuBarTickTimer != nil }
    private var lastLoadedTrackID: String?
    private var lastLoopWrapAt: TimeInterval = 0
    private var recentPlaylistsBySource: [MusicPlayerSource: [PlaylistEntry]] = [:]
    private let recentPlaylistsDefaultsKey = "com.zhenghuan.LumiLyric.recentPlaylists.v1"

    public init(
        themeStore: ThemeStore? = nil,
        spotifyBridge: SpotifyBridge? = nil,
        artworkManager: ArtworkManager? = nil,
        lyricsService: LyricsService = LyricsService(),
        backdropSampler: DesktopLuminanceSampler? = nil,
        audioDeviceManager: AudioDeviceManager? = nil,
        sleepTimer: SleepTimerController? = nil,
        quotesStore: LyricQuotesStore? = nil,
        statsStore: ListeningStatsStore? = nil
    ) {
        self.themeStore = themeStore ?? ThemeStore()
        self.spotifyBridge = spotifyBridge ?? SpotifyBridge()
        let players = MultiPlayerBridge(spotify: self.spotifyBridge)
        self.players = players
        self.playlistReader = { await players.fetchCurrentPlaylist() }
        self.artworkManager = artworkManager ?? ArtworkManager(loader: ArtworkLoader(lyricsService: lyricsService))
        self.lyricsService = lyricsService
        self.backdropSampler = backdropSampler ?? DesktopLuminanceSampler()
        self.audioDeviceManager = audioDeviceManager ?? AudioDeviceManager()
        self.sleepTimer = sleepTimer ?? SleepTimerController()
        self.quotesStore = quotesStore ?? LyricQuotesStore()
        let resolvedStatsStore = statsStore ?? ListeningStatsStore()
        self.statsStore = resolvedStatsStore
        self.meloSync = MeloSyncModel(store: resolvedStatsStore)
        self.listeningTracker = ListeningSessionTracker(store: resolvedStatsStore)

        self.themeStore.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.artworkManager.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.backdropSampler.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.audioDeviceManager.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.sleepTimer.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.quotesStore.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.statsStore.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.sleepTimer.audio = self.audioDeviceManager
        self.sleepTimer.canFadePlayback = { [weak self] in
            guard let self, !self.isDemoMode, let track = self.currentTrack, !track.isDemo else { return false }
            return self.playbackStatus == .playing && self.timeline.isPlaying
        }
        self.sleepTimer.onTriggerPause = { [weak self] in
            guard let self else { return }
            if self.playbackStatus == .playing, self.currentTrack != nil {
                if self.isDemoMode {
                    let now = CACurrentMediaTime()
                    let pos = self.timeline.rawPosition(at: now)
                    let dur = self.currentTrack?.duration ?? DemoTrackProvider.track.duration
                    self.timeline.sync(position: pos, isPlaying: false, duration: dur, at: now, forceSnap: true)
                    self.playbackStatus = .paused
                    self.updateMenuBarTickerState()
                } else {
                    self.players.pause()
                }
                self.showTransientStatus("睡眠定时已到，已暂停播放")
            } else {
                self.showTransientStatus("睡眠定时已到")
            }
        }

        self.themeStore.$config
            .sink { [weak self] config in
                guard let self else { return }
                self.updateExclusion(for: config)
                let simplifies = config.convertTraditionalToSimplified == true
                if self.simplifiesText != simplifies {
                    self.simplifiesText = simplifies
                    self.updateDisplayMetadata()
                    self.updateDisplayLyrics()
                    self.updateMenuBarText(at: CACurrentMediaTime())
                }
                if self.isStarted { self.players.configure(config) }
            }
            .store(in: &cancellables)

        self.themeStore.$config.map(\.showMenuBarLyrics).removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateMenuBarTickerState() }
            .store(in: &cancellables)

        self.players.onSnapshot = { [weak self] snapshot, forceSnap in
            if self?.isDemoMode == true { self?.objectWillChange.send() }
            self?.handleSpotifySnapshot(snapshot, forceSnap: forceSnap)
        }

        self.players.onError = { [weak self] message in
            guard let self, !self.isDemoMode else { return }
            self.activeErrorBanner = message
        }

        self.players.onNetEaseConnectionChange = { [weak self] state in
            guard let self, self.netEaseConnection != state else { return }
            self.netEaseConnection = state
        }

        self.frontmostAppBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        updateExclusion(for: self.themeStore.config)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleID = app?.bundleIdentifier ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                if self?.frontmostAppBundleID != bundleID {
                    self?.frontmostAppBundleID = bundleID
                }
            }
            .store(in: &cancellables)

        loadRecentPlaylists()
    }

    public func start() {
        isStarted = true
        players.configure(themeStore.config)
        audioDeviceManager.start()
        syncLaunchAtLoginState()
        updateMenuBarTickerState()
    }

    /// Finish a qualified play and wait only for local persistence, never a network request.
    public func prepareSyncForTermination() async {
        listeningTracker.ingest(status: .notRunning, track: nil, isDemoMode: isDemoMode)
        await meloSync.waitForStorage()
    }

    public func stop() {
        isStarted = false
        sleepTimer.cancel(restoreVolume: true)
        demoEndTask?.cancel()
        demoEndTask = nil
        players.stop()
        audioDeviceManager.stop()
        loopingLine = nil
        backdropSampler.stop()
        lyricsTask?.cancel()
        lyricsTask = nil
        setPlaylistVisible(false)
        artworkManager.loadArtwork(for: nil)
        stopMenuBarTicker()
        listeningTracker.ingest(status: .notRunning, track: nil, source: nil, isDemoMode: isDemoMode)
        _ = statsStore.flush()
    }

    public func dismissErrorBanner() {
        activeErrorBanner = nil
        spotifyBridge.clearError()
    }

    public var currentOffset: Double {
        themeStore.offset(for: currentTrack?.id)
    }

    private func updateExclusion(for config: ThemeConfig) {
        let suppressed = FocusAppExclusionPolicy.shouldSuppressOverlay(
            frontmostBundleID: frontmostAppBundleID,
            excludedBundleIDs: config.resolvedExcludedAppBundleIDs
        )
        if isSuppressedByExcludedApp != suppressed { isSuppressedByExcludedApp = suppressed }
    }

    public var isCurrentTrackInstrumental: Bool {
        guard !isDemoMode else { return false }
        return InstrumentalDetector.isInstrumental(document: displayLyrics, track: currentTrack)
    }

    public func toggleExcludedApp(bundleID: String) {
        var list = themeStore.config.resolvedExcludedAppBundleIDs
        if let idx = list.firstIndex(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            list.remove(at: idx)
        } else {
            list.append(bundleID)
        }
        themeStore.config.excludedAppBundleIDs = list
    }

    /// Exposed for deterministic unit tests of focus app suppression.
    public func setFrontmostAppBundleIDForTesting(_ bundleID: String?) {
        frontmostAppBundleID = bundleID
    }

    public var hasActivePlayback: Bool {
        if isDemoMode {
            return playbackStatus == .playing || playbackStatus == .paused
        }
        return currentTrack != nil && (playbackStatus == .playing || playbackStatus == .paused)
    }

    public func effectivePosition(at mediaTime: Double = CACurrentMediaTime()) -> Double {
        timeline.effectivePosition(at: mediaTime)
    }

    public func rawPosition(at mediaTime: Double = CACurrentMediaTime()) -> Double {
        timeline.rawPosition(at: mediaTime)
    }

    // MARK: - Playback Controls

    public func redetectPlayers() {
        isDemoMode = false
        players.refresh()
    }

    public func openActivePlayer() {
        let config = themeStore.config
        var enabled: Set<MusicPlayerSource> = []
        if config.enableSpotifySource != false { enabled.insert(.spotify) }
        if config.enableAppleMusicSource != false { enabled.insert(.appleMusic) }
        if config.enableNetEaseSource != false { enabled.insert(.neteaseMusic) }

        let running = Set(MusicPlayerSource.allCases.filter {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleIdentifier).isEmpty
        })
        let installed = Set(MusicPlayerSource.allCases.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleIdentifier) != nil
        })

        guard let source = PlayerLaunchPolicy.targetSource(
            active: activePlayerSource,
            track: currentTrack,
            enabled: enabled,
            running: running,
            installed: installed
        ) else { return }

        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) {
            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: openConfig) { _, _ in }
        } else {
            NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier).first?.activate()
        }
    }

    public func playPause() {
        guard acceptsTransport(.playPause) else { return }
        if isDemoMode {
            let now = CACurrentMediaTime()
            let pos = timeline.rawPosition(at: now)
            let nextPlaying = !timeline.isPlaying
            let dur = currentTrack?.duration ?? DemoTrackProvider.track.duration
            timeline.sync(
                position: pos,
                isPlaying: nextPlaying,
                duration: dur,
                at: now,
                forceSnap: true
            )
            playbackStatus = nextPlaying ? .playing : .paused
            updateMenuBarTickerState()
        } else {
            players.playPause()
        }
    }

    public func nextTrack() {
        guard acceptsTransport(.next) else { return }
        if isDemoMode {
            let now = CACurrentMediaTime()
            let lines = DemoTrackProvider.document(for: currentTrack?.id ?? DemoTrackProvider.track.id).lines
            guard !lines.isEmpty else { return }
            let currentIdx = timeline.activeLineIndex(in: lines, at: now) ?? -1
            let targetIdx = (currentIdx + 1) % lines.count
            seek(to: max(0, lines[targetIdx].startTime - currentOffset))
        } else {
            players.nextTrack()
        }
    }

    public func previousTrack() {
        guard acceptsTransport(.previous) else { return }
        if isDemoMode {
            let now = CACurrentMediaTime()
            let lines = DemoTrackProvider.document(for: currentTrack?.id ?? DemoTrackProvider.track.id).lines
            guard !lines.isEmpty else { return }
            let currentIdx = timeline.activeLineIndex(in: lines, at: now) ?? 0
            let targetIdx = max(0, currentIdx - 1)
            seek(to: max(0, lines[targetIdx].startTime - currentOffset))
        } else {
            players.previousTrack()
        }
    }

    // MARK: - Playlist & Track Switching

    func setPlaylistVisible(_ visible: Bool) {
        playlistVisible = visible
        if visible {
            refreshPlaylist()
        } else {
            playlistTask?.cancel()
            playlistTask = nil
        }
    }

    var currentPlaylistEntryID: String? {
        playlistState.currentEntryID ?? currentTrack?.id
    }

    public func refreshPlaylist() {
        playlistTask?.cancel()
        playlistTask = nil

        if isDemoMode {
            playlistState = DemoTrackProvider.demoPlaylistState
            return
        }

        guard let source = activePlayerSource ?? currentTrack?.source else {
            playlistState = PlaylistState(title: "播放列表", entries: [], isLiveQueue: false, isLoading: false)
            return
        }

        guard source == .appleMusic, let track = currentTrack else {
            playlistState = recentPlaylistState(for: source)
            return
        }
        playlistState = PlaylistState(isLoading: true)
        playlistTask = Task { @MainActor [weak self, playlistReader] in
            guard !Task.isCancelled else { return }
            let live = await playlistReader()
            guard let self, !Task.isCancelled, !self.isDemoMode,
                  self.currentTrack?.id == track.id,
                  (self.activePlayerSource ?? self.currentTrack?.source) == source else { return }
            self.playlistTask = nil
            if let live, !live.entries.isEmpty {
                self.playlistState = live
            } else {
                self.playlistState = self.recentPlaylistState(for: source)
            }
        }
    }

    public func selectPlaylistEntry(_ entry: PlaylistEntry) {
        if entry.isDemo || isDemoMode {
            if !isDemoMode { isDemoMode = true }
            clearLoop(silently: true)
            let demoTrack = DemoTrackProvider.track(for: entry.id)
            currentTrack = demoTrack
            lastLoadedTrackID = demoTrack.id
            playbackStatus = .playing
            let now = CACurrentMediaTime()
            let startPos = demoTrack.id == DemoTrackProvider.track.id ? 12.2 : 2.2
            timeline = PlaybackTimeline(
                anchorPosition: startPos,
                anchorMediaTime: now,
                duration: demoTrack.duration,
                isPlaying: true,
                userOffset: themeStore.restoreOffset(for: demoTrack)
            )
            artworkManager.loadArtwork(for: demoTrack)
            loadLyrics(for: demoTrack, bypassCache: false)
            sleepTimer.handleTrackChanged(newTrackID: demoTrack.id)
            playlistState = DemoTrackProvider.demoPlaylistState
            updateMenuBarTickerState()
            return
        }

        guard entry.source == (activePlayerSource ?? currentTrack?.source) else { return }
        if entry.id == currentPlaylistEntryID {
            if playbackStatus != .playing {
                playPause()
            }
            return
        }

        if entry.canDirectSwitch {
            players.playTrack(entry)
            showTransientStatus("正在切换：\(displayText(entry.title))")
        } else {
            openActivePlayer()
            showTransientStatus("已在 \(entry.source.displayName) 中打开播放器")
        }
    }

    private func recordRecentTrack(_ track: TrackInfo) {
        guard !track.isDemo, !track.title.isEmpty else { return }
        var list = recentPlaylistsBySource[track.source] ?? []
        let entry = PlaylistEntry(track: track)
        if list.first != entry {
            list.removeAll { $0.id == entry.id }
            list.insert(entry, at: 0)
            recentPlaylistsBySource[track.source] = Array(list.prefix(30))
            saveRecentPlaylists()
        }

        if !isDemoMode && !playlistState.isLiveQueue && !playlistState.isLoading
            && (activePlayerSource ?? track.source) == track.source {
            let updated = recentPlaylistState(for: track.source)
            if updated != playlistState { playlistState = updated }
        }
    }

    private func recentPlaylistState(for source: MusicPlayerSource) -> PlaylistState {
        var entries = recentPlaylistsBySource[source] ?? []
        if let currentTrack, !currentTrack.isDemo, currentTrack.source == source,
           !entries.contains(where: { $0.id == currentTrack.id }) {
            entries.insert(PlaylistEntry(track: currentTrack), at: 0)
        }
        return PlaylistState(
            title: "最近播放 · \(source.displayName)",
            entries: entries,
            subtitle: source == .appleMusic ? "无法读取当前播放列表，已显示最近播放" : "当前播放器未开放播放队列，已显示最近播放"
        )
    }

    private func loadRecentPlaylists() {
        guard let data = themeStore.defaults.data(forKey: recentPlaylistsDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: [PlaylistEntry]].self, from: data) else {
            return
        }
        var mapped: [MusicPlayerSource: [PlaylistEntry]] = [:]
        for (raw, entries) in decoded {
            if let source = MusicPlayerSource(rawValue: raw) {
                mapped[source] = entries
            }
        }
        recentPlaylistsBySource = mapped
    }

    private func saveRecentPlaylists() {
        var encoded: [String: [PlaylistEntry]] = [:]
        for (source, entries) in recentPlaylistsBySource {
            encoded[source.rawValue] = entries
        }
        guard let data = try? JSONEncoder().encode(encoded) else { return }
        themeStore.defaults.set(data, forKey: recentPlaylistsDefaultsKey)
    }

    private func acceptsTransport(_ action: PlaybackTransport) -> Bool {
        let now = CACurrentMediaTime()
        let event = NSApp?.currentEvent
        // AppKit can retain the last event when a command comes from a hotkey or code.
        let mouseRelease = event.flatMap {
            $0.type == .leftMouseUp && abs(now - $0.timestamp) < 0.16 ? $0.timestamp : nil
        }
        return transportGate.accepts(action, at: now, mouseReleaseTimestamp: mouseRelease)
    }

    public func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let now = CACurrentMediaTime()
        let clamped = max(0, timeline.duration > 0 ? min(seconds, timeline.duration) : seconds)
        timeline.seek(to: clamped, at: now)
        if !isDemoMode {
            players.seek(to: clamped)
        }
        updateMenuBarText(at: now)
    }

    // MARK: - Playback Modes & Sleep Timer

    public var supportsPlaybackModes: Bool {
        if isDemoMode { return true }
        guard let source = activePlayerSource ?? currentTrack?.source else { return false }
        return source == .spotify || source == .appleMusic
    }

    public func toggleShuffle() {
        let next = !isShuffling
        isShuffling = next
        if !isDemoMode {
            players.setShuffle(next)
        }
        showTransientStatus(next ? "已开启随机播放" : "已关闭随机播放")
    }

    public func cycleRepeat() {
        let source = activePlayerSource ?? currentTrack?.source
        let next: RepeatMode
        if !isDemoMode && source == .spotify {
            // Spotify AppleScript supports boolean repeating (off <-> all)
            next = (repeatMode == .off) ? .all : .off
        } else {
            switch repeatMode {
            case .off: next = .all
            case .all: next = .one
            case .one: next = .off
            }
        }
        repeatMode = next
        if !isDemoMode {
            players.setRepeat(next)
        }
        switch next {
        case .off: showTransientStatus("已关闭循环播放")
        case .all: showTransientStatus("已开启列表循环")
        case .one: showTransientStatus("已开启单曲循环")
        }
    }

    public func setSleepTimer(_ preset: SleepTimerPreset) {
        if case .afterCurrentTrack = preset, currentTrack == nil {
            showTransientStatus("当前暂无正在播放的歌曲")
            return
        }
        sleepTimer.start(preset: preset, currentTrackID: currentTrack?.id)
        showTransientStatus("睡眠定时：\(preset.displayName)")
    }

    public func cancelSleepTimer() {
        guard sleepTimer.isActive || sleepTimer.hasPendingRestore else { return }
        sleepTimer.cancel(restoreVolume: true)
        showTransientStatus("已取消睡眠定时")
    }

    public func cycleQuickSleepTimer() {
        switch sleepTimer.mode {
        case .inactive:
            setSleepTimer(.minutes(15))
        case .countdown:
            if sleepTimer.remainingSeconds > 20 * 60 {
                if currentTrack != nil {
                    setSleepTimer(.afterCurrentTrack)
                } else {
                    cancelSleepTimer()
                }
            } else {
                setSleepTimer(.minutes(30))
            }
        case .afterCurrentTrack:
            cancelSleepTimer()
        }
    }

    // MARK: - Copy Lyrics, Quotes Book & Single-Line Loop

    @discardableResult
    public func copyLyricLine(_ line: LyricLine, includeAttribution: Bool = false, pasteboard: NSPasteboard? = nil) -> String? {
        let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let quote = SavedLyricQuote(
            text: trimmed,
            translation: themeStore.config.showTranslation ? line.translation : nil,
            romanization: line.romanization,
            trackTitle: displayTitle,
            artist: displayArtist,
            album: displayAlbum
        )
        let output = quote.formattedCopy(includeAttribution: includeAttribution)
        let board = pasteboard ?? .general
        board.clearContents()
        board.setString(output, forType: .string)
        showTransientStatus(includeAttribution ? "已复制歌词与出处" : "已复制歌词")
        return output
    }

    @discardableResult
    public func copyCurrentLyricLine(includeAttribution: Bool = false) -> String? {
        guard let doc = displayLyrics, !doc.lines.isEmpty else {
            showTransientStatus("当前暂无可复制的歌词")
            return nil
        }
        let now = CACurrentMediaTime()
        let line: LyricLine?
        if doc.isSynced {
            line = timeline.displayLineIndex(in: doc.lines, at: now).map { doc.lines[$0] }
        } else {
            line = doc.lines.first(where: { PlaybackTimeline.hasLyricText($0.text) })
        }
        guard let line else {
            showTransientStatus("当前暂无正在唱的歌词")
            return nil
        }
        return copyLyricLine(line, includeAttribution: includeAttribution)
    }

    @discardableResult
    public func saveQuote(line: LyricLine) -> Bool {
        guard PlaybackTimeline.hasLyricText(line.text) else { return false }
        let added = quotesStore.add(
            text: line.text,
            translation: line.translation,
            romanization: line.romanization,
            trackTitle: displayTitle,
            artist: displayArtist,
            album: displayAlbum
        )
        showTransientStatus(added ? "已收藏到金句本" : (quotesStore.saveError ?? "这句已在金句本中"))
        return added
    }

    public func isQuoteSaved(line: LyricLine) -> Bool {
        quotesStore.contains(text: line.text, trackTitle: displayTitle, artist: displayArtist)
    }

    public func toggleLoop(line: LyricLine) {
        if loopingLine?.id == line.id {
            clearLoop()
            return
        }
        loopingLine = line
        lastLoopWrapAt = CACurrentMediaTime()
        seek(to: max(0, line.startTime - currentOffset))
        updateMenuBarTickerState()
        showTransientStatus("已开启单句循环")
    }

    public func clearLoop(silently: Bool = false) {
        guard loopingLine != nil else { return }
        loopingLine = nil
        updateMenuBarTickerState()
        if !silently { showTransientStatus("已退出单句循环") }
    }

    public func checkSingleLineLoop(at now: TimeInterval) {
        guard let line = loopingLine else { return }
        let effective = timeline.effectivePosition(at: now)
        if SingleLineLoopPolicy.shouldWrap(
            effectivePosition: effective,
            line: line,
            isPlaying: playbackStatus == .playing && timeline.isPlaying,
            sinceLastWrap: now - lastLoopWrapAt
        ) {
            lastLoopWrapAt = now
            seek(to: max(0, line.startTime - currentOffset))
        }
    }

    // MARK: - Offset & Lyrics Management

    public func adjustOffset(by delta: Double) {
        guard let trackID = currentTrack?.id else { return }
        themeStore.adjustOffset(for: trackID, delta: delta)
        timeline.userOffset = themeStore.offset(for: trackID)
        let formatted = String(format: "%+.1f 秒", timeline.userOffset)
        showTransientStatus("偏移 \(formatted)")
    }

    public func resetOffset() {
        guard let track = currentTrack else { return }
        themeStore.resetOffset(for: track)
        timeline.userOffset = 0
        showTransientStatus("已将歌词偏移归零")
    }

    public func refreshLyricsOnline() {
        guard let track = currentTrack else { return }
        loadLyrics(for: track, bypassCache: true)
    }

    public func switchToNextCandidate() {
        guard let track = currentTrack else { return }
        if candidates.count <= 1 {
            loadLyrics(for: track, bypassCache: true)
            return
        }
        let nextIdx = (selectedCandidateIndex + 1) % candidates.count
        selectCandidate(at: nextIdx)
    }

    public func searchLyricsManually(title: String, artist: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isDemoMode else {
            showTransientStatus("请先退出演示模式再搜索歌词")
            return
        }
        guard let track = currentTrack, !title.isEmpty else { return }
        clearLoop(silently: true)
        let current = candidates.indices.contains(selectedCandidateIndex) ? candidates[selectedCandidateIndex] : nil
        lyricsTask?.cancel()
        lyricsGeneration &+= 1
        let generation = lyricsGeneration
        isLoadingLyrics = true
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            let results = await self.lyricsService.searchLyricsManually(title: title, artist: artist, for: track)
            guard !Task.isCancelled, self.lyricsGeneration == generation,
                  self.currentTrack?.id == track.id else { return }
            self.isLoadingLyrics = false
            guard !results.isEmpty else {
                self.showTransientStatus("没有找到匹配的歌词")
                return
            }
            self.candidates = results
            self.selectedCandidateIndex = -1
            if let current {
                if let match = self.candidates.firstIndex(where: { $0.id == current.id }) {
                    self.candidates[match] = current
                    self.selectedCandidateIndex = match
                } else {
                    self.candidates.append(current)
                    self.selectedCandidateIndex = self.candidates.count - 1
                }
            }
        }
    }

    public func selectCandidate(at index: Int) {
        guard let track = currentTrack, candidates.indices.contains(index) else { return }

        clearLoop(silently: true)
        // Cancel any in-flight initial load / previous candidate resolution and advance generation
        lyricsTask?.cancel()
        lyricsGeneration &+= 1
        let expectedGen = lyricsGeneration
        let targetTrackID = track.id

        let candidate = candidates[index]

        if let doc = candidate.document, track.isDemo {
            selectedCandidateIndex = index
            isLoadingLyrics = false
            lyricDocument = doc
            activeErrorBanner = nil
            showTransientStatus("已切换：\(candidate.badgeSummary)")
            return
        }

        isLoadingLyrics = true
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            let doc = await self.lyricsService.resolveCandidate(candidate, for: track)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard self.currentTrack?.id == targetTrackID,
                      self.lyricsGeneration == expectedGen else {
                    return
                }
                self.isLoadingLyrics = false
                if let doc {
                    self.selectedCandidateIndex = index
                    self.lyricDocument = doc
                    self.activeErrorBanner = nil
                    if self.candidates.indices.contains(index) {
                        let old = self.candidates[index]
                        self.candidates[index] = LyricCandidate(
                            id: old.id,
                            source: old.source,
                            title: old.title,
                            artist: old.artist,
                            album: old.album,
                            duration: old.duration,
                            hasWordTiming: doc.hasWordTiming,
                            hasTranslation: doc.hasTranslation,
                            neteaseSongID: old.neteaseSongID,
                            document: doc
                        )
                    }
                    self.showTransientStatus("已切换：\(doc.sourceLabel)")
                } else {
                    self.showTransientStatus("这个版本没有可用歌词")
                }
            }
        }
    }

    public func importLocalLRC() {
        guard let track = currentTrack else {
            showTransientStatus("请先播放一首歌曲或开启全局演示模式")
            return
        }

        let panel = NSOpenPanel()
        panel.title = "选择本地 LRC 歌词文件"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]

        if panel.runModal() == .OK, let url = panel.url {
            importLocalLRC(from: url, for: track)
        }
    }

    public func importLocalLRC(from url: URL, for track: TrackInfo) {
        guard currentTrack?.id == track.id else { return }
        clearLoop(silently: true)
        lyricsTask?.cancel()
        lyricsGeneration &+= 1
        let expectedGen = lyricsGeneration
        let targetTrackID = track.id

        lyricsTask = Task { [weak self] in
            guard let self else { return }
            do {
                let doc = try await self.lyricsService.importLocalLRC(from: url, for: track)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.currentTrack?.id == targetTrackID,
                          self.lyricsGeneration == expectedGen else {
                        return
                    }
                    self.isLoadingLyrics = false
                    self.lyricDocument = doc
                    self.activeErrorBanner = nil

                    let localID = "local_\(url.path)"
                    let localCandidate = LyricCandidate(
                        id: localID,
                        source: .local,
                        title: track.title,
                        artist: track.artist,
                        album: track.album,
                        duration: track.duration,
                        hasWordTiming: doc.hasWordTiming,
                        hasTranslation: doc.hasTranslation,
                        document: doc
                    )
                    // Deduplicate repeated imports of the same file
                    self.candidates.removeAll { $0.id == localID }
                    self.candidates.insert(localCandidate, at: 0)
                    self.selectedCandidateIndex = 0
                    self.showTransientStatus("已导入本地歌词：\(url.lastPathComponent)")
                }
            } catch {
                await MainActor.run {
                    guard self.currentTrack?.id == targetTrackID,
                          self.lyricsGeneration == expectedGen else {
                        return
                    }
                    self.activeErrorBanner = error.localizedDescription
                    self.showTransientStatus("未能读取文件，请确认为 UTF-8、UTF-16 或 GB18030 编码的 LRC 文件。")
                }
            }
        }
    }

    public func clearLyricsCache() {
        Task {
            await lyricsService.clearCache()
            await MainActor.run {
                self.showTransientStatus("已清空本地歌词缓存")
            }
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            themeStore.config.launchAtLogin = enabled
        } catch {
            themeStore.config.launchAtLogin = (SMAppService.mainApp.status == .enabled)
            activeErrorBanner = "登录时打开设置未能生效（仅对 /Applications 中已签名的应用可用）。"
        }
    }

    /// Exposed for deterministic unit testing of track-change clearing & race guards.
    /// `now` is injectable so listening-stats integration tests never depend on wall-clock time.
    public func applySpotifySnapshot(_ snapshot: SpotifySnapshot, forceSnap: Bool = true, now: Date = Date()) {
        handleSpotifySnapshot(snapshot, forceSnap: forceSnap, statsNow: now)
    }

    // MARK: - Internal State Transitions

    private func handleModeSwitch() {
        sleepTimer.cancel()
        demoEndTask?.cancel()
        demoEndTask = nil
        clearLoop(silently: true)
        if isDemoMode {
            // Close and persist any real listening session; demo playback is never counted.
            listeningTracker.ingest(
                status: playbackStatus,
                track: currentTrack,
                source: currentTrack?.source ?? activePlayerSource,
                isDemoMode: true
            )
            activeErrorBanner = nil
            let demoTrack = DemoTrackProvider.track
            currentTrack = demoTrack
            lastLoadedTrackID = demoTrack.id
            playbackStatus = .playing
            let now = CACurrentMediaTime()
            timeline = PlaybackTimeline(
                anchorPosition: 12.2,
                anchorMediaTime: now,
                duration: demoTrack.duration,
                isPlaying: true,
                userOffset: themeStore.offset(for: demoTrack.id)
            )
            artworkManager.loadArtwork(for: demoTrack)
            loadLyrics(for: demoTrack, bypassCache: false)
            playlistState = DemoTrackProvider.demoPlaylistState
            updateMenuBarTickerState()
        } else {
            lastLoadedTrackID = nil
            lyricDocument = nil
            candidates = []
            selectedCandidateIndex = 0
            isLoadingLyrics = false
            handleSpotifySnapshot(players.snapshot, forceSnap: true)
            players.refresh()
            updateMenuBarTickerState()
        }
    }

    private func handleSpotifySnapshot(_ snapshot: SpotifySnapshot, forceSnap: Bool, statsNow: Date = Date()) {
        listeningTracker.ingest(
            status: snapshot.status,
            track: snapshot.track,
            source: snapshot.track?.source ?? players.activeSource,
            isDemoMode: isDemoMode,
            now: statsNow
        )
        guard !isDemoMode else { return }

        if snapshot.status != .notRunning {
            activeErrorBanner = nil
        }

        let beganPlaying = snapshot.status == .playing && playbackStatus != .playing
        playbackStatus = snapshot.status
        if let shuffling = snapshot.isShuffling {
            isShuffling = shuffling
        }
        if let repeatVal = snapshot.repeatMode {
            repeatMode = repeatVal
        }
        let newTrack = snapshot.track
        let trackChanged = newTrack?.id != currentTrack?.id || newTrack?.source != currentTrack?.source
            || (newTrack?.source == .appleMusic && newTrack?.title != currentTrack?.title)

        if trackChanged {
            clearLoop(silently: true)
            // Immediately clear previous track's lyrics & candidates so stale lyrics never pair with new track
            lyricsTask?.cancel()
            lyricsGeneration &+= 1
            lyricDocument = nil
            candidates = []
            selectedCandidateIndex = 0
            isLoadingLyrics = (newTrack != nil)
        }
        if currentTrack != newTrack {
            currentTrack = newTrack
            if let newTrack { artworkManager.loadArtwork(for: newTrack) }
        }

        if playlistVisible && trackChanged { refreshPlaylist() }

        if trackChanged || beganPlaying {
            // A player's next-track metadata can arrive one sample before playback starts.
            let playingID = snapshot.status == .playing ? newTrack?.id : nil
            sleepTimer.handleTrackChanged(newTrackID: playingID)
        }
        let offset = themeStore.restoreOffset(for: newTrack)
        timeline.userOffset = offset

        if let newTrack {
            recordRecentTrack(newTrack)
            timeline.sync(
                position: snapshot.position,
                isPlaying: snapshot.status == .playing,
                duration: newTrack.duration,
                at: snapshot.sampledAt,
                forceSnap: forceSnap || trackChanged
            )
            if trackChanged || lastLoadedTrackID != newTrack.id {
                lastLoadedTrackID = newTrack.id
                loadLyrics(for: newTrack, bypassCache: false)
            }
        } else {
            artworkManager.loadArtwork(for: nil)
            lyricsTask?.cancel()
            lyricsGeneration &+= 1
            timeline.sync(position: 0, isPlaying: false, duration: 0, at: snapshot.sampledAt, forceSnap: true)
            lyricDocument = nil
            candidates = []
            selectedCandidateIndex = 0
            isLoadingLyrics = false
            lastLoadedTrackID = nil
        }

        updateMenuBarTickerState()
    }

    private func loadLyrics(for track: TrackInfo, bypassCache: Bool) {
        clearLoop(silently: true)
        lyricsTask?.cancel()
        lyricsGeneration &+= 1
        let expectedGen = lyricsGeneration
        let targetID = track.id
        isLoadingLyrics = true

        lyricsTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let outcome = await self.lyricsService.fetchLyrics(for: track, bypassCache: bypassCache)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard self.currentTrack?.id == targetID,
                      self.lyricsGeneration == expectedGen else {
                    return
                }
                self.isLoadingLyrics = false
                self.lyricDocument = outcome.document
                self.candidates = outcome.candidates
                self.selectedCandidateIndex = outcome.selectedIndex
                if let err = outcome.errorDescription {
                    self.activeErrorBanner = err
                } else {
                    self.activeErrorBanner = nil
                }
                self.updateMenuBarText(at: CACurrentMediaTime())
            }
        }
    }

    // Demo wrap-around is a single deadline, independent of menu bar rendering.
    private func scheduleDemoEnd() {
        demoEndTask?.cancel()
        guard timeline.isPlaying, timeline.duration > 0 else { return }
        let delay = max(0, timeline.duration - rawPosition())
        demoEndTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.isDemoMode, self.timeline.isPlaying else { return }
            if case .afterCurrentTrack = self.sleepTimer.mode {
                self.sleepTimer.finishCurrentTrack()
            } else {
                self.seek(to: 2)
            }
        }
    }

    private func updateMenuBarTickerState() {
        let needsTicker = playbackStatus == .playing && (menuBarLyricsEnabled || loopingLine != nil)
        if needsTicker {
            if menuBarTickTimer == nil { startMenuBarTicker() }
        } else {
            stopMenuBarTicker()
        }
        updateMenuBarText(at: CACurrentMediaTime())
    }

    private func startMenuBarTicker() {
        stopMenuBarTicker()
        let timer = Timer(timeInterval: 0.16, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.playbackStatus == .playing else {
                    self.stopMenuBarTicker()
                    return
                }
                let now = CACurrentMediaTime()
                self.checkSingleLineLoop(at: now)
                self.updateMenuBarText(at: now)
            }
        }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        menuBarTickTimer = timer
    }

    private func stopMenuBarTicker() {
        menuBarTickTimer?.invalidate()
        menuBarTickTimer = nil
    }

    private func updateMenuBarText(at now: Double) {
        guard menuBarLyricsEnabled, playbackStatus == .playing, currentTrack != nil else {
            if !menuBarDisplayText.isEmpty {
                menuBarDisplayText = ""
            }
            return
        }

        let candidateText: String
        if let doc = displayLyrics, doc.isSynced, !doc.lines.isEmpty {
            if let idx = timeline.displayLineIndex(in: doc.lines, at: now) {
                candidateText = doc.lines[idx].text
            } else {
                candidateText = "♪ \(displayTitle)"
            }
        } else {
            candidateText = "♪ \(displayTitle) - \(displayArtist)"
        }

        if candidateText != menuBarDisplayText {
            menuBarDisplayText = candidateText
        }
    }

    private func showTransientStatus(_ message: String) {
        statusMessage = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            await MainActor.run {
                if self?.statusMessage == message {
                    self?.statusMessage = nil
                }
            }
        }
    }

    private func syncLaunchAtLoginState() {
        let isEnabled = (SMAppService.mainApp.status == .enabled)
        if themeStore.config.launchAtLogin != isEnabled {
            themeStore.config.launchAtLogin = isEnabled
        }
    }
}
