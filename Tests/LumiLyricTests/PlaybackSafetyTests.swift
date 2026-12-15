import Combine
import QuartzCore
import XCTest
@testable import LumiLyricCore

private final class OfflineLyricsProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

private final class RecordingDefaults: UserDefaults {
    var playlistWriteCount = 0
    override func set(_ value: Any?, forKey key: String) {
        if key.hasSuffix("recentPlaylists.v1") { playlistWriteCount += 1 }
        super.set(value, forKey: key)
    }
}

final class PlaybackSafetyTests: XCTestCase {
    private let a = TrackInfo(id: "a", title: "One", artist: "Test", album: "", duration: 90)
    private let b = TrackInfo(id: "b", title: "Two", artist: "Test", album: "", duration: 90)

    @MainActor
    private func fixture() -> (LyricsViewModel, SimulatedAudioBackend, RecordingDefaults, URL) {
        let suite = UUID().uuidString
        let defaults = RecordingDefaults(suiteName: suite)!
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineLyricsProtocol.self]
        let backend = SimulatedAudioBackend()
        let model = LyricsViewModel(
            themeStore: ThemeStore(userDefaults: defaults, saveDebounceInterval: 0),
            lyricsService: LyricsService(cacheDirectory: cache, sessionConfiguration: config),
            audioDeviceManager: AudioDeviceManager(backend: backend),
            quotesStore: LyricQuotesStore(storageURL: cache.appendingPathComponent("quotes.json")),
            statsStore: temporaryStatsStore()
        )
        // Do not start real player bridges. Only inject snapshots and observe pause requests.
        model.sleepTimer.onTriggerPause = {}
        addTeardownBlock { @MainActor in
            model.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: cache)
        }
        return (model, backend, defaults, cache)
    }

    @MainActor
    private func sample(_ model: LyricsViewModel, _ track: TrackInfo?, _ status: PlaybackStatus = .playing) {
        model.applySpotifySnapshot(.init(status: status, track: track, position: 5, sampledAt: CACurrentMediaTime()))
    }

    @MainActor
    private func fade(_ timer: SleepTimerController) {
        timer.start(preset: .minutes(1), currentTrackID: "a", now: 100)
        timer.step(now: 156)
    }

    @MainActor
    func testFadeNeverWritesForIdlePausedDemoOrMutedPlayback() {
        let (model, backend, _, _) = fixture()
        let timer = model.sleepTimer
        fade(timer)
        timer.cancel()
        sample(model, a, .paused)
        fade(timer)
        timer.cancel()
        model.isDemoMode = true
        fade(timer)
        timer.cancel()
        model.playPause()
        fade(timer)
        timer.cancel()
        model.isDemoMode = false
        sample(model, a)
        model.audioDeviceManager.refresh()
        backend.values[9901]?[.mute] = 1
        fade(timer)
        timer.step(now: 160)
        timer.cancel()
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertEqual(backend.values[9901]?[.mute], 1)
    }

    @MainActor
    func testFadeUsesFreshHardwareAndPreservesExternalMuteOrVolumeAdjustment() {
        let (model, backend, _, _) = fixture()
        sample(model, a)
        model.audioDeviceManager.refresh()
        backend.values[9901]?[.mainVolume] = 0.2
        fade(model.sleepTimer)
        XCTAssertEqual(backend.values[9901]?[.mainVolume] ?? 0, 0.105, accuracy: 0.001)
        backend.values[9901]?[.mute] = 1
        model.sleepTimer.step(now: 157)
        model.sleepTimer.cancel()
        XCTAssertEqual(backend.values[9901]?[.mainVolume], 0.2)
        XCTAssertEqual(backend.values[9901]?[.mute], 1)
        XCTAssertFalse(backend.writes.contains { $0.property == .mute })
        backend.values[9901]?[.mute] = 0
        fade(model.sleepTimer)
        backend.values[9901]?[.mainVolume] = 0.09
        model.sleepTimer.step(now: 158)
        model.sleepTimer.cancel()
        XCTAssertEqual(backend.values[9901]?[.mainVolume], 0.09)
    }

    @MainActor
    func testDelayedFloatReadbackDoesNotSuppressRestore() throws {
        let (model, backend, _, _) = fixture()
        sample(model, a)
        backend.deferWrite = true
        fade(model.sleepTimer)
        let written = try XCTUnwrap(backend.writes.first?.value)
        backend.values[9901]?[.mainVolume] = Double(Float(written))
        backend.deferWrite = false
        model.sleepTimer.step(now: 158)
        XCTAssertLessThan(backend.values[9901]?[.mainVolume] ?? 1, 0.2)
        model.sleepTimer.step(now: 160)
        model.cancelSleepTimer()
        XCTAssertEqual(backend.values[9901]?[.mainVolume], 0.8)
    }

    @MainActor
    func testSwitchDuringFadeRestoresOriginalAndNeverFadesNewOutput() {
        let (model, backend, _, _) = fixture()
        sample(model, a)
        fade(model.sleepTimer)
        XCTAssertLessThan(backend.values[9901]?[.mainVolume] ?? 1, 0.5)
        backend.select(9902)
        model.sleepTimer.step(now: 157)
        model.sleepTimer.step(now: 159)
        model.sleepTimer.step(now: 160)
        model.sleepTimer.cancel()
        XCTAssertEqual(backend.values[9901]?[.mainVolume], 0.8)
        XCTAssertEqual(backend.values[9902]?[.mainVolume], 0.12)
        XCTAssertTrue(backend.writes.allSatisfy { $0.id == 9901 })
    }

    @MainActor
    func testSwitchDuringDelayedRestoreWritesOnlyToOriginalDevice() async throws {
        let (model, backend, _, _) = fixture()
        sample(model, a)
        fade(model.sleepTimer)
        model.sleepTimer.step(now: 160)
        backend.select(9902)
        model.audioDeviceManager.refresh()
        XCTAssertLessThan(backend.values[9901]?[.mainVolume] ?? 1, 0.5)
        try await Task.sleep(for: .milliseconds(1400))
        XCTAssertEqual(backend.values[9901]?[.mainVolume], 0.8)
        XCTAssertEqual(model.audioDeviceManager.volume, 0.12)
        XCTAssertTrue(backend.writes.allSatisfy { $0.id == 9901 })
    }

    @MainActor
    func testPendingRestoreRunsExactlyOnceAcrossCancelRestartAndShutdown() async throws {
        let (model, backend, _, _) = fixture()
        sample(model, a)
        let timer = model.sleepTimer
        for operation in 0..<3 {
            fade(timer)
            timer.step(now: 159.5)
            timer.step(now: 160)
            XCTAssertFalse(timer.isActive)
            XCTAssertLessThan(backend.values[9901]?[.mainVolume] ?? 1, 0.06)
            switch operation {
            case 0: timer.cancel(restoreVolume: true)
            case 1: timer.start(preset: .minutes(15), currentTrackID: "a")
            default: model.stop()
            }
            XCTAssertEqual(backend.values[9901]?[.mainVolume], 0.8)
        }
        XCTAssertEqual(backend.writes.filter { $0.value == 0.8 }.count, 3)
        try await Task.sleep(for: .milliseconds(1400))
        XCTAssertEqual(backend.writes.filter { $0.value == 0.8 }.count, 3)
    }

    func testMissingMetadataWhilePlayingIsDistinctFromStopAndExit() {
        let raw = ["playing", "", "", "", "", "0", "0", "", "false", "false"].joined(separator: "\u{001F}")
        for (input, status) in [(raw, PlaybackStatus.playing), ("STOPPED", .stopped), ("NOT_RUNNING", .notRunning)] {
            let parsed = SpotifyBridge.parsePlayerState(input, source: .spotify, sampleTime: 1)
            XCTAssertNil(parsed.track)
            XCTAssertEqual(parsed.status, status)
        }
    }

    @MainActor
    func testAfterTrackIgnoresStoppedGapAndPausesOnceOnNextSong() {
        let (model, _, _, _) = fixture()
        var pauses = 0
        model.sleepTimer.onTriggerPause = { pauses += 1 }
        sample(model, a)
        model.setSleepTimer(.afterCurrentTrack)
        XCTAssertEqual(model.sleepTimer.cancellationTitle, "取消定时（播完当前歌曲后暂停）")
        sample(model, nil, .stopped)
        XCTAssertTrue(model.sleepTimer.isActive)
        XCTAssertEqual(pauses, 0)
        sample(model, a)
        sample(model, nil, .stopped)
        sample(model, b, .paused)
        XCTAssertEqual(pauses, 0)
        sample(model, b)
        sample(model, b)
        XCTAssertEqual(pauses, 1)
        XCTAssertFalse(model.sleepTimer.isActive)
    }

    @MainActor
    func testDemoChangeEndAndExitCleanUpTimerAndLoop() async throws {
        let backend = SimulatedAudioBackend()
        let model = LyricsViewModel(
            audioDeviceManager: AudioDeviceManager(backend: backend),
            statsStore: temporaryStatsStore()
        )
        defer { model.stop() }
        model.isDemoMode = true
        model.toggleLoop(line: DemoTrackProvider.document.lines[2])
        model.setSleepTimer(.afterCurrentTrack)
        model.selectPlaylistEntry(model.playlistState.entries[1])
        XCTAssertNil(model.loopingLine)
        XCTAssertEqual(model.playbackStatus, .paused)
        XCTAssertFalse(model.sleepTimer.isActive)
        model.selectPlaylistEntry(model.playlistState.entries[0])
        model.setSleepTimer(.afterCurrentTrack)
        model.seek(to: model.timeline.duration)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.playbackStatus, .paused)
        XCTAssertEqual(model.rawPosition(), model.timeline.duration)
        XCTAssertFalse(model.sleepTimer.isActive)
        model.setSleepTimer(.afterCurrentTrack)
        model.isDemoMode = false
        XCTAssertFalse(model.sleepTimer.isActive)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    @MainActor
    func testReplacingLyricsClearsLoopOnImportCandidateRefreshAndSearch() async throws {
        let (model, _, _, cache) = fixture()
        let first = cache.appendingPathComponent("one.lrc")
        let second = cache.appendingPathComponent("two.lrc")
        try "[00:03.00]First line\n[00:08.00]Next line".write(to: first, atomically: true, encoding: .utf8)
        try "[00:20.00]New version\n[00:26.00]Next line".write(to: second, atomically: true, encoding: .utf8)
        _ = try await model.lyricsService.importLocalLRC(from: first, for: a)
        sample(model, a)
        for _ in 0..<100 where model.isLoadingLyrics { try await Task.sleep(for: .milliseconds(10)) }
        let old = try XCTUnwrap(model.lyricDocument?.lines.first)
        model.toggleLoop(line: old)
        model.importLocalLRC(from: second, for: a)
        XCTAssertNil(model.loopingLine)
        for _ in 0..<100 where model.candidates.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.lyricDocument?.lines.first?.startTime, 20)
        model.toggleLoop(line: try XCTUnwrap(model.lyricDocument?.lines.first))
        model.selectCandidate(at: 1)
        XCTAssertNil(model.loopingLine)
        for _ in 0..<100 where model.isLoadingLyrics { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.lyricDocument?.lines.first?.startTime, 3)
        model.toggleLoop(line: old)
        model.searchLyricsManually(title: "Another", artist: "")
        XCTAssertNil(model.loopingLine)
        model.toggleLoop(line: old)
        model.refreshLyricsOnline()
        XCTAssertNil(model.loopingLine)
        model.seek(to: 26.1)
        model.checkSingleLineLoop(at: CACurrentMediaTime() + 1)
        XCTAssertGreaterThan(model.rawPosition(), 26)
    }

    @MainActor
    func testDuplicateSnapshotsDoNotPublishOrSavePlaylist() {
        let (model, _, defaults, _) = fixture()
        var updates = 0
        let observation = model.$playlistState.dropFirst().sink { _ in updates += 1 }
        defer { observation.cancel() }
        for _ in 0..<10 { sample(model, a) }
        XCTAssertEqual(defaults.playlistWriteCount, 1)
        XCTAssertEqual(updates, 1)
        sample(model, b)
        XCTAssertEqual(defaults.playlistWriteCount, 2)
        XCTAssertEqual(updates, 2)
        XCTAssertEqual(model.playlistState.entries.map(\.id), [b.id, a.id])
    }
}
