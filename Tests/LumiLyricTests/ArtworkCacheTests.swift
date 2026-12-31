import AppKit
import XCTest
import os
@testable import LumiLyricCore

extension AppleMusicArtworkTests {
    func testDiskCachePersistsAndEvictsLeastRecentlyReadFiles() async throws {
        let dir = temporaryDirectory()
        let red = try imageData(), green = try imageData(green: true)
        let disk = ArtworkDiskCache(directory: dir, maxCount: 2)
        await disk.store(red, for: "a")
        await disk.store(green, for: "b")
        try await Task.sleep(for: .milliseconds(5))
        let hit = await disk.read("a")
        XCTAssertEqual(hit?.data, red)
        try await Task.sleep(for: .milliseconds(5))
        await disk.store(green, for: "c")
        let restarted = ArtworkDiskCache(directory: dir)
        let a = await restarted.read("a"), b = await restarted.read("b"), c = await restarted.read("c")
        XCTAssertEqual(a?.data, red)
        XCTAssertNil(b)
        XCTAssertEqual(c?.data, green)
    }

    func testDiskByteLimitAndCorruptEntryRecovery() async throws {
        let dir = temporaryDirectory()
        let data = try imageData()
        let disk = ArtworkDiskCache(directory: dir, maxBytes: data.count)
        await disk.store(data, for: "a")
        try await Task.sleep(for: .milliseconds(5))
        await disk.store(data, for: "b")
        let a = await disk.read("a"), b = await disk.read("b")
        XCTAssertNil(a)
        XCTAssertNotNil(b)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        try Data("not an image".utf8).write(to: XCTUnwrap(files.first))
        let corrupt = await disk.read("b")
        XCTAssertNil(corrupt)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @MainActor
    private func rendered(_ track: TrackInfo, by manager: ArtworkManager) async throws -> NSImage {
        manager.loadArtwork(for: track)
        for _ in 0..<200 where manager.currentImage == nil { try await Task.sleep(for: .milliseconds(5)) }
        return try XCTUnwrap(manager.currentImage)
    }

    @MainActor
    func testMemoryHitsPromoteEntriesAndDiskPreventsRepeatNetworkLookup() async throws {
        let data = try imageData()
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let dir = temporaryDirectory()
        let loader = ArtworkLoader(native: { item in
            calls.withLock { $0.append(item.title) }
            return data
        }, mediaRemote: { _ in nil }, download: { _ in XCTFail(); return nil }, netEase: { _ in XCTFail(); return nil })
        let manager = ArtworkManager(loader: loader, disk: ArtworkDiskCache(directory: dir), memoryLimit: 2)
        let b = TrackInfo(id: "b", title: "B", artist: "Artist", album: "", duration: 100, source: .appleMusic)
        let c = TrackInfo(id: "c", title: "C", artist: "Artist", album: "", duration: 100, source: .appleMusic)
        let first = try await rendered(song, by: manager)
        _ = try await rendered(b, by: manager)
        manager.loadArtwork(for: song)
        XCTAssertTrue(manager.currentImage === first)
        _ = try await rendered(c, by: manager)
        manager.loadArtwork(for: song)
        XCTAssertTrue(manager.currentImage === first)
        _ = try await rendered(b, by: manager)
        XCTAssertEqual(calls.withLock { $0 }, [song.title, "B", "C"])
        let restarted = ArtworkManager(loader: loader, disk: ArtworkDiskCache(directory: dir))
        _ = try await rendered(song, by: restarted)
        XCTAssertEqual(restarted.palette, manager.palette)
        XCTAssertEqual(calls.withLock { $0 }, [song.title, "B", "C"])
    }

    func testAppleMusicDiskHitSkipsAllScriptsAndDownloads() async throws {
        let disk = ArtworkDiskCache(directory: temporaryDirectory())
        let data = try imageData()
        await disk.store(data, for: "album")
        let loader = ArtworkLoader(native: { _ in XCTFail("Unexpected Music AppleEvent"); return nil },
                                   mediaRemote: { _ in XCTFail(); return nil },
                                   download: { _ in XCTFail(); return nil },
                                   netEase: { _ in XCTFail(); return nil })
        let hit = await loader.load(song, cache: (disk, "album"))
        XCTAssertEqual(hit?.data, data)
    }

    @MainActor
    func testManagerLoadsURLLessSpotifyAndNetEaseAndClearsOnNilSnapshot() async throws {
        let data = try imageData()
        let disk = ArtworkDiskCache(directory: temporaryDirectory())
        let loader = ArtworkLoader(native: { _ in XCTFail(); return nil }, mediaRemote: { _ in nil },
                                   download: { $0.host == "itunes.apple.com" ? nil : data },
                                   netEase: { _ in ArtworkMatch.netEaseURL("http://p1.music.126.net/a.jpg") })
        let manager = ArtworkManager(loader: loader, disk: disk)
        let viewModel = LyricsViewModel(artworkManager: manager,
                                        lyricsService: LyricsService(cacheDirectory: temporaryDirectory()),
                                        audioDeviceManager: AudioDeviceManager(backend: SimulatedAudioBackend()),
                                        statsStore: temporaryStatsStore())
        defer { viewModel.stop() }
        for source in [MusicPlayerSource.spotify, .neteaseMusic] {
            var track = song
            track.source = source
            _ = try await rendered(track, by: manager)
            XCTAssertNotEqual(manager.palette, .default)
            // No track change in the model itself: even a repeated nil snapshot must clear stale art.
            viewModel.applySpotifySnapshot(.init(status: .stopped, track: nil, position: 0, sampledAt: 1))
            XCTAssertNil(manager.currentImage)
            XCTAssertEqual(manager.palette, .default)
        }
    }

    @MainActor
    func testSameTrackRecoversAfterNativeFailureWithoutAnotherSnapshot() async throws {
        let data = try imageData()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let delays = OSAllocatedUnfairLock(initialState: [Duration]())
        let loader = ArtworkLoader(native: { _ in
            calls.withLock { $0 += 1; return $0 == 3 ? data : nil }
        }, mediaRemote: { _ in nil }, download: { _ in nil }, netEase: { _ in nil }, searchBudget: .milliseconds(10))
        let manager = ArtworkManager(loader: loader, disk: ArtworkDiskCache(directory: temporaryDirectory()),
                                     sleep: { delay in delays.withLock { $0.append(delay) } })
        _ = try await rendered(song, by: manager)
        XCTAssertEqual(calls.withLock { $0 }, 3)
        XCTAssertEqual(delays.withLock { $0 }, [.seconds(2), .seconds(6)])
    }

    @MainActor
    func testRetryBudgetStopsAfterThreeDelaysAndIgnoresCalibration() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let delays = OSAllocatedUnfairLock(initialState: [Duration]())
        let loader = ArtworkLoader(native: { _ in calls.withLock { $0 += 1 }; return nil },
                                   mediaRemote: { _ in nil }, download: { _ in nil }, netEase: { _ in nil },
                                   searchBudget: .milliseconds(10))
        let manager = ArtworkManager(loader: loader, disk: ArtworkDiskCache(directory: temporaryDirectory()),
                                     sleep: { delay in delays.withLock { $0.append(delay) } })
        manager.loadArtwork(for: song)
        for _ in 0..<200 where calls.withLock({ $0 }) < 4 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<10 { manager.loadArtwork(for: song) }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(calls.withLock { $0 }, 4)
        XCTAssertEqual(delays.withLock { $0 }, [.seconds(2), .seconds(6), .seconds(15)])
        XCTAssertNil(manager.currentImage)
    }

    @MainActor
    func testClearingTrackCancelsPendingRetry() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let sleeping = OSAllocatedUnfairLock(initialState: false)
        let loader = ArtworkLoader(native: { _ in calls.withLock { $0 += 1 }; return nil },
                                   mediaRemote: { _ in nil }, download: { _ in nil }, netEase: { _ in nil },
                                   searchBudget: .milliseconds(10))
        let manager = ArtworkManager(loader: loader, disk: ArtworkDiskCache(directory: temporaryDirectory()),
                                     sleep: { _ in
            sleeping.withLock { $0 = true }
            try await Task.sleep(for: .milliseconds(80))
        })
        manager.loadArtwork(for: song)
        for _ in 0..<200 where !sleeping.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(sleeping.withLock { $0 })
        manager.loadArtwork(for: nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(manager.currentImage)
        XCTAssertEqual(calls.withLock { $0 }, 1)
    }

    @MainActor
    func testNextSongOnSameAlbumDoesNotInheritPendingBackoff() async throws {
        let data = try imageData()
        let sleeping = OSAllocatedUnfairLock(initialState: false)
        let loader = ArtworkLoader(native: { $0.id == "next" ? data : nil },
                                   mediaRemote: { _ in nil }, download: { _ in nil }, netEase: { _ in nil },
                                   searchBudget: .milliseconds(10))
        let manager = ArtworkManager(loader: loader, disk: ArtworkDiskCache(directory: temporaryDirectory()),
                                     sleep: { delay in
            sleeping.withLock { $0 = true }
            try await Task.sleep(for: delay)
        })
        manager.loadArtwork(for: song)
        for _ in 0..<200 where !sleeping.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(sleeping.withLock { $0 })
        let next = TrackInfo(id: "next", title: "Other", artist: song.artist, album: song.album,
                             duration: 120, source: .appleMusic)
        _ = try await rendered(next, by: manager)
    }

    @MainActor
    func testSpotifyURLIsCachedAndMissingValueDoesNotBecomeASharedKey() async throws {
        let data = try imageData()
        let invalid = TrackInfo(id: "1", title: "One", artist: "Singer", album: "", duration: 20,
                                artworkURL: "missing value")
        XCTAssertNil(ArtworkMatch.playerURL(for: invalid))
        let track = TrackInfo(id: "2", title: "Two", artist: "Singer", album: "", duration: 20,
                              artworkURL: "https://i.scdn.co/image/test")
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let loader = ArtworkLoader(native: { _ in XCTFail(); return nil }, mediaRemote: { _ in XCTFail(); return nil },
                                   download: { url in
            XCTAssertEqual(url.absoluteString, track.artworkURL)
            calls.withLock { $0 += 1 }
            return data
        }, netEase: { _ in XCTFail(); return nil })
        let dir = temporaryDirectory()
        for _ in 0..<2 {
            let manager = ArtworkManager(loader: loader, disk: ArtworkDiskCache(directory: dir))
            _ = try await rendered(track, by: manager)
        }
        XCTAssertEqual(calls.withLock { $0 }, 1)
    }
}
