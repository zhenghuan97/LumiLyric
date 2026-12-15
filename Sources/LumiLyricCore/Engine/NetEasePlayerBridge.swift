import AppKit
import ApplicationServices
import QuartzCore

enum NetEaseSamplingPolicy {
    static func trackID(title: String, artist: String) -> String {
        func normalized(_ text: String) -> String {
            text.precomposedStringWithCanonicalMapping
                .split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        let artist = normalized(artist)
        let title = normalized(title)
        return "neteaseMusic:\(artist.utf8.count):\(artist)\(title)"
    }

    static func afterFailure(count: Int, previous: SpotifySnapshot?, foreground: Bool,
                             now: TimeInterval) -> SpotifySnapshot {
        guard count < 3, let previous, let track = previous.track else {
            return .init(status: .stopped, track: nil, position: 0, sampledAt: now)
        }
        if foreground || previous.status != .playing { return previous }
        return .init(status: .paused, track: track, position: previous.position + max(0, now - previous.sampledAt),
                     sampledAt: now)
    }
}

/// Reads NetEase Music through the system Now Playing service.
///
/// The service rejects reads from third-party processes on macOS 15.4+, so a
/// single Apple-signed `osascript` helper streams changes while NetEase Music
/// is running. Nothing runs while NetEase Music is closed. Accessibility is
/// only a fallback for reading and for controls.
@MainActor
final class NetEasePlayerBridge {
    private static let bundleID = MusicPlayerSource.neteaseMusic.bundleIdentifier

    var onSnapshot: ((SpotifySnapshot) -> Void)?
    var onConnectionChange: ((NetEaseConnectionState) -> Void)?
    private(set) var connection: NetEaseConnectionState = .disabled {
        didSet { if connection != oldValue { onConnectionChange?(connection) } }
    }

    private var distributedObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var timer: Timer?
    private final class AccessibilityContext {
        weak var owner: NetEasePlayerBridge?
        init(owner: NetEasePlayerBridge) { self.owner = owner }
    }

    private var accessibilityObserver: AXObserver?
    private var accessibilityContext: AccessibilityContext?
    private var pending: UUID?
    private var isPlaying = false
    private var previousSnapshot: SpotifySnapshot?
    private var accessibilityFailures = 0
    private var generation = UUID()
    private var isStarted = false

    private var stream: NowPlayingStreaming?
    /// Latest system Now Playing info while NetEase Music owns the session.
    private(set) var mediaInfo: NetEaseNowPlayingInfo?
    private var streamDeliveredData = false
    private var streamFailures = 0
    private var streamUnavailable = false
    private var restartTask: Task<Void, Never>?

    private let runningPID: @MainActor () -> pid_t?
    private let runAccessibilityCommand: @Sendable (NetEaseAccessibility.Command, pid_t) -> Void
    private let makeStream: @MainActor () -> NowPlayingStreaming
    private let sendMediaRemoteCommand: @Sendable (NetEaseMediaRemoteCommand) async -> NetEaseMediaRemoteCommandResult

    init(
        runningPID: @escaping @MainActor () -> pid_t? = {
            NSRunningApplication.runningApplications(withBundleIdentifier: MusicPlayerSource.neteaseMusic.bundleIdentifier)
                .first?.processIdentifier
        },
        runAccessibilityCommand: @escaping @Sendable (NetEaseAccessibility.Command, pid_t) -> Void = {
            NetEaseAccessibility.perform($0, pid: $1)
        },
        makeStream: @escaping @MainActor () -> NowPlayingStreaming = { NetEaseMediaRemote.makeDefaultStream() },
        sendMediaRemoteCommand: @escaping @Sendable (NetEaseMediaRemoteCommand) async -> NetEaseMediaRemoteCommandResult = {
            await NetEaseMediaRemote.send($0)
        }
    ) {
        self.runningPID = runningPID
        self.runAccessibilityCommand = runAccessibilityCommand
        self.makeStream = makeStream
        self.sendMediaRemoteCommand = sendMediaRemoteCommand
    }

    isolated deinit { stop() }

    var isStreaming: Bool { stream?.isRunning == true }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        connection = .notRunning
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: .init("com.netease.163music.PlaybackStateChanged"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            let observer = NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let bundle = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if bundle == Self.bundleID || (name == NSWorkspace.didActivateApplicationNotification && self.timer != nil) {
                        self.refresh()
                    }
                }
            }
            workspaceObservers.append(observer)
        }
        refresh()
    }

    func stop() {
        isStarted = false
        generation = UUID()
        pending = nil
        isPlaying = false
        previousSnapshot = nil
        accessibilityFailures = 0
        tuneTimer()
        if let distributedObserver { DistributedNotificationCenter.default().removeObserver(distributedObserver) }
        distributedObserver = nil
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        stopStream()
        streamFailures = 0
        streamUnavailable = false
        stopAccessibilityObserver()
        connection = .disabled
    }

    // MARK: - System Now Playing helper

    private func ensureStream() {
        guard stream == nil, restartTask == nil else { return }
        let stream = makeStream()
        stream.onEvent = { [weak self] event in self?.handle(event) }
        self.stream = stream
        streamDeliveredData = false
        if connection == .notRunning || connection == .disabled { connection = .connecting }
        stream.start()
    }

    private func stopStream() {
        restartTask?.cancel()
        restartTask = nil
        stream?.onEvent = nil
        stream?.stop()
        stream = nil
        mediaInfo = nil
    }

    private func handle(_ event: NowPlayingStreamEvent) {
        guard isStarted, stream != nil else { return }
        switch event {
        case .info(let info):
            markStreamHealthy()
            if info.belongsToNetEase {
                mediaInfo = info
                pending = nil
                stopAccessibilityObserver()
                connection = .mediaRemote
                publish(info.snapshot())
            } else {
                lostNowPlaying()
            }
        case .idle:
            markStreamHealthy()
            lostNowPlaying()
        case .heartbeat:
            markStreamHealthy()
            // Without system metadata, keep the Accessibility fallback fresh.
            if mediaInfo == nil, let pid = runningPID(), pending == nil { readAccessibility(pid: pid) }
        case .failure:
            streamUnavailable = true
            mediaInfo = nil
            connection = .unavailable
            stream?.onEvent = nil
            stream?.stop()
            stream = nil
            scheduleRestart(cleanRecycle: false)
            fallBackToAccessibility()
        case .exited(let status):
            let cleanRecycle = status == 0 && streamDeliveredData
            stream = nil
            if !cleanRecycle {
                mediaInfo = nil
                streamUnavailable = true
                connection = .unavailable
                fallBackToAccessibility()
            }
            scheduleRestart(cleanRecycle: cleanRecycle)
        }
    }

    private func markStreamHealthy() {
        streamDeliveredData = true
        streamFailures = 0
        streamUnavailable = false
    }

    private func lostNowPlaying() {
        mediaInfo = nil
        if connection != .accessibility { connection = .waitingForPlayback }
        fallBackToAccessibility()
    }

    private func fallBackToAccessibility() {
        guard let pid = runningPID() else { return }
        pending = nil
        readAccessibility(pid: pid)
    }

    private func scheduleRestart(cleanRecycle: Bool) {
        guard isStarted, runningPID() != nil else { return }
        if !cleanRecycle { streamFailures += 1 }
        let delay = NetEaseStreamRestartPolicy.delay(consecutiveFailures: streamFailures, cleanRecycle: cleanRecycle)
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            self.restartTask = nil
            guard self.isStarted, self.runningPID() != nil else { return }
            self.ensureStream()
        }
    }

    // MARK: - Refresh

    private func tuneTimer() {
        // Polling is only needed for the Accessibility fallback.
        let shouldPoll = isStarted && isPlaying && mediaInfo == nil
            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID
        if !shouldPoll {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            timer.tolerance = 0.6
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    func refresh() {
        guard isStarted else { return }
        tuneTimer()
        guard let pid = runningPID() else {
            pending = nil
            stopStream()
            streamFailures = 0
            streamUnavailable = false
            stopAccessibilityObserver()
            connection = .notRunning
            publish(status: .notRunning)
            return
        }
        ensureStream()
        if let mediaInfo {
            // The helper reports changes itself; republish the extrapolated position.
            publish(mediaInfo.snapshot())
            return
        }
        guard pending == nil else { return }
        if streamUnavailable || (stream != nil && streamDeliveredData) {
            readAccessibility(pid: pid)
        }
    }

    // MARK: - Accessibility fallback

    private func startAccessibilityObserver(pid: pid_t) {
        guard accessibilityObserver == nil else { return }
        let context = AccessibilityContext(owner: self)
        let pointer = Unmanaged.passUnretained(context).toOpaque()
        guard let observer = NetEaseAccessibility.observe(pid: pid, context: pointer, callback: { _, _, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<AccessibilityContext>.fromOpaque(context).takeUnretainedValue().owner?.refresh()
            }
        }) else { return }
        accessibilityContext = context
        accessibilityObserver = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func stopAccessibilityObserver() {
        guard let accessibilityObserver else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(accessibilityObserver), .commonModes)
        self.accessibilityObserver = nil
        accessibilityContext = nil
    }

    private func readAccessibility(pid: pid_t) {
        guard isStarted, runningPID() == pid else {
            publish(status: .notRunning)
            return
        }
        guard AXIsProcessTrusted() else {
            accessibilityFailed(previous: previousSnapshot)
            return
        }
        let request = UUID()
        pending = request
        startAccessibilityObserver(pid: pid)
        let previous = previousSnapshot
        Task.detached(priority: .utility) { [weak self] in
            let snapshot = NetEaseAccessibility.sample(pid: pid, previous: previous)
            await MainActor.run { [weak self] in
                guard let self, self.pending == request else { return }
                self.pending = nil
                guard self.runningPID() == pid else {
                    self.publish(status: .notRunning)
                    return
                }
                // System metadata arrived meanwhile and takes precedence.
                guard self.mediaInfo == nil else { return }
                if let snapshot {
                    self.connection = .accessibility
                    self.publish(status: snapshot.status, track: snapshot.track, position: snapshot.position)
                } else {
                    self.accessibilityFailed(previous: previous)
                }
            }
        }
    }

    private func accessibilityFailed(previous: SpotifySnapshot?) {
        accessibilityFailures = min(3, accessibilityFailures + 1)
        if connection == .accessibility || connection == .connecting {
            connection = streamUnavailable ? .unavailable : .waitingForPlayback
        }
        let foreground = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID
        let fallback = NetEaseSamplingPolicy.afterFailure(count: accessibilityFailures,
            previous: previous, foreground: foreground, now: CACurrentMediaTime())
        publish(fallback)
    }

    private func publish(status: PlaybackStatus, track: TrackInfo? = nil, position: Double = 0) {
        accessibilityFailures = 0
        publish(.init(status: status, track: track, position: position, sampledAt: CACurrentMediaTime()))
    }

    private func publish(_ sample: SpotifySnapshot) {
        if mediaInfo != nil { accessibilityFailures = 0 }
        isPlaying = sample.status == .playing
        tuneTimer()
        previousSnapshot = sample
        onSnapshot?(sample)
    }

    // MARK: - Controls

    func playPause() { performTransport(.toggle) }
    func pause() { performTransport(.pause) }
    func nextTrack() { performTransport(.next) }
    @discardableResult
    func previousTrack() -> Task<Void, Never>? { performTransport(.previous) }

    func seek(_ position: Double) { performTransport(.seek(position)) }

    /// Sends a control through the system media command while NetEase owns Now
    /// Playing. The helper re-checks ownership, so other players are never
    /// affected. Otherwise, or if that fails, the PID-scoped menu action is used.
    @discardableResult
    private func performTransport(_ command: NetEaseAccessibility.Command) -> Task<Void, Never>? {
        guard isStarted, let pid = runningPID() else { return nil }
        guard mediaInfo != nil else { return performAccessibility(command, pid: pid) }
        let generation = generation
        let send = sendMediaRemoteCommand
        let run = runAccessibilityCommand
        return Task { [weak self] in
            let result = await send(NetEaseMediaRemoteCommand(command))
            guard let self, self.generation == generation, self.runningPID() == pid else { return }
            if result != .sent {
                await Task.detached(priority: .utility) { run(command, pid) }.value
                guard generation == self.generation else { return }
            }
            self.refresh()
        }
    }

    @discardableResult
    private func performAccessibility(_ command: NetEaseAccessibility.Command, pid: pid_t) -> Task<Void, Never> {
        let generation = generation
        let run = runAccessibilityCommand
        return Task { [weak self] in
            guard let self, self.generation == generation, self.runningPID() == pid else { return }
            await Task.detached(priority: .utility) { run(command, pid) }.value
            guard generation == self.generation else { return }
            self.refresh()
        }
    }
}
