import AppKit
import XCTest
@testable import LumiLyricCore

private final class EmptyLyricsFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

final class AppleMusicPlaylistTests: XCTestCase {
    private func raw(_ rows: [[String]]) -> String {
        rows.map { $0.joined(separator: "\u{1f}") }.joined(separator: "\u{1e}")
    }

    func testWindowUsesActualOneBasedScriptWithoutTalkingToMusic() throws {
        for (count, index, expected) in [(500, 310, "285-335"), (500, 2, "1-51"),
                                         (500, 499, "450-500"), (8, 5, "1-8"), (1, 1, "1-1")] {
            let script = """
            set totalCount to \(count)
            set curIdx to \(index)
            \(AppleMusicScript.window)
            return (startIdx as string) & "-" & endIdx
            """
            let output = try SpotifyBridge.executeOSAScript(script).get()
            XCTAssertEqual(output.trimmingCharacters(in: .newlines), expected)
        }
        XCTAssertTrue(AppleMusicScript.playlist.contains("get name of tracks startIdx thru endIdx of pl"))
        XCTAssertFalse(AppleMusicScript.playlist.contains("every track"))
    }

    func testPartialRowsKeepTheirPositionsAndRepeatedOccurrences() throws {
        let list = try XCTUnwrap(SpotifyBridge.parseAppleMusicPlaylist(raw([
            ["Mix", "500", "310", "ABCDEF", "PID1", "55"],
            ["101", "PID1", "Same", "Band", "Album", "123,5", "308", "55"],
            ["", "missing value", "Stream", "", "missing value", "", "309", "0"],
            ["101", "PID1", "Same", "Band", "Album", "123.5", "310", "55"],
            ["bad", "", "", "", "", "", "311", ""],
            ["0", "0000000000000000", "Other", "Band", "", "missing value", "312", "0"]
        ])))
        XCTAssertTrue(list.isLiveQueue)
        XCTAssertEqual(list.totalCount, 500)
        XCTAssertEqual(list.entries.map(\.appleMusicPlaylistIndex), [308, 309, 310, 312])
        XCTAssertEqual(list.currentEntryID, list.entries[2].id)
        XCTAssertNotEqual(list.entries[0].id, list.entries[2].id)
        XCTAssertEqual(list.entries.first?.duration, 123.5)
        XCTAssertEqual(list.entries[1].album, "")
        XCTAssertEqual(list.entries[1].duration, 0)
        XCTAssertNil(list.entries[1].appleMusicPersistentID)
        XCTAssertNil(list.entries[3].appleMusicDatabaseID)
        XCTAssertTrue(list.entries.allSatisfy(\.canDirectSwitch))
    }

    func testSnapshotUsesPersistentIDWithoutAnObjectIDAndDisambiguatesDatabaseID() throws {
        let payload = raw([["playing", "0", "Stream", "Singer", "", "152", "4", "", "false", "off", "FA01", "682"]])
        let song = try XCTUnwrap(SpotifyBridge.parsePlayerState(payload, source: .appleMusic, sampleTime: 0).track)
        XCTAssertEqual(song.id, "appleMusic:pid:FA01")
        let entry = PlaylistEntry(track: song)
        XCTAssertEqual(entry.appleMusicPersistentID, "FA01")
        XCTAssertEqual(entry.appleMusicDatabaseID, "682")
        let script = AppleMusicScript.artwork(song, file: URL(fileURLWithPath: "cover"))
        XCTAssertTrue(script.contains(#"(persistent ID of tr as string) is "FA01""#))
        XCTAssertTrue(script.contains("raw data of artwork 1 of tr"))
        let missing = TrackInfo(id: "appleMusic:Singer-Song", title: "Song", artist: "Singer",
                                album: "", duration: 120, source: .appleMusic)
        XCTAssertFalse(PlaylistEntry(track: missing).canDirectSwitch)
    }

    func testPlayVerifiesPlaylistAndSlotThenUsesPersistentOrDatabaseID() throws {
        let list = try XCTUnwrap(SpotifyBridge.parseAppleMusicPlaylist(raw([
            ["Mix", "500", "12", "AB12", "CD34", "655"],
            ["11", "CD34", "Song", "Band", "", "180", "12", "655"],
            ["", "", "Stream \"A\"", "Artist", "", "", "13", ""],
            ["99", "", "Fallback", "Artist", "", "", "14", "777"]
        ])))
        let byID = AppleMusicScript.play(list.entries[0])
        XCTAssertTrue(byID.contains(#"persistent ID of current playlist as string) is not "AB12""#))
        XCTAssertTrue(byID.contains("track 12 of current playlist"))
        XCTAssertTrue(byID.contains(#"persistent ID of candidateTrack as string) is "CD34""#))
        XCTAssertTrue(byID.contains(#"whose persistent ID is "CD34""#))
        XCTAssertTrue(byID.contains("whose database ID is 655"))
        XCTAssertFalse(byID.contains("library playlist"))
        let byIndex = AppleMusicScript.play(list.entries[1])
        XCTAssertTrue(byIndex.contains("track 13 of current playlist"))
        XCTAssertTrue(byIndex.contains(#"name of candidateTrack is "Stream \"A\"""#))
        XCTAssertFalse(byIndex.contains("whose"))
        let byDB = AppleMusicScript.play(list.entries[2])
        XCTAssertTrue(byDB.contains(#"database ID of candidateTrack as string) is "777""#))
        XCTAssertFalse(byDB.contains("whose id is 99"))
    }

    func testAbsentPlaylistAndMissingTitle() throws {
        for empty in ["", "\n", "Mix", "Mix\u{1f}0\u{1f}0"] {
            XCTAssertNil(SpotifyBridge.parseAppleMusicPlaylist(empty))
        }
        let list = try XCTUnwrap(SpotifyBridge.parseAppleMusicPlaylist(raw([
            ["missing value", "2", "0", "", "B", ""],
            ["1", "A", "A", "", "", "", "1", ""],
            ["2", "B", "B", "", "", "", "2", ""]
        ])))
        XCTAssertEqual(list.title, "当前队列")
        XCTAssertEqual(list.currentEntryID, list.entries.last?.id)
    }

    @MainActor
    func testOpenedTabRefreshesOnSongAndSourceChangesAndExplainsHistoryFallback() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "LumiLyric.PlaylistTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EmptyLyricsFixture.self]
        let loader = ArtworkLoader(native: { _ in nil }, mediaRemote: { _ in nil }, download: { _ in nil }, netEase: { _ in nil })
        let vm = LyricsViewModel(themeStore: ThemeStore(userDefaults: defaults), artworkManager: ArtworkManager(loader: loader),
                                 lyricsService: LyricsService(cacheDirectory: directory, sessionConfiguration: config),
                                 audioDeviceManager: AudioDeviceManager(backend: SimulatedAudioBackend()),
                                 quotesStore: LyricQuotesStore(storageURL: directory.appendingPathComponent("quotes")),
                                 statsStore: temporaryStatsStore())
        defer { vm.stop() }
        let live = SpotifyBridge.parseAppleMusicPlaylist(raw([
            ["Mix", "500", "7", "", "AAA", ""], ["7", "AAA", "First", "Artist", "", "", "7", ""]
        ]))
        var reads = 0
        vm.playlistReader = {
            reads += 1
            return reads == 1 ? live : nil
        }
        func sample(_ source: MusicPlayerSource, _ name: String) {
            let track = TrackInfo(id: "\(source.rawValue):\(name)", title: name, artist: "Artist",
                                  album: "Album", duration: 180, source: source)
            vm.applySpotifySnapshot(.init(status: .paused, track: track, position: 1, sampledAt: 1))
        }
        sample(.appleMusic, "First")
        await Task.yield()
        XCTAssertEqual(reads, 0)
        sample(.spotify, "First")
        vm.setPlaylistVisible(true)
        XCTAssertTrue(vm.playlistState.subtitle?.contains("未开放") == true)
        sample(.appleMusic, "First")
        XCTAssertTrue(vm.playlistState.isLoading)
        XCTAssertTrue(vm.playlistState.entries.isEmpty)
        for _ in 0..<50 where vm.playlistState.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(vm.playlistState, live)
        XCTAssertEqual(vm.currentPlaylistEntryID, live?.entries.first?.id)
        for _ in 0..<10 { sample(.appleMusic, "First") }
        sample(.appleMusic, "Second")
        for _ in 0..<50 where vm.playlistState.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(reads, 2)
        XCTAssertFalse(vm.playlistState.isLiveQueue)
        XCTAssertTrue(vm.playlistState.subtitle?.contains("无法读取") == true)
        XCTAssertEqual(vm.playlistState.entries.map(\.title), ["Second", "First"])
        vm.setPlaylistVisible(false)
        sample(.appleMusic, "Third")
        await Task.yield()
        XCTAssertEqual(reads, 2)
    }
}
