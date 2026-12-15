import XCTest
import os
@testable import LumiLyricCore

final class PlaybackTransportTests: XCTestCase {
    func testTrackChangeRecoveryWaitsForUsableMetadata() {
        let previous = TrackInfo(id: "A", title: "First", artist: "Artist", album: "", duration: 90)
        let next = TrackInfo(id: "B", title: "Second", artist: "Artist", album: "", duration: 90)
        let recovery = TrackChangeRecovery(previous: .init(status: .playing, track: previous, position: 30, sampledAt: 1))
        XCTAssertFalse(recovery.hasNewTrack(.init(status: .stopped, track: nil, position: 0, sampledAt: 2)))
        XCTAssertFalse(recovery.hasNewTrack(.init(status: .playing, track: previous, position: 31, sampledAt: 2)))
        XCTAssertFalse(recovery.hasNewTrack(.init(status: .paused, track: next, position: 0, sampledAt: 3)))
        XCTAssertTrue(recovery.hasNewTrack(.init(status: .playing, track: next, position: 0, sampledAt: 4)))

        let pausedRecovery = TrackChangeRecovery(previous: .init(status: .paused, track: previous, position: 30, sampledAt: 1))
        XCTAssertTrue(pausedRecovery.hasNewTrack(.init(status: .paused, track: next, position: 0, sampledAt: 2)))
    }

    func testDuplicatePreviousIsIgnoredButDistinctTapsStillWork() {
        var gate = PlaybackTransportGate()
        XCTAssertTrue(gate.accepts(.previous, at: 10, mouseReleaseTimestamp: 10))
        XCTAssertFalse(gate.accepts(.previous, at: 10.03, mouseReleaseTimestamp: 10))
        XCTAssertFalse(gate.accepts(.previous, at: 10.10))
        XCTAssertTrue(gate.accepts(.next, at: 10.10, mouseReleaseTimestamp: 10.10))
        XCTAssertFalse(gate.accepts(.previous, at: 10.17, mouseReleaseTimestamp: 10))
        XCTAssertTrue(gate.accepts(.previous, at: 10.18, mouseReleaseTimestamp: 10.18))
    }

    @MainActor
    func testNetEasePreviousDispatchesOnePIDScopedCommand() async throws {
        var runningPID: pid_t?
        let commands = OSAllocatedUnfairLock(initialState: [(NetEaseAccessibility.Command, pid_t)]())
        let bridge = NetEasePlayerBridge(runningPID: { runningPID }, runAccessibilityCommand: { command, pid in
            commands.withLock { $0.append((command, pid)) }
        })
        bridge.start()
        defer { bridge.stop() }

        runningPID = .max
        let task = try XCTUnwrap(bridge.previousTrack())
        await task.value
        let dispatched = commands.withLock { $0 }
        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched.first?.0, .previous)
        XCTAssertEqual(dispatched.first?.1, runningPID)
    }
}
