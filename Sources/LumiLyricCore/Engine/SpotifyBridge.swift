import AppKit
import Combine
import Darwin
import Foundation
import QuartzCore

public enum SpotifyBridgeError: Error, LocalizedError, Sendable, Equatable {
    case automationDenied
    case timeout
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .automationDenied:
            return "未授予控制 Spotify 的自动化权限，请在「系统设置 → 隐私与安全性 → 自动化」中允许 Melo 控制 Spotify。"
        case .timeout:
            return "连接 Spotify 超时，请稍后在设置中点按「重新检测」。"
        case .executionFailed(let message):
            return message.isEmpty ? "与 Spotify 通信失败，请稍后重试。" : "Spotify 通信异常：\(message)"
        }
    }
}

private enum SpotifyCommand: Sendable {
    case playPause
    case pause
    case nextTrack
    case previousTrack
    case seek(Double)
    case playTrack(PlaylistEntry)
    case setShuffle(Bool)
    case setRepeat(RepeatMode)

    func appleScriptBody(for source: MusicPlayerSource) -> String {
        switch self {
        case .playPause:
            return "playpause"
        case .pause:
            return "pause"
        case .nextTrack:
            return "next track"
        case .previousTrack:
            return "previous track"
        case .seek(let seconds):
            return String(format: "set player position to %.2f", max(0, seconds))
        case .setShuffle(let enabled):
            let flag = enabled ? "true" : "false"
            return source == .spotify ? "set shuffling to \(flag)" : "set shuffle enabled to \(flag)"
        case .setRepeat(let mode):
            if source == .spotify {
                return "set repeating to \(mode == .off ? "false" : "true")"
            } else {
                switch mode {
                case .off: return "set song repeat to off"
                case .all: return "set song repeat to all"
                case .one: return "set song repeat to one"
                }
            }
        case .playTrack(let entry):
            switch source {
            case .spotify:
                let escaped = Self.escapeAppleScriptString(entry.id)
                return "play track \"\(escaped)\""
            case .appleMusic:
                return AppleMusicScript.play(entry)
            case .neteaseMusic:
                return "play"
            }
        }
    }

    private static func escapeAppleScriptString(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

@MainActor
public final class SpotifyBridge: ObservableObject {
    public nonisolated static let spotifyBundleID = "com.spotify.client"

    @Published public private(set) var snapshot: SpotifySnapshot = SpotifySnapshot(
        status: .notRunning,
        track: nil,
        position: 0,
        sampledAt: CACurrentMediaTime()
    )
    @Published public private(set) var lastError: String?

    public var onSnapshotUpdate: ((SpotifySnapshot, Bool) -> Void)?
    public var onError: ((String) -> Void)?

    private var distributedObserver: NSObjectProtocol?
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var calibrationTimer: Timer?
    private var refreshRetry: Task<Void, Never>?
    private static let retryDelays: [Duration] = [.milliseconds(800), .milliseconds(1800)]
    private(set) var consecutiveRefreshFailures = 0
    var isCalibrating: Bool { calibrationTimer?.isValid == true }

    private var refreshTask: Task<Void, Never>?
    private var pendingForceSnap = false
    private var fetchGeneration: UInt64 = 0
    private var isStarted = false

    // Serialized command queue to prevent out-of-order osascript races
    private var pendingCommands: [SpotifyCommand] = []
    private var commandTask: Task<Void, Never>?

    public let source: MusicPlayerSource
    private let runner: PlayerScriptRunner
    private let runningCheck: (() -> Bool)?
    private let sleep: @Sendable (Duration) async throws -> Void

    public convenience init(source: MusicPlayerSource = .spotify) {
        self.init(source: source, runner: .shared)
    }

    init(source: MusicPlayerSource, runner: PlayerScriptRunner, runningCheck: (() -> Bool)? = nil,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.source = source
        self.runner = runner
        self.runningCheck = runningCheck
        self.sleep = sleep
    }

    public func start() {
        stop()
        isStarted = true
        if runningCheck == nil { observePlayer() }
        refresh(forceSnap: true)
    }

    private func observePlayer() {
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(source == .spotify ? "com.spotify.client.PlaybackStateChanged" : "com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh(forceSnap: true)
            }
        }

        let bundleID = source.bundleIdentifier
        let wsCenter = NSWorkspace.shared.notificationCenter
        launchObserver = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == bundleID else {
                return
            }
            Task { @MainActor [weak self] in
                self?.refresh(forceSnap: true)
            }
        }

        terminateObserver = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == bundleID else {
                return
            }
            let terminatingPID = app.processIdentifier
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.markPlayerNotRunning()
                let replacementRunning = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .contains { !$0.isTerminated && $0.processIdentifier != terminatingPID }
                if replacementRunning { self.refresh(forceSnap: true) }
            }
        }
    }

    public func stop() {
        isStarted = false

        if let observer = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            distributedObserver = nil
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let observer = launchObserver {
            wsCenter.removeObserver(observer)
            launchObserver = nil
        }
        if let observer = terminateObserver {
            wsCenter.removeObserver(observer)
            terminateObserver = nil
        }
        markPlayerNotRunning()
    }

    public func clearError() {
        lastError = nil
    }

    public func refresh(forceSnap: Bool = false) {
        guard isStarted else { return }

        guard isPlayerRunning() else {
            markPlayerNotRunning()
            return
        }

        if refreshTask != nil {
            pendingForceSnap = pendingForceSnap || forceSnap
            return
        }

        refreshRetry?.cancel()
        refreshRetry = nil
        let generation = fetchGeneration

        refreshTask = Task { [weak self, source, runner] in
            let result = await Self.fetchPlayerState(source: source, runner: runner)
            guard let self, self.isStarted, self.fetchGeneration == generation else { return }
            guard self.isPlayerRunning() else {
                self.markPlayerNotRunning()
                return
            }
            switch result {
            case .success(let newSnapshot):
                self.lastError = nil
                let recovered = self.consecutiveRefreshFailures > 0
                self.consecutiveRefreshFailures = 0
                if newSnapshot.status == .notRunning {
                    self.markPlayerNotRunning()
                    return
                }
                let trackChanged = self.snapshot.track?.id != newSnapshot.track?.id
                self.snapshot = newSnapshot
                self.reconfigureCalibrationTimer(for: newSnapshot.status)
                self.onSnapshotUpdate?(newSnapshot, forceSnap || trackChanged || recovered)
            case .failure(let error):
                self.handleRefreshFailure(error)
            }
            guard self.fetchGeneration == generation else { return }
            self.refreshTask = nil
            if self.pendingForceSnap {
                self.pendingForceSnap = false
                self.refresh(forceSnap: true)
            }
        }
    }

    private func handleRefreshFailure(_ error: SpotifyBridgeError) {
        let previous = snapshot
        if previous.status == .playing {
            consecutiveRefreshFailures += 1
            if consecutiveRefreshFailures <= Self.retryDelays.count {
                // Keep the last authoritative anchor. PlaybackTimeline advances it
                // until we get a fresh sample or exhaust the retry budget.
                let delay = Self.retryDelays[consecutiveRefreshFailures - 1]
                refreshRetry = Task { [weak self, sleep] in
                    do { try await sleep(delay) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    self.refreshRetry = nil
                    self.refresh()
                }
                return
            }
        }

        stopCalibrationTimer()
        let message = message(for: error)
        lastError = message
        if previous.status == .notRunning || previous.status == .playing {
            let now = CACurrentMediaTime()
            let timeline = PlaybackTimeline(anchorPosition: previous.position, anchorMediaTime: previous.sampledAt,
                                            duration: previous.track?.duration ?? 0, isPlaying: previous.status == .playing)
            snapshot = SpotifySnapshot(status: previous.track == nil ? .stopped : .paused,
                                       track: previous.track, position: timeline.rawPosition(at: now), sampledAt: now,
                                       isShuffling: previous.isShuffling, repeatMode: previous.repeatMode)
            onSnapshotUpdate?(snapshot, true)
        }
        onError?(message)
    }

    public func playPause() {
        enqueueCommand(.playPause)
    }

    func pause() { enqueueCommand(.pause) }

    public func nextTrack() {
        enqueueCommand(.nextTrack)
    }

    public func previousTrack() {
        enqueueCommand(.previousTrack)
    }

    public func seek(to seconds: Double) {
        enqueueCommand(.seek(seconds))
    }

    public func playTrack(_ entry: PlaylistEntry) {
        enqueueCommand(.playTrack(entry))
    }

    public func setShuffle(_ enabled: Bool) {
        enqueueCommand(.setShuffle(enabled))
    }

    public func setRepeat(_ mode: RepeatMode) {
        enqueueCommand(.setRepeat(mode))
    }

    public func fetchCurrentPlaylist() async -> PlaylistState? {
        guard source == .appleMusic, isPlayerRunning() else { return nil }
        let reply = await runner.run(.playlist, script: AppleMusicScript.playlist)
        guard case .success(let output) = reply.result else { return nil }
        return Self.parseAppleMusicPlaylist(output)
    }

    private func enqueueCommand(_ command: SpotifyCommand) {
        guard isPlayerRunning() else {
            let msg = "\(source.displayName) 未运行，请先打开播放器。"
            lastError = msg
            onError?(msg)
            return
        }

        // Coalesce consecutive seek commands so dragging a slider only runs the latest target
        if case .seek = command, let last = pendingCommands.last, case .seek = last {
            pendingCommands[pendingCommands.count - 1] = command
        } else {
            pendingCommands.append(command)
        }

        drainCommandQueue()
    }

    private func drainCommandQueue() {
        guard commandTask == nil, !pendingCommands.isEmpty else { return }
        let next = pendingCommands.removeFirst()
        let generation = fetchGeneration

        commandTask = Task { [weak self, runner, source] in
            let body = next.appleScriptBody(for: source)
            let script = """
            if application id "\(source.bundleIdentifier)" is running then
                tell application id "\(source.bundleIdentifier)"
                    \(body)
                end tell
            end if
            """
            let result = await runner.run(.command, script: script, source: source).result
            try? await Task.sleep(nanoseconds: 120_000_000)

            guard let self, self.isStarted, self.fetchGeneration == generation else { return }
            self.commandTask = nil
            if case .failure(let error) = result {
                let msg = self.message(for: error)
                self.lastError = msg
                self.onError?(msg)
            }
            if !self.pendingCommands.isEmpty {
                self.drainCommandQueue()
            } else {
                self.refresh(forceSnap: true)
            }
        }
    }

    private func markPlayerNotRunning() {
        fetchGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        pendingForceSnap = false
        pendingCommands.removeAll()
        commandTask?.cancel()
        commandTask = nil
        refreshRetry?.cancel()
        refreshRetry = nil
        consecutiveRefreshFailures = 0
        stopCalibrationTimer()
        let empty = SpotifySnapshot(
            status: .notRunning,
            track: nil,
            position: 0,
            sampledAt: CACurrentMediaTime()
        )
        let changed = snapshot.status != .notRunning || snapshot.track != nil
        snapshot = empty
        if changed {
            onSnapshotUpdate?(empty, true)
        }
    }

    nonisolated static func calibrationInterval(for status: PlaybackStatus) -> TimeInterval? {
        status == .playing ? 2 : nil
    }

    private func reconfigureCalibrationTimer(for status: PlaybackStatus) {
        guard let interval = Self.calibrationInterval(for: status) else {
            stopCalibrationTimer()
            return
        }
        guard calibrationTimer == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.calibrationTimer != nil, self.refreshRetry == nil else { return }
                self.refresh(forceSnap: false)
            }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        calibrationTimer = timer
    }

    private func stopCalibrationTimer() {
        calibrationTimer?.invalidate()
        calibrationTimer = nil
    }

    private func isPlayerRunning() -> Bool {
        if let runningCheck { return runningCheck() }
        return NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier)
            .contains { !$0.isTerminated }
    }

    private func message(for error: SpotifyBridgeError) -> String {
        error.localizedDescription.replacingOccurrences(of: "Spotify", with: source.displayName)
    }

    nonisolated static func isArtworkTrackID(_ id: String) -> Bool {
        let digits = id.first == "+" || id.first == "-" ? id.dropFirst() : id[...]
        return !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
            && (Int64(id) != nil || UInt64(id) != nil)
    }

    nonisolated static func fetchAppleMusicArtwork(for track: TrackInfo, runner: PlayerScriptRunner = .shared) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("artwork")
        let script = AppleMusicScript.artwork(track, file: file)
        guard case .success(let result) = await runner.run(.artwork, script: script).result,
              result.trimmingCharacters(in: .whitespacesAndNewlines) == "ok" else { return nil }
        return try? Data(contentsOf: file)
    }

    private nonisolated static func fetchPlayerState(source: MusicPlayerSource, runner: PlayerScriptRunner) async
        -> Result<SpotifySnapshot, SpotifyBridgeError> {
        let metadata = source == .spotify
            ? """
            set tId to id of current track as string
            set tName to name of current track as string
            set tArtist to artist of current track as string
            set tAlbum to album of current track as string
            set tDur to duration of current track
            set tArt to artwork url of current track as string
            """
            : """
            set tr to current track
            \(AppleMusicScript.snapshotFields)
            """
        let modeScript = source == .spotify
            ? """
            set tShuf to shuffling as string
            set tRep to repeating as string
            """
            : """
            set tShuf to shuffle enabled as string
            set tRep to song repeat as string
            """
        let script = """
        if application id "\(source.bundleIdentifier)" is not running then
            return "NOT_RUNNING"
        end if
        tell application id "\(source.bundleIdentifier)"
            set pState to player state as string
            if pState is "stopped" then
                return "STOPPED"
            end if
            set tPos to player position
            set tId to ""
            set tName to ""
            set tArtist to ""
            set tAlbum to ""
            set tDur to 0
            set tArt to ""
            set tShuf to ""
            set tRep to ""
            set tPID to ""
            set tDB to ""
            try
                \(metadata)
            end try
            try
                \(modeScript)
            end try
            set sep to character id 31
            return pState & sep & tId & sep & tName & sep & tArtist & sep & tAlbum & sep & (tDur as string) & sep & (tPos as string) & sep & tArt & sep & tShuf & sep & tRep & sep & tPID & sep & tDB
        end tell
        """

        let reply = await runner.run(.state, script: script, source: source)
        switch reply.result {
        case .failure(let error):
            return .failure(error)
        case .success(let output):
            let sample = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if sample != "NOT_RUNNING", sample != "STOPPED" {
                // Truncated output or an unknown state is not an explicit pause.
                let fields = sample.split(separator: "\u{1f}", maxSplits: 7, omittingEmptySubsequences: false)
                let states = ["playing", "paused", "fast forwarding", "rewinding", "podcast", "advertisement"]
                guard fields.count == 8, states.contains(fields[0].lowercased()) else {
                    return .failure(.executionFailed(""))
                }
            }
            return .success(parsePlayerState(sample, source: source, sampleTime: reply.sampledAt))
        }
    }

    nonisolated static func parsePlayerState(_ output: String, source: MusicPlayerSource, sampleTime: Double) -> SpotifySnapshot {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "NOT_RUNNING" || trimmed.isEmpty {
            return SpotifySnapshot(status: .notRunning, track: nil, position: 0, sampledAt: sampleTime)
        }
        if trimmed == "STOPPED" {
            return SpotifySnapshot(status: .stopped, track: nil, position: 0, sampledAt: sampleTime)
        }

        let sep = Character(UnicodeScalar(31))
        let parts = trimmed.split(separator: sep, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 8 else {
            return SpotifySnapshot(status: .stopped, track: nil, position: 0, sampledAt: sampleTime)
        }

        let stateRaw = parts[0].lowercased()
        let trackID = source == .appleMusic ? (AppleMusicScript.identifier(parts[1]) ?? "") : parts[1]
        let pid = parts.count > 10 ? AppleMusicScript.identifier(parts[10]) : nil
        let databaseID = parts.count > 11 ? AppleMusicScript.number(parts[11]) : nil
        let title = parts[2]
        let artist = parts[3]
        let album = parts[4]
        let durationMs = Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0
        let positionSec = Double(parts[6].replacingOccurrences(of: ",", with: ".")) ?? 0
        let artURL = parts[7].isEmpty ? nil : parts[7]
        let parsedShuffle: Bool? = parts.count > 8 && !parts[8].isEmpty
            ? (parts[8].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true")
            : nil
        let parsedRepeat: RepeatMode? = {
            guard parts.count > 9 else { return nil }
            let raw = parts[9].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if raw.isEmpty { return nil }
            if raw == "true" || raw == "all" { return .all }
            if raw == "one" { return .one }
            if raw == "false" || raw == "off" { return .off }
            return nil
        }()

        let durationSec = source == .spotify ? (durationMs / 1000.0) : durationMs
        if stateRaw == "playing", trackID.isEmpty, title.isEmpty, artist.isEmpty {
            return SpotifySnapshot(status: .playing, track: nil, position: positionSec, sampledAt: sampleTime)
        }
        let isAdOrPodcast = stateRaw == "podcast" || stateRaw == "advertisement" || trackID.hasPrefix("spotify:ad:")
            || trackID.hasPrefix("spotify:episode:")
            || (title.isEmpty && artist.isEmpty)

        if isAdOrPodcast {
            let fallbackTrack = title.isEmpty ? nil : TrackInfo(
                id: trackID.isEmpty ? "\(source.rawValue):ad" : (source == .spotify ? trackID : "\(source.rawValue):\(trackID)"),
                title: title,
                artist: artist.isEmpty ? source.displayName : artist,
                album: album,
                duration: durationSec,
                artworkURL: artURL,
                source: source
            )
            return SpotifySnapshot(
                status: .adOrPodcast,
                track: fallbackTrack,
                position: positionSec,
                sampledAt: sampleTime
            )
        }

        let status: PlaybackStatus = stateRaw == "paused" ? .paused : .playing
        let fallback = pid.map { "pid:\($0)" } ?? databaseID.map { "db:\($0)" } ?? "\(artist)-\(title)-\(album)"
        var track = TrackInfo(
            id: source == .spotify
                ? (trackID.isEmpty ? "\(artist)-\(title)" : trackID)
                : "\(source.rawValue):\(trackID.isEmpty ? fallback : trackID)",
            title: title,
            artist: artist,
            album: album,
            duration: durationSec,
            artworkURL: artURL,
            source: source
        )
        if source == .appleMusic {
            track.appleMusicPersistentID = pid
            track.appleMusicDatabaseID = databaseID
        }
        return SpotifySnapshot(
            status: status,
            track: track,
            position: positionSec,
            sampledAt: sampleTime,
            isShuffling: parsedShuffle,
            repeatMode: parsedRepeat
        )
    }

    public nonisolated static func parseAppleMusicPlaylist(_ output: String) -> PlaylistState? {
        let rows = output.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1e}")
        func fields(_ row: String) -> [String] {
            row.components(separatedBy: "\u{1f}").map {
                let value = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return value == "missing value" ? "" : value
            }
        }
        guard let first = rows.first else { return nil }
        let header = fields(first)
        let total = header.count > 1 ? Int(header[1]) : nil
        let index = header.count > 2 ? Int(header[2]) : nil
        let playlistID = header.count > 3 ? AppleMusicScript.identifier(header[3]) : nil
        let currentPID = header.count > 4 ? AppleMusicScript.identifier(header[4]) : nil
        let currentDB = header.count > 5 ? AppleMusicScript.number(header[5]) : nil
        var entries = [PlaylistEntry]()
        var seen = Set<String>()
        for row in rows.dropFirst() {
            let cols = fields(row)
            guard cols.count >= 3, !cols[2].isEmpty else { continue }
            let pid = AppleMusicScript.identifier(cols[1])
            let position = cols.count > 6 ? Int(cols[6]) : nil
            let db = cols.count > 7 ? AppleMusicScript.number(cols[7]) : nil
            let objectID = AppleMusicScript.number(cols[0])
            let artist = cols.count > 3 ? cols[3] : ""
            let duration = cols.count > 5 ? Double(cols[5].replacingOccurrences(of: ",", with: ".")) ?? 0 : 0
            let identity = objectID ?? pid ?? db ?? "\(artist)-\(cols[2])"
            let entryID = "appleMusic:\(identity)" + (position.map { "#\($0)" } ?? "")
            guard seen.insert(entryID).inserted else { continue }
            entries.append(PlaylistEntry(
                id: entryID, title: cols[2], artist: artist, album: cols.count > 4 ? cols[4] : "",
                duration: duration.isFinite ? duration : 0, source: .appleMusic,
                appleMusicPersistentID: pid, appleMusicDatabaseID: db,
                appleMusicPlaylistIndex: position, appleMusicPlaylistID: playlistID
            ))
        }
        guard !entries.isEmpty else { return nil }
        // Prefer the exact occurrence, but never highlight an unrelated row
        // when Music reports a library index instead of the playlist index.
        func matches(_ entry: PlaylistEntry) -> Bool? {
            if let currentPID, let pid = entry.appleMusicPersistentID { return currentPID == pid }
            if let currentDB, let db = entry.appleMusicDatabaseID { return currentDB == db }
            return nil
        }
        let indexed = entries.first { index != nil && $0.appleMusicPlaylistIndex == index && matches($0) != false }
        let current = indexed ?? entries.first { matches($0) == true }
        return PlaylistState(
            title: header[0].isEmpty ? "当前队列" : header[0],
            entries: entries, isLiveQueue: true, totalCount: total, currentEntryID: current?.id
        )
    }

    public nonisolated static func executeOSAScript(
        _ source: String,
        timeout: TimeInterval = 2.0
    ) -> Result<String, SpotifyBridgeError> {
        executeOSA(arguments: ["-e", source], timeout: timeout)
    }

    nonisolated static func executeOSA(
        arguments: [String], timeout: TimeInterval, request: PlayerScriptRunner.Request? = nil
    ) -> Result<String, SpotifyBridgeError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = arguments

        // Regular files keep both streams writable without waiting for inherited pipe handles.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let stdout = folder.appendingPathComponent("stdout")
        let stderr = folder.appendingPathComponent("stderr")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            try Data().write(to: stdout)
            try Data().write(to: stderr)
            process.standardOutput = try FileHandle(forWritingTo: stdout)
            process.standardError = try FileHandle(forWritingTo: stderr)
        } catch {
            return .failure(.executionFailed(error.localizedDescription))
        }

        // Cancellation wakes the waiter, but only actual child termination can
        // release the next Music request. Keep those two signals distinct.
        let exited = DispatchSemaphore(value: 0)
        let wake = request?.wake ?? exited
        process.terminationHandler = { _ in
            exited.signal()
            request?.wake.signal()
        }

        guard request?.isCancelled != true else { return .failure(.timeout) }
        do {
            try process.run()
        } catch {
            return .failure(.executionFailed(error.localizedDescription))
        }

        let waitResult = wake.wait(timeout: .now() + timeout)
        if waitResult == .timedOut || request?.isCancelled == true {
            if process.isRunning { process.terminate() }
            if exited.wait(timeout: .now() + 0.3) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 0.3)
            }
            return .failure(.timeout)
        }

        let outData = (try? Data(contentsOf: stdout)) ?? Data()
        let errData = (try? Data(contentsOf: stderr)) ?? Data()

        if process.terminationStatus == 0 {
            let text = String(data: outData, encoding: .utf8) ?? ""
            return .success(text)
        } else {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if errText.contains("-1743")
                || errText.localizedCaseInsensitiveContains("Not authorized to send Apple events")
                || errText.contains("不允许发送 Apple 事件") {
                return .failure(.automationDenied)
            }
            return .failure(.executionFailed(errText))
        }
    }
}
