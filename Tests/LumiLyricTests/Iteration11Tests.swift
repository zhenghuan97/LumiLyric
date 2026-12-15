import CoreFoundation
import Foundation
import XCTest
@testable import LumiLyricCore

private final class RefreshLyricsFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let responseText: String
        switch (url.host, url.path) {
        case ("lrclib.net", "/api/get"):
            responseText = #"{"id":22,"trackName":"Song","artistName":"Artist","syncedLyrics":"[00:01.00]Version B"}"#
        case ("lrclib.net", "/api/search"):
            responseText = "[]"
        default:
            responseText = #"{"result":{"songs":[]}}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(responseText.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class Iteration11Tests: XCTestCase {
    func testOnlyPlayingUsesPeriodicCalibration() {
        XCTAssertEqual(SpotifyBridge.calibrationInterval(for: .playing), 2)
        for state: PlaybackStatus in [.paused, .stopped, .notRunning, .adOrPodcast] {
            XCTAssertNil(SpotifyBridge.calibrationInterval(for: state))
        }
    }

    func testRefreshReplacesPreferredVersionAcrossServiceRestarts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RefreshLyricsFixture.self]
        let service = LyricsService(cacheDirectory: directory, sessionConfiguration: config)
        let track = TrackInfo(id: "appleMusic:22", title: "Song", artist: "Artist",
                              album: "", duration: 100, source: .appleMusic)
        let preferred = LRCParser.parse(mainContent: "[00:01.00]Version A", trackKey: track.cacheKey)
        let candidate = LyricCandidate(id: "old", source: .lrclib, title: "Song",
                                       artist: "Artist", document: preferred)
        let saved = await service.resolveCandidate(candidate, for: track)
        XCTAssertEqual(saved?.lines.first?.text, "Version A")
        let refreshed = await service.fetchLyrics(for: track, bypassCache: true)
        XCTAssertEqual(refreshed.document?.lines.first?.text, "Version B")
        XCTAssertFalse(refreshed.fromCache)
        let newService = LyricsService(cacheDirectory: directory, sessionConfiguration: config)
        let returned = await newService.fetchLyrics(for: track)
        XCTAssertTrue(returned.fromCache)
        XCTAssertEqual(returned.document?.lines.first?.text, "Version B")
    }

    func testDecodesBOMAndBothBOMlessUTF16OrdersUTF8AndGB18030() throws {
        let text = "[00:01.25]星海流光\n[00:03.40]无声闪耀"
        let little = try XCTUnwrap(text.data(using: .utf16LittleEndian))
        let big = try XCTUnwrap(text.data(using: .utf16BigEndian))
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let samples = [
            Data([0xFF, 0xFE]) + little, Data([0xFE, 0xFF]) + big,
            little, big, Data(text.utf8), try XCTUnwrap(text.data(using: gb))
        ]
        for data in samples {
            XCTAssertEqual(try LyricsService.decodeLyricsData(data), text)
        }
    }

    func testPrimaryOffsetIsInheritedUnlessSecondaryDeclaresItsOwn() {
        let inherited = LRCParser.parse(mainContent: "[00:10.00]夜\n[offset:+500]",
                                       translationContent: "[00:10.00]夜晚",
                                       romanizationContent: "[00:10.00]yoru")
        XCTAssertEqual(inherited.lines.first?.startTime, 10.5)
        XCTAssertEqual(inherited.lines.first?.translation, "夜晚")
        XCTAssertEqual(inherited.lines.first?.romanization, "yoru")
        let explicit = LRCParser.parse(mainContent: "[offset:+500]\n[00:10.00]夜",
                                      translationContent: "[00:10.50]夜晚\n[offset:0]",
                                      romanizationContent: "[offset:-500]\n[00:11.00]yoru")
        XCTAssertEqual(explicit.lines.first?.translation, "夜晚")
        XCTAssertEqual(explicit.lines.first?.romanization, "yoru")
        let candidate = LyricCandidate(id: "romaji", source: .netease, title: "Song",
                                       artist: "Artist", document: explicit)
        XCTAssertTrue(candidate.badgeSummary.contains("罗马音"))
    }

    func testNetEaseIdentityIsSharedAndUnambiguous() throws {
        let parts = try XCTUnwrap(NetEaseAccessibility.parseWindowTitle("Song - Artist"))
        XCTAssertEqual(NetEaseSamplingPolicy.trackID(title: parts.0, artist: parts.1),
                       NetEaseSamplingPolicy.trackID(title: " Song ", artist: "ARTIST"))
        XCTAssertNotEqual(NetEaseSamplingPolicy.trackID(title: "B:C", artist: "A"),
                          NetEaseSamplingPolicy.trackID(title: "C", artist: "A:B"))
    }

    @MainActor
    func testNetEaseMigratesKnownLegacyPreferenceAndOffset() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "LumiLyric.iter11." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ThemeStore(userDefaults: defaults)
        let old = TrackInfo(id: "neteaseMusic:456", title: "Song", artist: "Artist",
                            album: "", duration: 100, source: .neteaseMusic)
        var current = TrackInfo(id: NetEaseSamplingPolicy.trackID(title: old.title, artist: old.artist),
                                title: old.title, artist: old.artist, album: "", duration: 100, source: .neteaseMusic)
        current.legacyTrackIDs = [old.id, "neteaseMusic:Artist:Song"]

        store.setOffset(for: old.id, value: 0.75)
        XCTAssertEqual(store.restoreOffset(for: current), 0.75)
        store.resetOffset(for: current)
        XCTAssertEqual(store.restoreOffset(for: current), 0)

        let service = LyricsService(cacheDirectory: directory)
        let doc = LRCParser.parse(mainContent: "[00:01.00]Preferred")
        let candidate = LyricCandidate(id: "original", source: .netease, title: old.title, artist: old.artist, document: doc)
        _ = await service.resolveCandidate(candidate, for: old)
        let restored = await service.fetchLyrics(for: current)
        XCTAssertTrue(restored.fromCache)
        XCTAssertEqual(restored.document, doc)
    }

    func testNetEaseKeepsTrackUntilThirdFailureAndFreezesInBackground() {
        let track = TrackInfo(id: "netease", title: "Song", artist: "Artist", album: "", duration: 100, source: .neteaseMusic)
        let snapshot = SpotifySnapshot(status: .playing, track: track, position: 10, sampledAt: 1)
        for count in [1, 2] {
            XCTAssertEqual(NetEaseSamplingPolicy.afterFailure(count: count, previous: snapshot,
                                                                foreground: true, now: 3), snapshot)
        }
        let background = NetEaseSamplingPolicy.afterFailure(count: 1, previous: snapshot, foreground: false, now: 3)
        XCTAssertEqual(background.status, .paused)
        XCTAssertEqual(background.track, track)
        XCTAssertEqual(background.position, 12)
        let stopped = NetEaseSamplingPolicy.afterFailure(count: 3, previous: snapshot, foreground: true, now: 3)
        XCTAssertEqual(stopped.status, .stopped)
        XCTAssertNil(stopped.track)
    }

    func testAppleMusicFallbackAndArtworkNumericIDs() {
        let sample = ["podcast", "", "Sample", "", "", "42", "2", ""].joined(separator: "\u{001F}")
        let apple = SpotifyBridge.parsePlayerState(sample, source: .appleMusic, sampleTime: 1)
        XCTAssertEqual(apple.status, .adOrPodcast)
        XCTAssertEqual(apple.track?.source, .appleMusic)
        XCTAssertEqual(apple.track?.id, "appleMusic:ad")
        XCTAssertEqual(apple.track?.artist, "Apple Music")
        XCTAssertTrue(SpotifyBridge.isArtworkTrackID(String(UInt64.max)))
        XCTAssertTrue(SpotifyBridge.isArtworkTrackID(String(Int64.min)))
        XCTAssertTrue(SpotifyBridge.isArtworkTrackID("+42"))
        XCTAssertFalse(SpotifyBridge.isArtworkTrackID("1\" & bad"))
    }

    func testScriptAcceptsOutputLargerThanAPipeBuffer() throws {
        let text = String(repeating: "x", count: 80_000)
        let result = SpotifyBridge.executeOSAScript("return \"\(text)\"", timeout: 3)
        XCTAssertEqual(try result.get().trimmingCharacters(in: .newlines), text)
    }
}

