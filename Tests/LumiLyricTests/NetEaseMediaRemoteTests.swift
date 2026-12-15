import XCTest
import os
@testable import LumiLyricCore

@MainActor
private final class FakeStream: NowPlayingStreaming {
    var onEvent: ((NowPlayingStreamEvent) -> Void)?
    private(set) var isRunning = false
    private(set) var starts = 0
    private(set) var stops = 0

    func start() { isRunning = true; starts += 1 }
    func stop() { isRunning = false; stops += 1 }
    func emit(_ event: NowPlayingStreamEvent) { onEvent?(event) }
}

final class NetEaseMediaRemoteTests: XCTestCase {
    private func info(bundle: String = "com.netease.163music", title: String = "星海流光",
                      artist: String = "LumiLyric", rate: Double? = 1, elapsed: Double? = 10,
                      timestamp: Double? = 1_000, duration: Double? = 200) -> NetEaseNowPlayingInfo {
        NetEaseNowPlayingInfo(bundleIdentifier: bundle, title: title, artist: artist, album: "Demo",
                              contentIdentifier: "ABC", duration: duration, elapsedTime: elapsed,
                              playbackRate: rate, timestamp: timestamp, isPlaying: (rate ?? 0) > 0)
    }

    // MARK: Parser

    func testParsesHelperInfoLine() throws {
        let line = Data(#"{"type":"info","bundle":"com.netease.163music","title":"爱情","artist":"A","album":"B","id":"X","duration":233.4,"elapsed":0,"rate":1,"timestamp":1797341536.5,"playing":true}"#.utf8)
        guard case .info(let parsed) = try XCTUnwrap(NowPlayingStreamParser.parse(line)) else {
            return XCTFail("expected info")
        }
        XCTAssertTrue(parsed.belongsToNetEase)
        XCTAssertEqual(parsed.title, "爱情")
        XCTAssertEqual(parsed.duration, 233.4)
        XCTAssertEqual(parsed.timestamp, 1797341536.5)
        XCTAssertEqual(parsed.contentIdentifier, "X")
        XCTAssertTrue(parsed.isPlaying)
    }

    func testParsesControlLinesAndRejectsGarbage() {
        XCTAssertEqual(NowPlayingStreamParser.parse(Data(#"{"type":"idle"}"#.utf8)), .idle)
        XCTAssertEqual(NowPlayingStreamParser.parse(Data(#"{"type":"heartbeat"}"#.utf8)), .heartbeat)
        XCTAssertEqual(NowPlayingStreamParser.parse(Data(#"{"type":"error","reason":"unsupported"}"#.utf8)),
                       .failure("unsupported"))
        XCTAssertNil(NowPlayingStreamParser.parse(Data("not json".utf8)))
        XCTAssertNil(NowPlayingStreamParser.parse(Data(#"{"type":"other"}"#.utf8)))
        XCTAssertNil(NowPlayingStreamParser.parse(Data(#"{"title":"x"}"#.utf8)))
    }

    func testNullNumbersAndOtherPlayersAreHandled() throws {
        let line = Data(#"{"type":"info","bundle":"com.spotify.client","title":"Song","duration":null,"elapsed":null,"rate":null,"timestamp":null,"playing":false}"#.utf8)
        guard case .info(let parsed) = try XCTUnwrap(NowPlayingStreamParser.parse(line)) else {
            return XCTFail("expected info")
        }
        XCTAssertFalse(parsed.belongsToNetEase)
        XCTAssertNil(parsed.duration)
        XCTAssertEqual(parsed.position(at: 5_000), 0)
        XCTAssertFalse(info(title: "").belongsToNetEase)
    }

    func testDictionaryConversionMatchesMediaRemoteKeys() {
        let dictionary: NSDictionary = [
            "kMRMediaRemoteNowPlayingInfoTitle": "Song", "kMRMediaRemoteNowPlayingInfoArtist": "Artist",
            "kMRMediaRemoteNowPlayingInfoAlbum": "Album", "kMRMediaRemoteNowPlayingInfoDuration": 180,
            "kMRMediaRemoteNowPlayingInfoElapsedTime": 12.5, "kMRMediaRemoteNowPlayingInfoPlaybackRate": 0,
            "kMRMediaRemoteNowPlayingInfoTimestamp": Date(timeIntervalSince1970: 50)
        ]
        let parsed = NetEaseNowPlayingInfo(dictionary: dictionary, bundleIdentifier: "com.netease.163music")
        XCTAssertEqual(parsed.title, "Song")
        XCTAssertEqual(parsed.timestamp, 50)
        XCTAssertFalse(parsed.isPlaying)
        XCTAssertEqual(parsed.position(at: 500), 12.5, "paused position must not advance")
    }

    // MARK: Line framing

    func testLineBufferJoinsSplitChunksAndSplitsBatches() {
        var buffer = NowPlayingLineBuffer()
        XCTAssertEqual(buffer.append(Data("{\"a\":".utf8)), [])
        XCTAssertEqual(buffer.append(Data("1}\n{\"b\":2}\n\n{\"c\"".utf8)).map { String(decoding: $0, as: UTF8.self) },
                       ["{\"a\":1}", "{\"b\":2}"])
        XCTAssertEqual(buffer.append(Data(":3}\n".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["{\"c\":3}"])
    }

    func testLineBufferDropsOversizedRecords() {
        var buffer = NowPlayingLineBuffer()
        XCTAssertEqual(buffer.append(Data(repeating: 0x41, count: NowPlayingLineBuffer.maximumLineLength + 1)), [])
        XCTAssertEqual(buffer.append(Data("ok\n".utf8)), [Data("ok".utf8)])
    }

    // MARK: Timeline

    func testPositionAdvancesWithRateAndClampsToDuration() {
        XCTAssertEqual(info(elapsed: 10, timestamp: 1_000).position(at: 1_030), 40, accuracy: 0.001)
        XCTAssertEqual(info(rate: 2, elapsed: 10, timestamp: 1_000).position(at: 1_010), 30, accuracy: 0.001)
        XCTAssertEqual(info(elapsed: 10, timestamp: 1_000).position(at: 2_000), 200, "clamped to duration")
        XCTAssertEqual(info(rate: 0, elapsed: 10, timestamp: 1_000).position(at: 2_000), 10)
        XCTAssertEqual(info(elapsed: 10, timestamp: 1_000).position(at: 900), 10, "clock skew never rewinds")
        XCTAssertEqual(info(elapsed: .nan, timestamp: nil).position(at: 1), 0)
        XCTAssertEqual(info(elapsed: 50, timestamp: 1_000, duration: nil).position(at: 1_500), 550)
    }

    func testSnapshotCarriesNetEaseIdentity() throws {
        let snapshot = info(elapsed: 0, timestamp: 1_000).snapshot(now: 1_012, sampledAt: 7)
        let track = try XCTUnwrap(snapshot.track)
        XCTAssertEqual(snapshot.status, .playing)
        XCTAssertEqual(snapshot.position, 12, accuracy: 0.001)
        XCTAssertEqual(snapshot.sampledAt, 7)
        XCTAssertEqual(track.source, .neteaseMusic)
        XCTAssertEqual(track.id, NetEaseSamplingPolicy.trackID(title: "星海流光", artist: "LumiLyric"))
        XCTAssertEqual(track.legacyTrackIDs, ["neteaseMusic:ABC", "neteaseMusic:LumiLyric:星海流光"])
        XCTAssertEqual(info(rate: 0).snapshot(now: 0, sampledAt: 0).status, .paused)
    }

    // MARK: Commands and scripts

    func testCommandsTravelAsArgumentsNotScriptText() {
        XCTAssertEqual(NetEaseMediaRemoteCommand(.toggle).arguments, ["command", "2"])
        XCTAssertEqual(NetEaseMediaRemoteCommand(.pause).arguments, ["command", "1"])
        XCTAssertEqual(NetEaseMediaRemoteCommand(.next).arguments, ["command", "4"])
        XCTAssertEqual(NetEaseMediaRemoteCommand(.previous).arguments, ["command", "5"])
        XCTAssertEqual(NetEaseMediaRemoteCommand(.seek(61.25)).arguments, ["seek", "61.250"])
        XCTAssertEqual(NetEaseMediaRemoteCommand(.seek(-3)).arguments, ["seek", "0.000"])
        XCTAssertEqual(NetEaseMediaRemoteCommand(.seek(.infinity)).arguments, ["seek", "0.000"])
        let arguments = NetEaseMediaRemote.commandArguments(.next)
        XCTAssertEqual(Array(arguments.prefix(3)), ["-l", "JavaScript", "-e"])
        XCTAssertEqual(arguments[3], NetEaseMediaRemote.commandScript)
        XCTAssertEqual(Array(arguments.suffix(2)), ["command", "4"])
        XCTAssertEqual(NetEaseMediaRemote.streamArguments, ["-l", "JavaScript", "-e", NetEaseMediaRemote.streamScript])
        XCTAssertEqual(NetEaseMediaRemote.executable.path, "/usr/bin/osascript")
    }

    func testScriptsVerifyOwnershipAndGuardOrphans() {
        XCTAssertTrue(NetEaseMediaRemote.commandScript.contains("!== 'com.netease.163music') return 'mismatch'"))
        XCTAssertTrue(NetEaseMediaRemote.commandScript.contains("[0, 1, 2, 4, 5].indexOf(value) < 0"))
        XCTAssertTrue(NetEaseMediaRemote.streamScript.contains("if ($.getppid() !== parent) return;"))
        XCTAssertFalse(NetEaseMediaRemote.streamScript.contains("\\("))
        XCTAssertFalse(NetEaseMediaRemote.commandScript.contains("\\("))
    }

    func testCommandOutputParsing() {
        XCTAssertEqual(NetEaseMediaRemote.parseCommandOutput("ok\n"), .sent)
        XCTAssertEqual(NetEaseMediaRemote.parseCommandOutput("mismatch\n"), .notNowPlaying)
        XCTAssertEqual(NetEaseMediaRemote.parseCommandOutput("error"), .failed)
        XCTAssertEqual(NetEaseMediaRemote.parseCommandOutput(""), .failed)
    }

    func testRestartBackoff() {
        XCTAssertEqual(NetEaseStreamRestartPolicy.delay(consecutiveFailures: 0, cleanRecycle: true), 0.2)
        XCTAssertEqual(NetEaseStreamRestartPolicy.delay(consecutiveFailures: 1, cleanRecycle: false), 1)
        XCTAssertEqual(NetEaseStreamRestartPolicy.delay(consecutiveFailures: 3, cleanRecycle: false), 10)
        XCTAssertEqual(NetEaseStreamRestartPolicy.delay(consecutiveFailures: 99, cleanRecycle: false), 60)
    }

    func testConnectionLabels() {
        XCTAssertEqual(NetEaseConnectionState.mediaRemote.settingsTone, .connected)
        XCTAssertEqual(NetEaseConnectionState.unavailable.settingsTone, .problem)
        XCTAssertEqual(NetEaseConnectionState.notRunning.settingsTone, .inactive)
        XCTAssertTrue(NetEaseConnectionState.mediaRemote.settingsLabel.contains("无需辅助功能"))
    }

    // MARK: Arbitration

    func testPlayingNetEaseWinsOverPausedSpotify() {
        let candidates: [MusicPlayerSource: MusicSourceArbiter.Candidate] = [
            .spotify: .init(status: .paused, lastActivity: 9),
            .neteaseMusic: .init(status: .playing, lastActivity: 1),
            .appleMusic: .init(status: .notRunning, lastActivity: 10)
        ]
        XCTAssertEqual(MusicSourceArbiter.activeSource(in: candidates), .neteaseMusic)
        var both = candidates
        both[.spotify] = .init(status: .playing, lastActivity: 9)
        XCTAssertEqual(MusicSourceArbiter.activeSource(in: both), .spotify, "most recent playback wins ties")
    }

    // MARK: Bridge lifecycle

    @MainActor
    func testBridgeStreamsOnlyWhileNetEaseRunsAndPublishesNowPlaying() throws {
        var pid: pid_t?
        var streams: [FakeStream] = []
        let bridge = NetEasePlayerBridge(runningPID: { pid }, runAccessibilityCommand: { _, _ in },
                                         makeStream: { let stream = FakeStream(); streams.append(stream); return stream },
                                         sendMediaRemoteCommand: { _ in .sent })
        var snapshots: [SpotifySnapshot] = []
        var states: [NetEaseConnectionState] = []
        bridge.onSnapshot = { snapshots.append($0) }
        bridge.onConnectionChange = { states.append($0) }

        bridge.start()
        XCTAssertTrue(streams.isEmpty, "no helper while NetEase is closed")
        XCTAssertEqual(snapshots.last?.status, .notRunning)

        pid = 42
        bridge.refresh()
        bridge.refresh()
        XCTAssertEqual(streams.count, 1)
        XCTAssertEqual(streams[0].starts, 1)
        XCTAssertEqual(bridge.connection, .connecting)

        let now = Date().timeIntervalSince1970
        streams[0].emit(.info(info(elapsed: 30, timestamp: now - 5)))
        XCTAssertEqual(bridge.connection, .mediaRemote)
        let snapshot = try XCTUnwrap(snapshots.last)
        XCTAssertEqual(snapshot.status, .playing)
        XCTAssertEqual(snapshot.track?.title, "星海流光")
        XCTAssertEqual(snapshot.track?.source, .neteaseMusic)
        XCTAssertEqual(snapshot.position, 35, accuracy: 1)

        // Refresh republishes the extrapolated position without a new helper.
        bridge.refresh()
        XCTAssertEqual(streams.count, 1)
        XCTAssertEqual(snapshots.last?.track?.title, "星海流光")

        // Another app takes over Now Playing.
        streams[0].emit(.info(info(bundle: "com.spotify.client", title: "Other")))
        XCTAssertNil(bridge.mediaInfo)
        XCTAssertEqual(bridge.connection, .waitingForPlayback)
        XCTAssertNotEqual(snapshots.last?.track?.title, "Other")

        pid = nil
        bridge.refresh()
        XCTAssertFalse(streams[0].isRunning, "helper stops when NetEase quits")
        XCTAssertEqual(snapshots.last?.status, .notRunning)
        XCTAssertEqual(bridge.connection, .notRunning)

        pid = 43
        bridge.refresh()
        XCTAssertEqual(streams.count, 2)
        bridge.stop()
        XCTAssertFalse(streams[1].isRunning, "stop() cleans up the helper")
        XCTAssertEqual(bridge.connection, .disabled)
        XCTAssertEqual(states.first, .notRunning)
        XCTAssertTrue(states.contains(.mediaRemote))
    }

    @MainActor
    func testBridgeRestartsHelperAfterRecycleAndBacksOffAfterFailure() async throws {
        let pid: pid_t? = 42
        var streams: [FakeStream] = []
        let bridge = NetEasePlayerBridge(runningPID: { pid }, runAccessibilityCommand: { _, _ in },
                                         makeStream: { let stream = FakeStream(); streams.append(stream); return stream },
                                         sendMediaRemoteCommand: { _ in .sent })
        bridge.start()
        defer { bridge.stop() }
        XCTAssertEqual(streams.count, 1)
        streams[0].emit(.info(info()))
        streams[0].emit(.exited(0))
        XCTAssertEqual(bridge.connection, .mediaRemote, "clean recycle keeps the connection")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(streams.count, 2)

        streams[1].emit(.failure("unsupported"))
        XCTAssertEqual(bridge.connection, .unavailable)
        XCTAssertFalse(streams[1].isRunning)
        bridge.refresh()
        XCTAssertEqual(streams.count, 2, "backoff prevents rapid relaunches")
    }

    @MainActor
    func testTransportUsesMediaRemoteAndFallsBackToAccessibility() async throws {
        var streams: [FakeStream] = []
        let sent = OSAllocatedUnfairLock(initialState: [NetEaseMediaRemoteCommand]())
        let accessibility = OSAllocatedUnfairLock(initialState: [NetEaseAccessibility.Command]())
        let result = OSAllocatedUnfairLock(initialState: NetEaseMediaRemoteCommandResult.sent)
        let bridge = NetEasePlayerBridge(
            runningPID: { 42 },
            runAccessibilityCommand: { command, _ in accessibility.withLock { $0.append(command) } },
            makeStream: { let stream = FakeStream(); streams.append(stream); return stream },
            sendMediaRemoteCommand: { command in
                sent.withLock { $0.append(command) }
                return result.withLock { $0 }
            })
        bridge.start()
        defer { bridge.stop() }
        streams[0].emit(.info(info()))

        await bridge.previousTrack()?.value
        XCTAssertEqual(sent.withLock { $0 }, [.previous])
        XCTAssertEqual(accessibility.withLock { $0 }, [])

        result.withLock { $0 = .notNowPlaying }
        await bridge.previousTrack()?.value
        XCTAssertEqual(sent.withLock { $0 }, [.previous, .previous])
        XCTAssertEqual(accessibility.withLock { $0 }, [.previous])
    }

    // MARK: Real helper process cleanup

    @MainActor
    func testHelperProcessDeliversLinesAndIsTerminatedOnStop() async throws {
        let stream = HelperProcessStream(executable: URL(fileURLWithPath: "/bin/sh"),
                                         arguments: ["-c", #"echo '{"type":"heartbeat"}'; exec sleep 30"#])
        var events: [NowPlayingStreamEvent] = []
        stream.onEvent = { events.append($0) }
        stream.start()
        let pid = try XCTUnwrap(stream.processIdentifier)
        for _ in 0..<40 where events.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(events, [.heartbeat])
        XCTAssertEqual(kill(pid, 0), 0, "helper is alive while streaming")

        stream.stop()
        XCTAssertFalse(stream.isRunning)
        var alive = true
        for _ in 0..<40 where alive {
            try await Task.sleep(for: .milliseconds(50))
            alive = kill(pid, 0) == 0
        }
        XCTAssertFalse(alive, "stop() terminates and reaps the helper")
        XCTAssertEqual(events, [.heartbeat], "no events after stop")
    }

    @MainActor
    func testHelperProcessReportsExit() async throws {
        let stream = HelperProcessStream(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exit 3"])
        var events: [NowPlayingStreamEvent] = []
        stream.onEvent = { events.append($0) }
        stream.start()
        for _ in 0..<40 where events.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(events, [.exited(3)])
        XCTAssertFalse(stream.isRunning)
    }
}
