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
            return "未授予控制 Spotify 的自动化权限，请在「系统设置 → 隐私与安全性 → 自动化」中允许 LumiLyric 控制 Spotify。"
        case .timeout:
            return "连接 Spotify 超时，可能是 Spotify 暂时无响应，稍后会自动重试。"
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
                if let pid = entry.appleMusicPersistentID, !pid.isEmpty {
                    let escaped = Self.escapeAppleScriptString(pid)
                    return """
                    try
                        play (first track of current playlist whose persistent ID is "\(escaped)")
                    on error
                        play (first track of library playlist 1 whose persistent ID is "\(escaped)")
                    end try
                    """
                } else if let dbID = entry.appleMusicDatabaseID, SpotifyBridge.isArtworkTrackID(dbID) {
                    return """
                    try
                        play (first track of current playlist whose id is \(dbID))
                    on error
                        play (first track of library playlist 1 whose id is \(dbID))
                    end try
                    """
                } else {
                    return "play"
                }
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

    private var isFetching = false
    private var pendingForceSnap = false
    private var fetchGeneration: UInt64 = 0
    private var isStarted = false

    // Serialized command queue to prevent out-of-order osascript races
    private var pendingCommands: [SpotifyCommand] = []
    private var isExecutingCommands = false

    public let source: MusicPlayerSource

    public init(source: MusicPlayerSource = .spotify) {
        self.source = source
    }

    public func start() {
        stop()
        isStarted = true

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
                self.fetchGeneration &+= 1
                self.isFetching = false
                self.pendingForceSnap = false
                self.pendingCommands.removeAll()
                self.isExecutingCommands = false
                self.markSpotifyNotRunning()
                let replacementRunning = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .contains { !$0.isTerminated && $0.processIdentifier != terminatingPID }
                if replacementRunning { self.refresh(forceSnap: true) }
            }
        }

        refresh(forceSnap: true)
    }

    public func stop() {
        isStarted = false
        fetchGeneration &+= 1
        isFetching = false
        pendingForceSnap = false
        pendingCommands.removeAll()
        isExecutingCommands = false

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
        markSpotifyNotRunning()
    }

    public func clearError() {
        lastError = nil
    }

    public func refresh(forceSnap: Bool = false) {
        guard isStarted else { return }

        // Zero osascript spawning when Spotify is not running
        if !isPlayerRunning() {
            markSpotifyNotRunning()
            return
        }

        if isFetching {
            pendingForceSnap = pendingForceSnap || forceSnap
            return
        }

        isFetching = true
        let generation = fetchGeneration
        let source = source

        Task.detached(priority: .userInitiated) {
            let result = Self.fetchPlayerStateBlocking(source: source)
            await MainActor.run { [weak self] in
                guard let self, self.isStarted, self.fetchGeneration == generation else { return }
                defer {
                    self.isFetching = false
                    if self.isStarted && self.pendingForceSnap {
                        self.pendingForceSnap = false
                        self.refresh(forceSnap: true)
                    }
                }

                switch result {
                case .success(let newSnapshot):
                    self.lastError = nil
                    let trackChanged = self.snapshot.track?.id != newSnapshot.track?.id
                    self.snapshot = newSnapshot
                    self.reconfigureCalibrationTimer(for: newSnapshot.status)
                    self.onSnapshotUpdate?(newSnapshot, forceSnap || trackChanged)
                case .failure(let error):
                    let message = self.message(for: error)
                    self.lastError = message
                    if self.snapshot.status == .notRunning || self.snapshot.status == .playing {
                        let previous = self.snapshot
                        let unavailable = SpotifySnapshot(
                            status: previous.track == nil ? .stopped : .paused,
                            track: previous.track,
                            position: previous.position,
                            sampledAt: CACurrentMediaTime()
                        )
                        self.snapshot = unavailable
                        self.onSnapshotUpdate?(unavailable, true)
                    }
                    self.onError?(message)
                    self.stopCalibrationTimer()
                }
            }
        }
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
        return await Task.detached(priority: .userInitiated) {
            Self.fetchAppleMusicPlaylistBlocking()
        }.value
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
        guard !isExecutingCommands, !pendingCommands.isEmpty else { return }
        isExecutingCommands = true
        let next = pendingCommands.removeFirst()
        let source = source
        let generation = fetchGeneration

        Task.detached(priority: .userInitiated) {
            let body = next.appleScriptBody(for: source)
            let script = """
            if application id "\(source.bundleIdentifier)" is running then
                tell application id "\(source.bundleIdentifier)"
                    \(body)
                end tell
            end if
            """
            let result = Self.executeOSAScript(script, timeout: 2.0)
            try? await Task.sleep(nanoseconds: 120_000_000)

            await MainActor.run { [weak self] in
                guard let self, self.isStarted, self.fetchGeneration == generation else { return }
                self.isExecutingCommands = false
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
    }

    private func markSpotifyNotRunning() {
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
                guard let self, self.calibrationTimer != nil else { return }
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
        !NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier).isEmpty
    }

    private func message(for error: SpotifyBridgeError) -> String {
        error.localizedDescription.replacingOccurrences(of: "Spotify", with: source.displayName)
    }

    nonisolated static func isArtworkTrackID(_ id: String) -> Bool {
        let digits = id.first == "+" || id.first == "-" ? id.dropFirst() : id[...]
        return !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
            && (Int64(id) != nil || UInt64(id) != nil)
    }

    nonisolated static func fetchAppleMusicArtwork(trackID: String) -> Data? {
        // Apple Music's scripting ID is numeric. A fallback metadata ID has no scripting target.
        guard isArtworkTrackID(trackID) else { return nil }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("artwork")
        let path = file.path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        if application id "com.apple.Music" is not running then return ""
        tell application id "com.apple.Music"
            if (id of current track as string) is not "\(trackID)" then return ""
            set coverData to raw data of artwork 1 of current track
        end tell
        set outputFile to open for access POSIX file "\(path)" with write permission
        try
            write coverData to outputFile starting at 0
            close access outputFile
        on error
            close access outputFile
        end try
        """
        guard case .success = executeOSAScript(script, timeout: 2) else { return nil }
        return try? Data(contentsOf: file)
    }

    private nonisolated static func fetchPlayerStateBlocking(source: MusicPlayerSource) -> Result<SpotifySnapshot, SpotifyBridgeError> {
        let artwork = source == .spotify ? "set tArt to artwork url of current track as string" : ""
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
            try
                set tId to id of current track as string
                set tName to name of current track as string
                set tArtist to artist of current track as string
                set tAlbum to album of current track as string
                set tDur to duration of current track
                \(artwork)
            end try
            try
                \(modeScript)
            end try
            set sep to character id 31
            return pState & sep & tId & sep & tName & sep & tArtist & sep & tAlbum & sep & (tDur as string) & sep & (tPos as string) & sep & tArt & sep & tShuf & sep & tRep
        end tell
        """

        let sampleTime = CACurrentMediaTime()
        switch executeOSAScript(script, timeout: 2.0) {
        case .failure(let error):
            return .failure(error)
        case .success(let output):
            return .success(parsePlayerState(output, source: source, sampleTime: sampleTime))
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
        let trackID = parts[1]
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

        let status: PlaybackStatus = stateRaw.contains("playing") ? .playing : .paused
        let track = TrackInfo(
            id: source == .spotify
                ? (trackID.isEmpty ? "\(artist)-\(title)" : trackID)
                : "\(source.rawValue):\(trackID.isEmpty ? "\(artist)-\(title)" : trackID)",
            title: title,
            artist: artist,
            album: album,
            duration: durationSec,
            artworkURL: artURL,
            source: source
        )
        return SpotifySnapshot(
            status: status,
            track: track,
            position: positionSec,
            sampledAt: sampleTime,
            isShuffling: parsedShuffle,
            repeatMode: parsedRepeat
        )
    }

    private nonisolated static func fetchAppleMusicPlaylistBlocking() -> PlaylistState? {
        let script = """
        if application id "com.apple.Music" is not running then
            return ""
        end if
        tell application id "com.apple.Music"
            try
                set pl to current playlist
                set plName to name of pl as string
                set totalCount to count of tracks of pl
                if totalCount is 0 then return ""
                set curIdx to 1
                try
                    set curIdx to index of current track
                end try
                set startIdx to curIdx - 12
                if startIdx < 1 then set startIdx to 1
                set endIdx to startIdx + 39
                if endIdx > totalCount then set endIdx to totalCount
                set sep to character id 31
                set rowSep to character id 30
                set outLines to {plName}
                repeat with i from startIdx to endIdx
                    try
                        set tr to track i of pl
                        set tid to (id of tr) as string
                        set pid to (persistent ID of tr) as string
                        set tname to (name of tr) as string
                        set tart to (artist of tr) as string
                        set talb to (album of tr) as string
                        set tdur to (duration of tr) as string
                        set end of outLines to tid & sep & pid & sep & tname & sep & tart & sep & talb & sep & tdur
                    end try
                end repeat
                set AppleScript's text item delimiters to rowSep
                return outLines as string
            on error
                return ""
            end try
        end tell
        """
        guard case .success(let output) = executeOSAScript(script, timeout: 2.5) else { return nil }
        return parseAppleMusicPlaylist(output)
    }

    public nonisolated static func parseAppleMusicPlaylist(_ output: String) -> PlaylistState? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let rowSep = Character(UnicodeScalar(30))
        let colSep = Character(UnicodeScalar(31))
        let rows = trimmed.split(separator: rowSep, omittingEmptySubsequences: false).map(String.init)
        guard let titleRow = rows.first else { return nil }

        var entries: [PlaylistEntry] = []
        var seen = Set<String>()
        for row in rows.dropFirst() {
            let cols = row.split(separator: colSep, omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 6 else { continue }
            let dbID = cols[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let pid = cols[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let name = cols[2]
            let artist = cols[3]
            let album = cols[4]
            let dur = Double(cols[5].replacingOccurrences(of: ",", with: ".")) ?? 0
            guard !name.isEmpty else { continue }
            let entryID = "appleMusic:\(dbID.isEmpty ? "\(artist)-\(name)" : dbID)"
            guard seen.insert(entryID).inserted else { continue }
            entries.append(PlaylistEntry(
                id: entryID,
                title: name,
                artist: artist,
                album: album,
                duration: dur,
                artworkURL: nil,
                source: .appleMusic,
                isDemo: false,
                appleMusicPersistentID: pid.isEmpty ? nil : pid,
                appleMusicDatabaseID: dbID.isEmpty ? nil : dbID
            ))
        }
        guard !entries.isEmpty else { return nil }
        let title = titleRow.trimmingCharacters(in: .whitespacesAndNewlines)
        return PlaylistState(
            title: title.isEmpty ? "Apple Music 播放列表" : title,
            entries: entries,
            isLiveQueue: true,
            isLoading: false
        )
    }

    public nonisolated static func executeOSAScript(
        _ source: String,
        timeout: TimeInterval = 2.0
    ) -> Result<String, SpotifyBridgeError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]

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

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            semaphore.signal()
        }

        do {
            try process.run()
        } catch {
            return .failure(.executionFailed(error.localizedDescription))
        }

        let waitResult = semaphore.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            if process.isRunning { process.terminate() }
            if semaphore.wait(timeout: .now() + 0.3) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = semaphore.wait(timeout: .now() + 0.3)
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
