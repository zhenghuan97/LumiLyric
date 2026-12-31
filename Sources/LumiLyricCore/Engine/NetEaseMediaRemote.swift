import AppKit
import QuartzCore

// macOS 15.4+ rejects MediaRemote Now Playing reads from apps that are not
// signed by Apple. Apple's own `osascript` is still allowed, so Melo runs
// one small, static JXA script in a child process while NetEase Music is
// running. The scripts below are constants: no external value is ever
// interpolated into them. Command values travel as separate argv entries.

/// Now Playing metadata reported by the system MediaRemote service.
struct NetEaseNowPlayingInfo: Equatable, Sendable {
    var bundleIdentifier: String
    var title: String
    var artist: String
    var album: String
    var contentIdentifier: String
    var duration: Double?
    var elapsedTime: Double?
    var playbackRate: Double?
    /// Wall-clock seconds since 1970 at which `elapsedTime` was sampled.
    var timestamp: Double?
    var isPlaying: Bool

    var belongsToNetEase: Bool {
        bundleIdentifier == MusicPlayerSource.neteaseMusic.bundleIdentifier && !title.isEmpty
    }

    var effectiveRate: Double {
        if let playbackRate, playbackRate.isFinite { return max(0, playbackRate) }
        return isPlaying ? 1 : 0
    }

    /// Extrapolates the playback position for `now` (seconds since 1970).
    func position(at now: Double) -> Double {
        var position = elapsedTime.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let rate = effectiveRate
        if rate > 0, let timestamp, timestamp.isFinite, now.isFinite {
            position += max(0, now - timestamp) * rate
        }
        if let duration, duration.isFinite, duration > 0 { position = min(position, duration) }
        return position.isFinite ? max(0, position) : 0
    }

    func snapshot(now: Double = Date().timeIntervalSince1970,
                  sampledAt: Double = CACurrentMediaTime()) -> SpotifySnapshot {
        let safeDuration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        var track = TrackInfo(id: NetEaseSamplingPolicy.trackID(title: title, artist: artist),
                              title: title, artist: artist, album: album,
                              duration: safeDuration, source: .neteaseMusic)
        track.legacyTrackIDs = [
            contentIdentifier.isEmpty ? nil : "neteaseMusic:\(contentIdentifier)",
            "neteaseMusic:\(artist):\(title)"
        ].compactMap { $0 }
        return SpotifySnapshot(status: effectiveRate > 0 ? .playing : .paused, track: track,
                               position: position(at: now), sampledAt: sampledAt)
    }
}

extension NetEaseNowPlayingInfo {
    /// Builds info from a MediaRemote Now Playing dictionary.
    init(dictionary info: NSDictionary, bundleIdentifier: String, isPlaying: Bool? = nil) {
        func text(_ key: String) -> String { info[key] as? String ?? "" }
        func number(_ key: String) -> Double? {
            guard let value = (info[key] as? NSNumber)?.doubleValue, value.isFinite else { return nil }
            return value
        }
        let rate = number("kMRMediaRemoteNowPlayingInfoPlaybackRate")
        self.init(bundleIdentifier: bundleIdentifier,
                  title: text("kMRMediaRemoteNowPlayingInfoTitle"),
                  artist: text("kMRMediaRemoteNowPlayingInfoArtist"),
                  album: text("kMRMediaRemoteNowPlayingInfoAlbum"),
                  contentIdentifier: text("kMRMediaRemoteNowPlayingInfoContentItemIdentifier"),
                  duration: number("kMRMediaRemoteNowPlayingInfoDuration"),
                  elapsedTime: number("kMRMediaRemoteNowPlayingInfoElapsedTime"),
                  playbackRate: rate,
                  timestamp: (info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date)?.timeIntervalSince1970,
                  isPlaying: isPlaying ?? ((rate ?? 0) > 0))
    }
}

enum NowPlayingStreamEvent: Equatable, Sendable {
    case info(NetEaseNowPlayingInfo)
    /// No app currently owns the system Now Playing session.
    case idle
    case heartbeat
    case failure(String)
    case exited(Int32)
}

enum NowPlayingStreamParser {
    private struct Payload: Decodable {
        let type: String
        let bundle, title, artist, album, id, reason: String?
        let duration, elapsed, rate, timestamp: Double?
        let playing: Bool?
    }

    static func parse(_ line: Data) -> NowPlayingStreamEvent? {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: line) else { return nil }
        switch payload.type {
        case "info":
            return .info(NetEaseNowPlayingInfo(
                bundleIdentifier: payload.bundle ?? "", title: payload.title ?? "",
                artist: payload.artist ?? "", album: payload.album ?? "",
                contentIdentifier: payload.id ?? "", duration: payload.duration,
                elapsedTime: payload.elapsed, playbackRate: payload.rate,
                timestamp: payload.timestamp, isPlaying: payload.playing ?? false))
        case "idle": return .idle
        case "heartbeat": return .heartbeat
        case "error": return .failure(payload.reason ?? "unknown")
        default: return nil
        }
    }
}

/// Splits a byte stream into newline-terminated records with a bounded buffer.
struct NowPlayingLineBuffer {
    static let maximumLineLength = 64 * 1024
    private var pending = Data()

    mutating func append(_ data: Data) -> [Data] {
        pending.append(data)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            if !line.isEmpty { lines.append(Data(line)) }
            pending = Data(pending[pending.index(after: newline)...])
        }
        if pending.count > Self.maximumLineLength { pending.removeAll() }
        return lines
    }
}

enum NetEaseStreamRestartPolicy {
    static let failureDelays: [Double] = [1, 3, 10, 30, 60]

    /// A clean exit after delivering data is the helper's periodic recycle.
    static func delay(consecutiveFailures: Int, cleanRecycle: Bool) -> Double {
        if cleanRecycle { return 0.2 }
        return failureDelays[min(max(0, consecutiveFailures - 1), failureDelays.count - 1)]
    }
}

/// Connection state of the NetEase source, surfaced in Settings.
public enum NetEaseConnectionState: Equatable, Sendable {
    case disabled
    case notRunning
    case connecting
    /// Reading through the system Now Playing service; no permission needed.
    case mediaRemote
    /// Reading through Accessibility (fallback).
    case accessibility
    /// NetEase is running but another app owns Now Playing, or it has not played yet.
    case waitingForPlayback
    /// The system Now Playing helper is unavailable on this Mac.
    case unavailable
}

extension NetEaseConnectionState {
    public enum SettingsTone: Sendable { case connected, waiting, problem, inactive }

    public var settingsLabel: String {
        switch self {
        case .disabled: "已关闭"
        case .notRunning: "网易云音乐未运行"
        case .connecting: "正在连接…"
        case .mediaRemote: "已连接（系统正在播放，无需辅助功能）"
        case .accessibility: "已连接（辅助功能）"
        case .waitingForPlayback: "已运行，等待网易云开始播放"
        case .unavailable: "无法读取系统正在播放信息，正在重试"
        }
    }

    public var settingsTone: SettingsTone {
        switch self {
        case .mediaRemote, .accessibility: .connected
        case .connecting, .waitingForPlayback: .waiting
        case .unavailable: .problem
        case .disabled, .notRunning: .inactive
        }
    }
}

enum NetEaseMediaRemoteCommand: Equatable, Sendable {
    case play, pause, toggle, next, previous, seek(Double)

    init(_ command: NetEaseAccessibility.Command) {
        switch command {
        case .toggle: self = .toggle
        case .pause: self = .pause
        case .next: self = .next
        case .previous: self = .previous
        case .seek(let position): self = .seek(position)
        }
    }

    /// argv for the command script. Values are never part of the script text.
    var arguments: [String] {
        switch self {
        case .play: ["command", "0"]
        case .pause: ["command", "1"]
        case .toggle: ["command", "2"]
        case .next: ["command", "4"]
        case .previous: ["command", "5"]
        case .seek(let position):
            ["seek", String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"),
                            position.isFinite ? max(0, position) : 0)]
        }
    }
}

enum NetEaseMediaRemoteCommandResult: Equatable, Sendable {
    case sent
    /// Another app owns Now Playing, so the command was not sent.
    case notNowPlaying
    case failed
}

enum NetEaseMediaRemote {
    static let executable = URL(fileURLWithPath: "/usr/bin/osascript")

    /// macOS 15.4+ needs the Apple-signed helper; earlier systems allow
    /// direct in-process reads.
    @MainActor
    static func makeDefaultStream() -> NowPlayingStreaming {
        if #available(macOS 15.4, *) { return HelperProcessStream() }
        return InProcessMediaRemoteStream()
    }

    static var streamArguments: [String] { ["-l", "JavaScript", "-e", streamScript] }

    static func commandArguments(_ command: NetEaseMediaRemoteCommand) -> [String] {
        ["-l", "JavaScript", "-e", commandScript] + command.arguments
    }

    static func parseCommandOutput(_ output: String) -> NetEaseMediaRemoteCommandResult {
        switch output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "ok": .sent
        case "mismatch": .notNowPlaying
        default: .failed
        }
    }

    /// Runs one command through the helper. It verifies inside the helper that
    /// NetEase owns Now Playing, so a command never reaches another player.
    static func send(_ command: NetEaseMediaRemoteCommand) async -> NetEaseMediaRemoteCommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = commandArguments(command)
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let box = ProcessBox(process)
        return await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                guard finished.terminationReason == .exit, finished.terminationStatus == 0 else {
                    continuation.resume(returning: .failed)
                    return
                }
                continuation.resume(returning: parseCommandOutput(String(decoding: data, as: UTF8.self)))
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: .failed)
                return
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                box.terminateIfRunning()
            }
        }
    }

    static let streamScript = #"""
    function run(argv) {
      ObjC.import('Foundation');
      ObjC.bindFunction('getppid', ['int', []]);
      var parent = $.getppid();
      var out = $.NSFileHandle.fileHandleWithStandardOutput;
      function emit(obj) {
        out.writeData($(JSON.stringify(obj) + '\n').dataUsingEncoding($.NSUTF8StringEncoding));
      }
      var framework = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/');
      if (framework.isNil() || !framework.load) { emit({type: 'error', reason: 'framework'}); return; }
      var R = $.NSClassFromString('MRNowPlayingRequest');
      if (R.isNil()) { emit({type: 'error', reason: 'unsupported'}); return; }
      function text(info, key) {
        var v = info.objectForKey(key);
        if (v.isNil() || !v.isKindOfClass($.NSString)) return '';
        return ObjC.unwrap(v);
      }
      function number(info, key) {
        var v = info.objectForKey(key);
        if (v.isNil() || !v.isKindOfClass($.NSNumber)) return null;
        var n = v.doubleValue;
        return isFinite(n) ? n : null;
      }
      function sample(withArtwork) {
        var path = R.localNowPlayingPlayerPath;
        var client = path.isNil() ? path : path.client;
        if (client.isNil()) return {type: 'idle'};
        var bundle = client.bundleIdentifier.isNil() ? '' : ObjC.unwrap(client.bundleIdentifier);
        // Reject another player before asking MediaRemote to materialize its item or artwork.
        if (withArtwork && (!argv[1] || bundle !== argv[1])) return {type: 'idle'};
        var item = R.localNowPlayingItem;
        if (item.isNil()) return {type: 'idle'};
        var info = item.nowPlayingInfo;
        if (info.isNil()) return {type: 'idle'};
        var stamp = info.objectForKey('kMRMediaRemoteNowPlayingInfoTimestamp');
        var metadata = {
          type: 'info',
          bundle: bundle,
          title: text(info, 'kMRMediaRemoteNowPlayingInfoTitle'),
          artist: text(info, 'kMRMediaRemoteNowPlayingInfoArtist'),
          album: text(info, 'kMRMediaRemoteNowPlayingInfoAlbum'),
          id: text(info, 'kMRMediaRemoteNowPlayingInfoContentItemIdentifier'),
          duration: number(info, 'kMRMediaRemoteNowPlayingInfoDuration'),
          elapsed: number(info, 'kMRMediaRemoteNowPlayingInfoElapsedTime'),
          rate: number(info, 'kMRMediaRemoteNowPlayingInfoPlaybackRate'),
          timestamp: (stamp.isNil() || !stamp.isKindOfClass($.NSDate)) ? null : stamp.timeIntervalSince1970,
          playing: R.localIsPlaying === true
        };
        // Use the same metadata snapshot for identity and bytes. Never send
        // artwork over the long-lived metadata stream.
        if (withArtwork) {
          var cover = info.objectForKey('kMRMediaRemoteNowPlayingInfoArtworkData');
          if (!cover.isNil() && cover.isKindOfClass($.NSData) && cover.length <= 8388608) {
            metadata.artwork = ObjC.unwrap(cover.base64EncodedStringWithOptions(0));
          }
        }
        return metadata;
      }
      if (argv && argv[0] === 'artwork') {
        var result = sample(true);
        if (result.artwork) emit(result);
        return;
      }
      var last = '';
      var lastWrite = 0;
      for (var i = 0; i < 3600; i++) {
        if ($.getppid() !== parent) return;
        var payload;
        try { payload = sample(); } catch (e) { payload = {type: 'error', reason: 'read'}; }
        var line = JSON.stringify(payload);
        var now = Date.now();
        if (line !== last) { emit(payload); last = line; lastWrite = now; }
        else if (now - lastWrite >= 5000) { emit({type: 'heartbeat'}); lastWrite = now; }
        $.NSThread.sleepForTimeInterval(payload.type === 'info' && payload.rate > 0 ? 1 : 2);
      }
    }
    """#

    static let commandScript = #"""
    function run(argv) {
      ObjC.import('Foundation');
      var framework = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/');
      if (framework.isNil() || !framework.load) return 'error';
      var R = $.NSClassFromString('MRNowPlayingRequest');
      if (R.isNil()) return 'error';
      var path = R.localNowPlayingPlayerPath;
      var client = path.isNil() ? path : path.client;
      if (client.isNil() || client.bundleIdentifier.isNil() ||
          ObjC.unwrap(client.bundleIdentifier) !== 'com.netease.163music') return 'mismatch';
      if (argv.length !== 2) return 'error';
      var value = Number(argv[1]);
      if (!isFinite(value) || value < 0) return 'error';
      if (argv[0] === 'command') {
        if ([0, 1, 2, 4, 5].indexOf(value) < 0) return 'error';
        ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']]);
        return $.MRMediaRemoteSendCommand(value, $()) ? 'ok' : 'error';
      }
      if (argv[0] === 'seek') {
        ObjC.bindFunction('MRMediaRemoteSetElapsedTime', ['void', ['double']]);
        $.MRMediaRemoteSetElapsedTime(value);
        return 'ok';
      }
      return 'error';
    }
    """#
}

/// Lets a delayed watchdog terminate a process without sharing mutable state.
private final class ProcessBox: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }

    func terminateIfRunning() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [self] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

@MainActor
protocol NowPlayingStreaming: AnyObject {
    var onEvent: ((NowPlayingStreamEvent) -> Void)? { get set }
    var isRunning: Bool { get }
    func start()
    func stop()
}

/// A long-lived helper process whose stdout carries one JSON event per line.
@MainActor
final class HelperProcessStream: NowPlayingStreaming {
    var onEvent: ((NowPlayingStreamEvent) -> Void)?
    private let executable: URL
    private let arguments: [String]
    private var process: Process?
    private var buffer = NowPlayingLineBuffer()
    private var generation = 0

    init(executable: URL = NetEaseMediaRemote.executable,
         arguments: [String] = NetEaseMediaRemote.streamArguments) {
        self.executable = executable
        self.arguments = arguments
    }

    isolated deinit { stop() }

    var isRunning: Bool { process != nil }
    var processIdentifier: pid_t? { process?.processIdentifier }

    func start() {
        guard process == nil else { return }
        generation &+= 1
        let generation = generation
        buffer = NowPlayingLineBuffer()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.ingest(data, generation: generation) }
            }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.finish(status: status, generation: generation) }
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.onEvent?(.exited(-1))
                }
            }
        }
    }

    func stop() {
        generation &+= 1
        guard let process else { return }
        self.process = nil
        (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        ProcessBox(process).terminateIfRunning()
    }

    private func ingest(_ data: Data, generation: Int) {
        guard generation == self.generation else { return }
        for line in buffer.append(data) {
            guard generation == self.generation else { return }
            if let event = NowPlayingStreamParser.parse(line) { onEvent?(event) }
        }
    }

    private func finish(status: Int32, generation: Int) {
        guard generation == self.generation else { return }
        process = nil
        (onEvent)?(.exited(status))
    }
}

/// In-process MediaRemote reader for macOS releases that still allow it.
@MainActor
final class InProcessMediaRemoteStream: NowPlayingStreaming {
    private typealias GetPID = @convention(c) (DispatchQueue, @escaping @convention(block) (Int32) -> Void) -> Void
    private typealias GetInfo = @convention(c) (DispatchQueue, @escaping @convention(block) (NSDictionary?) -> Void) -> Void
    private typealias Register = @convention(c) (DispatchQueue) -> Void

    private static let framework = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY | RTLD_LOCAL)

    private static func symbol<T>(_ name: String, as: T.Type) -> T? {
        guard let framework, let address = dlsym(framework, name) else { return nil }
        return unsafeBitCast(address, to: T.self)
    }

    var onEvent: ((NowPlayingStreamEvent) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var heartbeat: Timer?
    private var generation = 0
    private(set) var isRunning = false

    isolated deinit { stop() }

    func start() {
        guard !isRunning else { return }
        guard Self.symbol("MRMediaRemoteGetNowPlayingApplicationPID", as: GetPID.self) != nil,
              Self.symbol("MRMediaRemoteGetNowPlayingInfo", as: GetInfo.self) != nil else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onEvent?(.failure("framework")) }
            }
            return
        }
        isRunning = true
        generation &+= 1
        Self.symbol("MRMediaRemoteRegisterForNowPlayingNotifications", as: Register.self)?(.main)
        for name in ["kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                     "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                     "kMRMediaRemoteNowPlayingApplicationDidChangeNotification"] {
            observers.append(NotificationCenter.default.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.read() }
            })
        }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
        read()
    }

    func stop() {
        isRunning = false
        generation &+= 1
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        heartbeat?.invalidate()
        heartbeat = nil
    }

    private func read() {
        guard let getPID = Self.symbol("MRMediaRemoteGetNowPlayingApplicationPID", as: GetPID.self),
              let getInfo = Self.symbol("MRMediaRemoteGetNowPlayingInfo", as: GetInfo.self) else { return }
        let generation = generation
        getPID(.main) { [weak self] pid in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.generation == generation else { return }
                let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                getInfo(.main) { [weak self] info in
                    MainActor.assumeIsolated {
                        guard let self, self.isRunning, self.generation == generation else { return }
                        guard pid > 0, let info else { self.onEvent?(.idle); return }
                        self.onEvent?(.info(NetEaseNowPlayingInfo(dictionary: info, bundleIdentifier: bundle)))
                    }
                }
            }
        }
    }
}
