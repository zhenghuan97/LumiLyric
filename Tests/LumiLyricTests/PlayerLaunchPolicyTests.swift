import XCTest
@testable import LumiLyricCore

final class PlayerLaunchPolicyTests: XCTestCase {
    func testPrefersActivePlayerSourceOverEverything() {
        let track = TrackInfo(id: "t1", title: "A", artist: "B", album: "", duration: 180, source: .spotify)
        let target = PlayerLaunchPolicy.targetSource(
            active: .appleMusic,
            track: track,
            enabled: [.spotify, .appleMusic, .neteaseMusic],
            running: [.spotify, .appleMusic],
            installed: [.spotify, .appleMusic, .neteaseMusic]
        )
        XCTAssertEqual(target, .appleMusic)
    }

    func testFallsBackToNonDemoTrackSourceWhenNoActiveSource() {
        let track = TrackInfo(id: "t1", title: "A", artist: "B", album: "", duration: 180, isDemo: false, source: .neteaseMusic)
        let target = PlayerLaunchPolicy.targetSource(
            active: nil,
            track: track,
            enabled: [.spotify, .appleMusic, .neteaseMusic],
            running: [.spotify],
            installed: [.spotify, .appleMusic, .neteaseMusic]
        )
        XCTAssertEqual(target, .neteaseMusic)
    }

    func testIgnoresDemoTrackAndFallsBackToRunningThenInstalledEnabledPlayer() {
        let demoTrack = DemoTrackProvider.track
        let runningPick = PlayerLaunchPolicy.targetSource(
            active: nil,
            track: demoTrack,
            enabled: [.spotify, .appleMusic, .neteaseMusic],
            running: [.neteaseMusic],
            installed: [.spotify, .appleMusic, .neteaseMusic]
        )
        XCTAssertEqual(runningPick, .neteaseMusic)

        let installedPick = PlayerLaunchPolicy.targetSource(
            active: nil,
            track: demoTrack,
            enabled: [.appleMusic, .neteaseMusic],
            running: [],
            installed: [.spotify, .appleMusic, .neteaseMusic]
        )
        XCTAssertEqual(installedPick, .appleMusic)
    }

    func testReturnsNilWhenNoEnabledPlayerInstalledOrRunning() {
        let target = PlayerLaunchPolicy.targetSource(
            active: nil,
            track: nil,
            enabled: [.spotify],
            running: [.appleMusic],
            installed: [.appleMusic]
        )
        XCTAssertNil(target)
    }
}
