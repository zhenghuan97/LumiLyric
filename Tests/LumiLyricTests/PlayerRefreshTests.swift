import XCTest
import os
@testable import LumiLyricCore

final class PlayerRefreshTests: XCTestCase {
    private static func sample(_ position: Int, state: String = "playing", source: MusicPlayerSource = .appleMusic)
        -> PlayerScriptRunner.Output {
        .success([state, "42", "Song", "Artist", "Album", source == .spotify ? "180000" : "180", String(position), "", "false", "off"]
            .joined(separator: "\u{1f}"))
    }

    @MainActor
    private final class Playback {
        private let source: MusicPlayerSource
        private let runner: PlayerScriptRunner
        var frames: [SpotifySnapshot] = []
        var errors: [String] = []
        var retries: [Duration] = []
        var failures: [Int] = []
        private let callCount = OSAllocatedUnfairLock(initialState: 0)
        var calls: Int { callCount.withLock { $0 } }

        init(_ source: MusicPlayerSource, _ responses: [PlayerScriptRunner.Output]) {
            self.source = source
            runner = PlayerScriptRunner { [callCount] script, request in
                XCTAssertEqual(request.kind, .state)
                XCTAssertEqual(request.kind.timeout, 2)
                XCTAssertTrue(script.contains(source.bundleIdentifier))
                let index = callCount.withLock { count in defer { count += 1 }; return count }
                guard index < responses.count else {
                    XCTFail("Unexpected refresh after \(index) calls")
                    return .failure(.timeout)
                }
                return responses[index]
            }
        }

        private func recordRetry(_ delay: Duration) {
            XCTAssertEqual(bridge.snapshot, frames.last)
            XCTAssertEqual(bridge.snapshot.status, .playing)
            XCTAssertTrue(bridge.isCalibrating)
            XCTAssertNil(bridge.lastError)
            retries.append(delay)
            failures.append(bridge.consecutiveRefreshFailures)
        }

        lazy var bridge: SpotifyBridge = {
            let bridge = SpotifyBridge(source: source, runner: runner, runningCheck: { true }, sleep: { [weak self] delay in
                await self?.recordRetry(delay)
            })
            bridge.onSnapshotUpdate = { [weak self] sample, _ in self?.frames.append(sample) }
            bridge.onError = { [weak self] in self?.errors.append($0) }
            return bridge
        }()
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for simulated player", file: file, line: line)
    }

    @MainActor
    func testTransientFailuresKeepThePlayingAnchorAndTimerUntilAutomaticRecovery() async throws {
        for source in [MusicPlayerSource.appleMusic, .spotify] {
            let playback = Playback(source, [
                Self.sample(10, source: source), .failure(.timeout), Self.sample(12, source: source),
                .failure(.executionFailed("busy")), .failure(.timeout), Self.sample(18, source: source)
            ])
            let bridge = playback.bridge
            bridge.start()
            defer { bridge.stop() }
            try await waitUntil { bridge.snapshot.status == .playing }
            for position in [12.0, 18.0] {
                bridge.refresh()
                try await waitUntil { bridge.snapshot.position == position }
                XCTAssertEqual(bridge.consecutiveRefreshFailures, 0)
                XCTAssertTrue(bridge.isCalibrating)
            }
            XCTAssertEqual(playback.frames.map(\.status), [.playing, .playing, .playing])
            XCTAssertEqual(playback.retries, [.milliseconds(800), .milliseconds(800), .milliseconds(1800)])
            XCTAssertEqual(playback.failures, [1, 1, 2])
            XCTAssertTrue(playback.errors.isEmpty)
        }
    }

    @MainActor
    func testThirdFailureStopsCalibrationAndExhaustsRetriesUntilAnExternalRefresh() async throws {
        for source in [MusicPlayerSource.appleMusic, .spotify] {
            let playback = Playback(source, [Self.sample(10, source: source), .failure(.timeout),
                                              .failure(.executionFailed("busy")), .failure(.timeout), Self.sample(20, source: source)])
            let bridge = playback.bridge
            bridge.start()
            defer { bridge.stop() }
            try await waitUntil { bridge.snapshot.status == .playing }
            bridge.refresh()
            try await waitUntil { bridge.snapshot.status == .paused }
            XCTAssertGreaterThanOrEqual(bridge.snapshot.position, 10)
            XCTAssertEqual(bridge.consecutiveRefreshFailures, 3)
            XCTAssertFalse(bridge.isCalibrating)
            XCTAssertEqual(playback.retries, [.milliseconds(800), .milliseconds(1800)])
            XCTAssertEqual(playback.errors.count, 1)
            XCTAssertEqual(playback.frames.map(\.status), [.playing, .paused])
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(playback.calls, 4)
            bridge.refresh(forceSnap: true)
            try await waitUntil { bridge.snapshot.position == 20 }
            XCTAssertTrue(bridge.isCalibrating)
            XCTAssertNil(bridge.lastError)
            XCTAssertEqual(bridge.consecutiveRefreshFailures, 0)
        }
    }

    @MainActor
    func testExplicitNonPlayingResponseEndsRetriesImmediately() async throws {
        let states: [(PlayerScriptRunner.Output, PlaybackStatus)] = [
            (Self.sample(9, state: "paused"), .paused), (.success("STOPPED"), .stopped), (.success("NOT_RUNNING"), .notRunning)
        ]
        for (response, expected) in states {
            let playback = Playback(.appleMusic, [Self.sample(8), .failure(.timeout), response])
            let bridge = playback.bridge
            bridge.start()
            defer { bridge.stop() }
            try await waitUntil { bridge.snapshot.status == .playing }
            bridge.refresh()
            try await waitUntil { bridge.snapshot.status == expected }
            XCTAssertFalse(bridge.isCalibrating)
            XCTAssertEqual(bridge.consecutiveRefreshFailures, 0)
            XCTAssertEqual(playback.retries, [.milliseconds(800)])
            XCTAssertTrue(playback.errors.isEmpty)
            XCTAssertEqual(playback.calls, 3)
        }
    }

    @MainActor
    func testMalformedResponsesCannotMasqueradeAsPauseOrExit() async throws {
        let playback = Playback(.appleMusic, [Self.sample(8), .success(""), Self.sample(9, state: "unknown"), Self.sample(12)])
        let bridge = playback.bridge
        bridge.start()
        defer { bridge.stop() }
        try await waitUntil { bridge.snapshot.status == .playing }
        bridge.refresh()
        try await waitUntil { bridge.snapshot.position == 12 }
        XCTAssertEqual(playback.frames.map(\.status), [.playing, .playing])
        XCTAssertEqual(playback.failures, [1, 2])
    }

    @MainActor
    func testForcedSampleCancelsPendingBackoff() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let runner = PlayerScriptRunner { _, _ in
            switch calls.withLock({ $0 += 1; return $0 }) {
            case 1: return Self.sample(8)
            case 2: return .failure(.timeout)
            default: return Self.sample(10, state: "paused")
            }
        }
        let bridge = SpotifyBridge(source: .appleMusic, runner: runner, runningCheck: { true }, sleep: { _ in
            do { try await Task.sleep(for: .seconds(10)) }
            catch { cancelled.withLock { $0 = true }; throw error }
        })
        bridge.start()
        defer { bridge.stop() }
        try await waitUntil { bridge.snapshot.status == .playing }
        bridge.refresh()
        try await waitUntil { bridge.consecutiveRefreshFailures == 1 }
        bridge.refresh(forceSnap: true)
        try await waitUntil { bridge.snapshot.status == .paused && cancelled.withLock { $0 } }
        XCTAssertEqual(bridge.consecutiveRefreshFailures, 0)
        XCTAssertFalse(bridge.isCalibrating)
        XCTAssertEqual(calls.withLock { $0 }, 3)
    }

    @MainActor
    func testRestartCancelsInflightRefreshAndIgnoresStaleResult() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let runner = PlayerScriptRunner { _, request in
            if calls.withLock({ $0 += 1; return $0 }) == 1 {
                XCTAssertEqual(request.wake.wait(timeout: .now() + 2), .success)
                XCTAssertTrue(request.isCancelled)
                return Self.sample(2, state: "paused")
            }
            return Self.sample(30)
        }
        let bridge = SpotifyBridge(source: .appleMusic, runner: runner, runningCheck: { true })
        var frames: [PlaybackStatus] = []
        bridge.onSnapshotUpdate = { snapshot, _ in frames.append(snapshot.status) }
        bridge.start()
        defer { bridge.stop() }
        try await waitUntil { calls.withLock { $0 == 1 } }
        bridge.stop()
        bridge.start()
        try await waitUntil { bridge.snapshot.position == 30 }
        XCTAssertEqual(frames, [.playing])
        XCTAssertTrue(bridge.isCalibrating)
    }

    @MainActor
    func testExitBeforeOrDuringRefreshBypassesRetryAndClearsTrack() async throws {
        for exitDuringRefresh in [false, true] {
            let running = OSAllocatedUnfairLock(initialState: true)
            let calls = OSAllocatedUnfairLock(initialState: 0)
            let runner = PlayerScriptRunner { _, _ in
                if calls.withLock({ $0 += 1; return $0 }) == 1 { return Self.sample(10) }
                running.withLock { $0 = false }
                return .failure(.timeout)
            }
            let bridge = SpotifyBridge(source: .appleMusic, runner: runner, runningCheck: { running.withLock { $0 } },
                                       sleep: { _ in XCTFail("No retries after exit") })
            bridge.start()
            defer { bridge.stop() }
            try await waitUntil { bridge.snapshot.status == .playing }
            running.withLock { $0 = exitDuringRefresh }
            bridge.refresh()
            try await waitUntil { bridge.snapshot.status == .notRunning }
            XCTAssertNil(bridge.snapshot.track)
            XCTAssertFalse(bridge.isCalibrating)
            XCTAssertEqual(bridge.consecutiveRefreshFailures, 0)
            XCTAssertEqual(calls.withLock { $0 }, exitDuringRefresh ? 2 : 1)
        }
    }

    @MainActor
    func testStatePreemptsRunningArtworkWithoutOverlappingAppleEvents() async throws {
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let runner = PlayerScriptRunner { script, request in
            if request.kind == .artwork {
                XCTAssertTrue(script.contains("raw data of artwork"))
                XCTAssertEqual(request.kind.timeout, 1.8)
                events.withLock { $0.append("artwork") }
                XCTAssertEqual(request.wake.wait(timeout: .now() + request.kind.timeout), .success)
                XCTAssertTrue(request.isCancelled)
                events.withLock { $0.append("cancelled") }
                return .failure(.timeout)
            }
            XCTAssertEqual(request.kind, .state)
            events.withLock { $0.append("state") }
            return Self.sample(22)
        }
        let bridge = SpotifyBridge(source: .appleMusic, runner: runner, runningCheck: { true })
        let track = TrackInfo(id: "appleMusic:42", title: "Song", artist: "Artist", album: "Album",
                              duration: 180, source: .appleMusic)
        let artwork = Task { await SpotifyBridge.fetchAppleMusicArtwork(for: track, runner: runner) }
        defer { artwork.cancel(); bridge.stop() }
        try await waitUntil { events.withLock { $0 == ["artwork"] } }
        let clock = ContinuousClock()
        let start = clock.now
        bridge.start()
        try await waitUntil { bridge.snapshot.position == 22 }
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(1))
        XCTAssertEqual(events.withLock { $0 }, ["artwork", "cancelled", "state"])
        let result = await artwork.value
        XCTAssertNil(result)
    }

    @MainActor
    func testArtworkIsSkippedWhileStateRuns() async throws {
        let started = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let runner = PlayerScriptRunner { _, request in
            guard request.kind == .state else { XCTFail("Artwork should skip the busy player"); return .success("") }
            started.withLock { $0 = true }
            XCTAssertEqual(release.wait(timeout: .now() + 2), .success)
            return Self.sample(12)
        }
        let bridge = SpotifyBridge(source: .appleMusic, runner: runner, runningCheck: { true })
        bridge.start()
        defer { bridge.stop() }
        try await waitUntil { started.withLock { $0 } }
        let track = TrackInfo(id: "appleMusic:42", title: "Song", artist: "Artist", album: "Album",
                              duration: 180, source: .appleMusic)
        let result = await SpotifyBridge.fetchAppleMusicArtwork(for: track, runner: runner)
        XCTAssertNil(result)
        release.signal()
        try await waitUntil { bridge.snapshot.position == 12 }
    }

    @MainActor
    func testStateTakesPriorityAndInterruptedPlaylistRetriesAfterSample() async throws {
        let events = OSAllocatedUnfairLock(initialState: [PlayerScriptRunner.Kind]())
        let runner = PlayerScriptRunner { _, request in
            let count = events.withLock { $0.append(request.kind); return $0.count }
            if count == 1 {
                XCTAssertEqual(request.wake.wait(timeout: .now() + 2), .success)
                XCTAssertTrue(request.isCancelled)
                return .failure(.timeout)
            }
            if request.kind == .state { return Self.sample(18) }
            return .success("Mix\u{1f}1\u{1e}1\u{1f}A1\u{1f}Song")
        }
        let bridge = SpotifyBridge(source: .appleMusic, runner: runner, runningCheck: { true })
        let playlist = Task { await bridge.fetchCurrentPlaylist() }
        defer { playlist.cancel(); bridge.stop() }
        try await waitUntil { events.withLock { $0 == [.playlist] } }
        bridge.start()
        let result = await playlist.value
        XCTAssertEqual(result?.title, "Mix")
        XCTAssertEqual(events.withLock { $0 }, [.playlist, .state, .playlist])
    }
}
