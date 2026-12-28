import AppKit
import XCTest
import os
@testable import LumiLyricCore

private final class NetEaseCoverFixture: URLProtocol, @unchecked Sendable {
    static let searches = OSAllocatedUnfairLock(initialState: 0)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let response: String
        if url.path == "/api/search/get/web" {
            Self.searches.withLock { $0 += 1 }
            response = #"""
            {"result":{"songs":[
              {"id":1,"name":"Another","artists":[{"name":"Someone"}],"album":{"name":"Other","picUrl":"http://p1.music.126.net/wrong.jpg"}},
              {"id":2,"name":"I Don’t Mind","artists":[{"name":"Doja Cat"}],"album":{"name":"GIRLJUNK MIXTAPE","picUrl":"http://p2.music.126.net/cover.jpg?param=80y80"}}
            ]}}
            """#
        } else {
            response = url.path == "/api/search" ? "[]" : "{}"
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class AppleMusicArtworkTests: XCTestCase {
    private let song = TrackInfo(id: "appleMusic:42", title: "i don't mind", artist: "Doja Cat",
                                 album: "GIRLJUNK MIXTAPE", duration: 162, source: .appleMusic)

    private func imageData(_ type: NSBitmapImageRep.FileType = .png, green: Bool = false) throws -> Data {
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
            let loader = ArtworkLoader(native: { _ in data }, mediaRemote: { _ in XCTFail(); return nil },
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
            return Data((url.query?.contains("country=cn") == true ? #"{"results":[]}"# : results).utf8)
        }, netEase: { _ in XCTFail(); return nil })
        let result = await loader.load(song)
        let urls = requests.withLock { $0 }
        XCTAssertEqual(urls.compactMap(\.query).map { String($0.suffix(10)) }, ["country=cn", "country=us"])
        XCTAssertTrue(urls.first?.query?.contains("media=music&entity=song&limit=5") == true)
        XCTAssertEqual(urls.last?.path, "/3/600x600bb.jpg")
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

    func testNetEaseReusesLyricsSearchAfterBothRegionsFail() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NetEaseCoverFixture.self]
        NetEaseCoverFixture.searches.withLock { $0 = 0 }
        let service = LyricsService(cacheDirectory: directory, sessionConfiguration: config)
        _ = await service.fetchLyrics(for: song)
        let data = try imageData()
        let loader = ArtworkLoader(native: { _ in nil }, mediaRemote: { _ in nil }, download: { url in
            if url.host == "itunes.apple.com" { return nil }
            XCTAssertEqual(url.absoluteString, "https://p2.music.126.net/cover.jpg?param=600y600")
            return data
        }, netEase: { await service.netEaseArtworkURL(for: $0) })
        let result = await loader.load(song)
        XCTAssertEqual(result?.image.height, 600)
        XCTAssertEqual(NetEaseCoverFixture.searches.withLock { $0 }, 1)
    }

    @MainActor
    func testTrackAndAlbumCoalesceInFlightAndAfterCacheHit() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let data = try imageData()
        let manager = ArtworkManager(loader: ArtworkLoader(native: { _ in nil }, mediaRemote: { _ in nil },
            download: { url in
                if url.host != "itunes.apple.com" { return data }
                calls.withLock { $0 += 1 }
                return Data(#"{"results":[{"trackName":"i don't mind","artistName":"Doja Cat","collectionName":"GIRLJUNK MIXTAPE","artworkUrl100":"https://is1.mzstatic.com/100x100bb.jpg"}]}"#.utf8)
            }, netEase: { _ in XCTFail(); return nil }))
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
            }, netEase: { _ in XCTFail(); return nil }))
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
}
