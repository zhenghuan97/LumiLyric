import AppKit
import XCTest
import os
@testable import LumiLyricCore

private final class NetEaseCoverFixture: URLProtocol, @unchecked Sendable {
    static let searches = OSAllocatedUnfairLock(initialState: [String]())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let response: String
        var statusCode = 200
        switch url.path {
        case "/search":
            statusCode = url.query?.contains("country=tw") == true ? 429 : 503
            response = #"{"error":"transient"}"#
        case "/api/cloudsearch/pc":
            Self.searches.withLock { $0.append(url.path) }
            if url.query?.contains("Legacy") == true {
                response = #"{"code":503}"#
            } else {
                response = #"""
                {"result":{"songs":[
                  {"id":1,"name":"Another","ar":[{"name":"Someone"}],"al":{"name":"Other","picUrl":"http://p1.music.126.net/wrong.jpg"},"dt":120000},
                  {"id":2,"name":"I Don’t Mind","ar":[{"name":"Doja Cat"}],"al":{"name":"GIRLJUNK MIXTAPE","picUrl":"http://p2.music.126.net/cover.jpg?param=80y80"},"dt":162200}
                ]}}
                """#
            }
        case "/api/search/get/web":
            Self.searches.withLock { $0.append(url.path) }
            response = #"""
            {"result":{"songs":[
              {"id":3,"name":"Legacy","artists":[{"name":"Artist"}],"album":{"name":"Old album","picId":123456789},"duration":178000}
            ]}}
            """#
        case "/api/song/lyric":
            response = #"{"lrc":{"lyric":"[00:01.00]Fixture"}}"#
        default:
            response = url.path == "/api/search" ? "[]" : "{}"
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class AppleMusicArtworkTests: XCTestCase {
    let song = TrackInfo(id: "appleMusic:42", title: "i don't mind", artist: "Doja Cat",
                                 album: "GIRLJUNK MIXTAPE", duration: 162, source: .appleMusic)

    func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func imageData(_ type: NSBitmapImageRep.FileType = .png, green: Bool = false) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 600, height: 600, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: green ? 0.1 : 0.9, green: green ? 0.85 : 0.1, blue: 0.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(ctx.makeImage()))
        return try XCTUnwrap(rep.representation(using: type, properties: [:]))
    }

    func testNativeFormatsBypassBothSearchAndMediaRemote() async throws {
        for format in [NSBitmapImageRep.FileType.jpeg, .png, .tiff] {
            let data = try imageData(format)
            let loader = ArtworkLoader(native: { _ in XCTAssertFalse(Thread.isMainThread); return data }, mediaRemote: { _ in XCTFail(); return nil },
                                       download: { _ in XCTFail(); return nil }, netEase: { _ in XCTFail(); return nil })
            let result = await loader.load(song)
            XCTAssertEqual(result?.image.width, 600)
            XCTAssertNotEqual(result?.palette, .default)
        }
    }

    func testMediaRemoteRequiresMusicAndMatchingMetadata() async throws {
        let data = try imageData()
        var item = ["bundle": "com.apple.Music", "title": song.title, "artist": song.artist,
                    "album": song.album, "artwork": data.base64EncodedString()]
        let valid = try JSONEncoder().encode(item)
        item["bundle"] = "com.spotify.client"
        XCTAssertNil(ArtworkLoader.mediaRemoteData(try JSONEncoder().encode(item), for: song))
        item["bundle"] = "com.apple.Music"
        item["title"] = "Previous song"
        XCTAssertNil(ArtworkLoader.mediaRemoteData(try JSONEncoder().encode(item), for: song))
        let loader = ArtworkLoader(native: { _ in Data() }, mediaRemote: { ArtworkLoader.mediaRemoteData(valid, for: $0) },
                                   download: { _ in XCTFail(); return nil }, netEase: { _ in XCTFail(); return nil })
        let result = await loader.load(song)
        XCTAssertEqual(result?.image.height, 600)
    }

    func testInvalidNativeThenRegionalSearchPrefersMatchingAlbumAndUpgradesArtwork() async throws {
        let data = try imageData(.jpeg)
        let requests = OSAllocatedUnfairLock(initialState: [URL]())
        let results = #"""
        {"results":[
         {"trackName":"i don't mind","artistName":"Wrong artist","collectionName":"GIRLJUNK MIXTAPE","artworkUrl100":"https://is1.mzstatic.com/1/100x100bb.jpg"},
         {"trackName":"I Don’t Mind","artistName":"Doja Cat","collectionName":"Compilation","artworkUrl100":"https://is1.mzstatic.com/2/100x100bb.jpg"},
         {"trackName":"I Don’t Mind","artistName":"Doja Cat","collectionName":"GirlJunk Mixtape","artworkUrl100":"https://is1.mzstatic.com/3/100x100bb.jpg"}
        ]}
        """#
        let loader = ArtworkLoader(native: { _ in Data("missing value".utf8) }, mediaRemote: { _ in nil },
                                   download: { url in
            requests.withLock { $0.append(url) }
            if url.host != "itunes.apple.com" { return data }
            guard url.query?.contains("country=hk") == true else { return Data(#"{"results":[]}"#.utf8) }
            for _ in 0..<100 where requests.withLock({ $0.count }) < 4 {
                try? await Task.sleep(for: .milliseconds(2))
            }
            return Data(results.utf8)
        }, netEase: { _ in nil })
        let result = await loader.load(song)
        let urls = requests.withLock { $0 }
        let queries = urls.compactMap(\.query)
        XCTAssertEqual(Set(queries.map { String($0.suffix(10)) }), ["country=us", "country=jp", "country=tw", "country=hk"])
        XCTAssertTrue(queries.allSatisfy { $0.contains("media=music&entity=song&limit=25") })
        XCTAssertEqual(urls.filter { $0.host == "is1.mzstatic.com" }.map(\.path), ["/3/600x600bb.jpg"])
        XCTAssertEqual(result?.image.width, 600)
        let color = try XCTUnwrap(result?.palette.primary)
        XCTAssertGreaterThan(color.red, color.green)
    }

    func testExactArtistAndAlbumCanRecoverAnOmittedSongButUnrelatedResultsCannot() throws {
        let cover = try XCTUnwrap(URL(string: "https://is1.mzstatic.com/album.jpg"))
        let neighbor = ArtworkMatch(title: "day dream", artist: song.artist, album: song.album, url: cover)
        XCTAssertEqual(ArtworkMatch.best(in: [neighbor], for: song), cover)
        let unrelated = ArtworkMatch(title: "unrelated", artist: song.artist, album: "", url: cover)
        let otherArtist = ArtworkMatch(title: song.title, artist: "Different", album: song.album, url: cover)
        XCTAssertNil(ArtworkMatch.best(in: [unrelated, otherArtist], for: song))
        XCTAssertNil(ArtworkMatch.netEaseURL("http://example.org/image"))
    }

    func testCloudSearchSharesLyricsRequestAndPersistsValidatedCoverForEverySource() async throws {
        for source in MusicPlayerSource.allCases {
            var track = song
            track.source = source
            let directory = temporaryDirectory()
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [NetEaseCoverFixture.self]
            config.timeoutIntervalForRequest = 21
            config.httpAdditionalHeaders = ["X-Sentinel": "preserved"]
            NetEaseCoverFixture.searches.withLock { $0 = [] }
            let service = LyricsService(cacheDirectory: directory, sessionConfiguration: config)
            XCTAssertEqual(config.timeoutIntervalForRequest, 21)
            XCTAssertEqual(config.httpAdditionalHeaders?["X-Sentinel"] as? String, "preserved")
            let outcome = await service.fetchLyrics(for: track)
            let candidate = try XCTUnwrap(outcome.candidates.first)
            XCTAssertEqual(candidate.title, "I Don’t Mind")
            XCTAssertEqual(candidate.artist, song.artist)
            XCTAssertEqual(candidate.album, song.album)
            XCTAssertEqual(candidate.duration, 162.2)
            let expected = "https://p2.music.126.net/cover.jpg?param=600y600"
            let url = await service.netEaseArtworkURL(for: track)
            XCTAssertEqual(url?.absoluteString, expected)
            let restarted = LyricsService(cacheDirectory: directory, sessionConfiguration: config)
            let cached = await restarted.fetchLyrics(for: track)
            XCTAssertTrue(cached.fromCache)
            XCTAssertEqual(cached.document?.artworkURL?.absoluteString, expected)
            let data = try imageData()
            var loader = ArtworkLoader(lyricsService: restarted)
            loader.native = { _ in nil }
            loader.mediaRemote = { _ in nil }
            loader.download = { url in
                XCTAssertEqual(url.absoluteString, expected)
                return data
            }
            let result = await loader.load(track)
            XCTAssertEqual(result?.image.height, 600)
            XCTAssertEqual(NetEaseCoverFixture.searches.withLock { $0 }, ["/api/cloudsearch/pc"])
        }
    }

    func testLegacySearchWithOnlyPicIDStillReturnsLyricsButNoInventedCover() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NetEaseCoverFixture.self]
        NetEaseCoverFixture.searches.withLock { $0 = [] }
        let service = LyricsService(cacheDirectory: temporaryDirectory(), sessionConfiguration: config)
        let track = TrackInfo(id: "old", title: "Legacy", artist: "Artist", album: "Old album", duration: 178)
        let outcome = await service.fetchLyrics(for: track)
        let hit = try XCTUnwrap(outcome.candidates.first)
        XCTAssertEqual(hit.artist, "Artist")
        XCTAssertEqual(hit.album, "Old album")
        XCTAssertEqual(hit.duration, 178)
        XCTAssertNotNil(outcome.document)
        XCTAssertNil(outcome.document?.artworkURL)
        let first = await service.netEaseArtworkURL(for: track)
        XCTAssertNil(first)
        let paths = ["/api/cloudsearch/pc", "/api/search/get/web"]
        XCTAssertEqual(NetEaseCoverFixture.searches.withLock { $0 }, paths)
        let retry = await service.netEaseArtworkURL(for: track)
        XCTAssertNil(retry)
        XCTAssertEqual(NetEaseCoverFixture.searches.withLock { $0 }, paths + paths)
    }

    func testNetEaseCDNAllowlistAndImageSize() {
        for url in ["file://p1.music.126.net/image", "https://untrusted.music.126.net.invalid/a",
                    "http://music.126.net.evil.com/a", "https://@p2.music.126.net/a",
                    "https://p1.music.126.net:8000/a", "https://fakemusic.163.com/a"] {
            XCTAssertNil(ArtworkMatch.netEaseURL(url))
        }
        let upgraded = ArtworkMatch.netEaseURL("http://p1.music.163.com/a?x=1&param=50y50&param=80y80")
        XCTAssertEqual(upgraded?.absoluteString, "https://p1.music.163.com/a?x=1&param=600y600")
    }

    @MainActor
    func testTrackAndAlbumCoalesceInFlightAndAfterCacheHit() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let data = try imageData()
        let manager = ArtworkManager(loader: ArtworkLoader(native: { _ in nil }, mediaRemote: { _ in nil },
            download: { url in
                if url.host != "itunes.apple.com" {
                    calls.withLock { $0 += 1 }
                    return data
                }
                return Data(#"{"results":[{"trackName":"i don't mind","artistName":"Doja Cat","collectionName":"GIRLJUNK MIXTAPE","artworkUrl100":"https://is1.mzstatic.com/100x100bb.jpg"}]}"#.utf8)
            }, netEase: { _ in nil }), disk: ArtworkDiskCache(directory: temporaryDirectory()))
        let neighbor = TrackInfo(id: "appleMusic:43", title: "did i lie", artist: song.artist, album: song.album,
                                 duration: 171, source: .appleMusic)
        manager.loadArtwork(for: song)
        manager.loadArtwork(for: song)
        manager.loadArtwork(for: neighbor)
        for _ in 0..<100 where manager.currentImage == nil { try await Task.sleep(for: .milliseconds(10)) }
        let rendered = try XCTUnwrap(manager.currentImage)
        XCTAssertNotEqual(manager.palette, .default)
        manager.loadArtwork(for: nil)
        manager.loadArtwork(for: song)
        XCTAssertTrue(manager.currentImage === rendered)
        XCTAssertEqual(calls.withLock { $0 }, 1)
    }

    @MainActor
    func testStaleDownloadCannotOverwriteNextTrackOrItsPalette() async throws {
        let started = OSAllocatedUnfairLock(initialState: false)
        let finished = OSAllocatedUnfairLock(initialState: false)
        let red = try imageData(), green = try imageData(green: true)
        let manager = ArtworkManager(loader: ArtworkLoader(native: { $0.title == "New" ? green : nil },
            mediaRemote: { _ in nil }, download: { _ in
                started.withLock { $0 = true }
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) { continuation.resume() }
                }
                finished.withLock { $0 = true }
                return red
            }, netEase: { _ in nil }), disk: ArtworkDiskCache(directory: temporaryDirectory()))
        let old = TrackInfo(id: "appleMusic:10", title: "Old", artist: "Artist", album: "First", duration: 100,
                            artworkURL: "https://example.org/old.jpg", source: .appleMusic)
        let next = TrackInfo(id: "appleMusic:11", title: "New", artist: "Artist", album: "Second", duration: 120,
                             source: .appleMusic)
        manager.loadArtwork(for: old)
        for _ in 0..<100 where !started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(started.withLock { $0 })
        manager.loadArtwork(for: next)
        for _ in 0..<100 where !finished.withLock({ $0 }) || manager.currentImage == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(finished.withLock { $0 })
        XCTAssertNotNil(manager.currentImage)
        XCTAssertGreaterThan(manager.palette.primary.green, manager.palette.primary.red)
    }

    func testAllPlayersWithoutArtworkCanRaceNetEaseAgainstThrottledStorefronts() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NetEaseCoverFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let data = try imageData()
        for source in MusicPlayerSource.allCases {
            let track = TrackInfo(id: "track", title: "浮夸", artist: "陈奕迅", album: "U87", duration: 284, source: source)
            let requests = OSAllocatedUnfairLock(initialState: [String]())
            let loader = ArtworkLoader(native: { item in
                XCTAssertEqual(item.source, .appleMusic)
                return nil
            }, mediaRemote: { _ in XCTAssertFalse(Thread.isMainThread); return nil }, download: { url in
                if url.host == "itunes.apple.com" {
                    let response = await ArtworkLoader.fetch(url, using: session)
                    XCTAssertNil(response)
                    requests.withLock { $0.append(String(url.query!.suffix(2))) }
                    return response
                }
                return data
            }, netEase: { _ in
                for _ in 0..<100 where requests.withLock({ $0.count }) < 2 {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                return ArtworkMatch.netEaseURL("http://p1.music.126.net/cover.jpg")
            })
            let image = await loader.load(track)
            XCTAssertEqual(image?.image.height, 600)
            XCTAssertEqual(Set(requests.withLock { $0 }), ["tw", "hk"])
        }
    }

    func testSearchBudgetCancelsStalledProviders() async {
        let loader = ArtworkLoader(native: { _ in nil }, mediaRemote: { _ in nil }, download: { _ in
            try? await Task.sleep(for: .seconds(3))
            return nil
        }, netEase: { _ in
            try? await Task.sleep(for: .seconds(3))
            return nil
        }, searchBudget: .milliseconds(40))
        let start = ContinuousClock.now
        let result = await loader.load(song)
        XCTAssertNil(result)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
    }
}
