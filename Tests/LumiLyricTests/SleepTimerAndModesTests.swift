import XCTest
@testable import LumiLyricCore

final class SleepTimerAndModesTests: XCTestCase {
    func testSleepTimerFadeFactorCurve() {
        XCTAssertEqual(SleepTimerMath.fadeFactor(remainingSeconds: 10.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(SleepTimerMath.fadeFactor(remainingSeconds: 8.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(SleepTimerMath.fadeFactor(remainingSeconds: 4.0), 0.525, accuracy: 0.001)
        XCTAssertEqual(SleepTimerMath.fadeFactor(remainingSeconds: 0.0), 0.05, accuracy: 0.0001)
        XCTAssertLessThan(
            SleepTimerMath.fadeFactor(remainingSeconds: 2.0),
            SleepTimerMath.fadeFactor(remainingSeconds: 6.0)
        )
    }

    func testSleepTimerFormattedRemaining() {
        XCTAssertEqual(SleepTimerMath.formattedRemaining(0), "00:00")
        XCTAssertEqual(SleepTimerMath.formattedRemaining(59.2), "01:00")
        XCTAssertEqual(SleepTimerMath.formattedRemaining(15 * 60), "15:00")
        XCTAssertEqual(SleepTimerMath.formattedRemaining(3661), "1:01:01")
    }

    @MainActor
    func testSleepTimerCountdownFadesVolumeAndTriggersPause() {
        let controller = SleepTimerController()
        let backend = SimulatedAudioBackend()
        var pauseCount = 0
        controller.audio = AudioDeviceManager(backend: backend)
        controller.canFadePlayback = { true }
        controller.onTriggerPause = { pauseCount += 1 }

        controller.start(preset: .minutes(1), currentTrackID: "track-1", now: 1000)
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(controller.badgeText, "01:00")

        // Before fade window (50s left) -> no volume change
        controller.step(now: 1010)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertEqual(pauseCount, 0)

        // Inside fade window (4s left) -> volume fades smoothly down
        controller.step(now: 1056)
        XCTAssertEqual(backend.writes.count, 1)
        XCTAssertLessThan(backend.values[9901]?[.mainVolume] ?? 1, 0.5)
        XCTAssertEqual(pauseCount, 0)

        // End of countdown -> triggers pause & resets mode
        controller.step(now: 1060)
        XCTAssertEqual(pauseCount, 1)
        XCTAssertFalse(controller.isActive)
        XCTAssertNil(controller.badgeText)
    }

    @MainActor
    func testSleepTimerCancelRestoresFadedVolume() {
        let controller = SleepTimerController()
        let backend = SimulatedAudioBackend()
        backend.values[9901]?[.mainVolume] = 0.72
        controller.audio = AudioDeviceManager(backend: backend)
        controller.canFadePlayback = { true }

        controller.start(preset: .minutes(1), currentTrackID: nil, now: 100)
        controller.step(now: 158) // 2s remaining -> faded
        XCTAssertLessThan(backend.values[9901]?[.mainVolume] ?? 1, 0.3)

        controller.cancel(restoreVolume: true)
        XCTAssertEqual(backend.values[9901]?[.mainVolume] ?? 0, 0.72, accuracy: 0.001)
        XCTAssertFalse(controller.isActive)
    }

    @MainActor
    func testSleepTimerAfterCurrentTrackTriggersOnTrackChange() {
        let controller = SleepTimerController()
        var pauseCount = 0
        controller.onTriggerPause = { pauseCount += 1 }

        controller.start(preset: .afterCurrentTrack, currentTrackID: "song-a")
        XCTAssertEqual(controller.badgeText, "播完本曲")

        // Same track does not trigger
        controller.handleTrackChanged(newTrackID: "song-a")
        XCTAssertEqual(pauseCount, 0)
        XCTAssertTrue(controller.isActive)

        // Next track triggers pause and clears timer
        controller.handleTrackChanged(newTrackID: "song-b")
        XCTAssertEqual(pauseCount, 1)
        XCTAssertFalse(controller.isActive)
    }

    func testSpotifyBridgeParsesShuffleAndRepeatModes() {
        let sep = String(UnicodeScalar(31))
        let rawSpotify = ["PLAYING", "spotify:track:1", "Midnight", "Lumi", "Album", "180000", "42.5", "", "true", "true"].joined(separator: sep)
        let spotifySnap = SpotifyBridge.parsePlayerState(rawSpotify, source: .spotify, sampleTime: 10)
        XCTAssertEqual(spotifySnap.isShuffling, true)
        XCTAssertEqual(spotifySnap.repeatMode, .all)

        let rawApple = ["PLAYING", "ABC123", "Dawn", "Artist", "LP", "200", "12.0", "", "false", "one"].joined(separator: sep)
        let appleSnap = SpotifyBridge.parsePlayerState(rawApple, source: .appleMusic, sampleTime: 10)
        XCTAssertEqual(appleSnap.isShuffling, false)
        XCTAssertEqual(appleSnap.repeatMode, .one)
    }

    @MainActor
    func testViewModelPlaybackModesAndQuickSleepCycle() {
        let vm = LyricsViewModel(
            audioDeviceManager: AudioDeviceManager(backend: SimulatedAudioBackend()),
            statsStore: temporaryStatsStore()
        )
        vm.isDemoMode = true

        XCTAssertFalse(vm.isShuffling)
        vm.toggleShuffle()
        XCTAssertTrue(vm.isShuffling)

        XCTAssertEqual(vm.repeatMode, .off)
        vm.cycleRepeat()
        XCTAssertEqual(vm.repeatMode, .all)
        vm.cycleRepeat()
        XCTAssertEqual(vm.repeatMode, .one)
        vm.cycleRepeat()
        XCTAssertEqual(vm.repeatMode, .off)

        XCTAssertFalse(vm.sleepTimer.isActive)
        vm.cycleQuickSleepTimer() // -> 15m
        XCTAssertEqual(vm.sleepTimer.badgeText, "15:00")
        vm.cycleQuickSleepTimer() // -> 30m
        XCTAssertEqual(vm.sleepTimer.badgeText, "30:00")
        vm.cycleQuickSleepTimer() // -> afterCurrentTrack
        XCTAssertEqual(vm.sleepTimer.badgeText, "播完本曲")
        vm.cycleQuickSleepTimer() // -> off
        XCTAssertFalse(vm.sleepTimer.isActive)

        vm.stop()
    }
}
