import AppKit
import SwiftUI
import XCTest
@testable import LumiLyricCore

private final class MockTokenStore: MeloSyncTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: MeloSyncCredential?
    private var reads = 0
    var readCount: Int { lock.withLock { reads } }
    func read() -> MeloSyncCredential? { lock.withLock { reads += 1; return token } }
    func save(_ value: MeloSyncCredential) { lock.withLock { token = value } }
    func delete() { lock.withLock { token = nil } }
}

private final class SyncHTTP: URLProtocol {
    struct Request {
        let method: String
        let url: URL
        let authorized: Bool
        let contentType: String?
        let events: [[String: Any]]
    }

    final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var codes: [Int] = []
        private var receipts: [String] = []
        private var received: [Request] = []
        var requests: [Request] { lock.withLock { received } }
        func respond(_ codes: [Int]) { lock.withLock { self.codes = codes } }
        func reply(_ receipts: [String]) { lock.withLock { self.receipts = receipts } }
        func receipt() -> String? { lock.withLock { receipts.isEmpty ? nil : receipts.removeFirst() } }
        func accept(_ request: Request) -> Int {
            lock.withLock {
                received.append(request)
                return codes.isEmpty ? 200 : codes.removeFirst()
            }
        }
        func reset() { lock.withLock { received = []; codes = []; receipts = [] } }
    }

    static let server = Server()
    static let token = "ms_" + UUID().uuidString
    static let summary = #"""
    {
      "todaySeconds":4800,"yesterdaySeconds":3300,"todayTrackCount":24,
      "rangeTotalSeconds":31500,"rangeTrackCount":157,"rangeDailyAverageSeconds":4500,
      "distinctTrackCount":82,"currentStreakDays":7,"longestStreakDays":16,
      "rangeStartDayKey":"2026-12-09","rangeDayCount":7,"hasEarlierHistory":false,
      "dailySeries":[
        {"dayKey":"2026-12-09","date":"2026-12-09T00:00:00+08:00","weekdayLabel":"周三","shortDateLabel":"12/9","totalSeconds":3600,"trackPlayCount":18,"secondsBySource":{"appleMusic":3600},"topSong":"海岸线"},
        {"dayKey":"2026-12-10","date":"2026-12-10T00:00:00+08:00","weekdayLabel":"周四","shortDateLabel":"12/10","totalSeconds":5100,"trackPlayCount":25,"secondsBySource":{"spotify":5100},"topSong":"风的来信"},
        {"dayKey":"2026-12-11","date":"2026-12-11T00:00:00+08:00","weekdayLabel":"周五","shortDateLabel":"12/11","totalSeconds":2700,"trackPlayCount":14,"secondsBySource":{"neteaseMusic":2700},"topSong":"夏日光景"},
        {"dayKey":"2026-12-12","date":"2026-12-12T00:00:00+08:00","weekdayLabel":"周六","shortDateLabel":"12/12","totalSeconds":6600,"trackPlayCount":33,"secondsBySource":{"appleMusic":6600},"topSong":"海岸线"},
        {"dayKey":"2026-12-13","date":"2026-12-13T00:00:00+08:00","weekdayLabel":"周日","shortDateLabel":"12/13","totalSeconds":5400,"trackPlayCount":27,"secondsBySource":{"spotify":5400},"topSong":"远山"},
        {"dayKey":"2026-12-14","date":"2026-12-14T00:00:00+08:00","weekdayLabel":"周一","shortDateLabel":"12/14","totalSeconds":3300,"trackPlayCount":16,"secondsBySource":{"neteaseMusic":3300},"topSong":"晴空"},
        {"dayKey":"2026-12-15","date":"2026-12-15T00:00:00+08:00","weekdayLabel":"周二","shortDateLabel":"12/15","totalSeconds":4800,"trackPlayCount":24,"secondsBySource":{"appleMusic":4800},"topSong":"远山"}
      ],
      "hourlyDistribution":[0,0,0,0,0,0,0,0,6000,0,0,0,4500,0,0,0,0,0,12000,0,0,9000,0,0],
      "peakHour":18,"peakHourRangeLabel":"傍晚漫步（18:00–20:00）",
      "sourceBreakdown":[{"source":"appleMusic","seconds":15000,"ratio":0.47619},{"source":"spotify","seconds":10500,"ratio":0.33333},{"source":"neteaseMusic","seconds":6000,"ratio":0.19048}],
      "deviceBreakdown":[{"name":"家里 Mac","seconds":14400,"ratio":0.45714},{"name":"iPhone","seconds":10800,"ratio":0.34286},{"name":"公司 Mac","seconds":6300,"ratio":0.2}],
      "topArtists":[{"artist":"浅海乐团","seconds":4800,"ratio":0.15238},{"artist":"云朵与树","seconds":4200,"ratio":0.13333},{"artist":"夏白","seconds":3300,"ratio":0.10476},{"artist":"陆遥","seconds":2400,"ratio":0.07619},{"artist":"午夜车站","seconds":1800,"ratio":0.05714}],
      "topTracks":[
        {"trackKey":"a","title":"海岸线","artist":"浅海乐团","album":"听海","artworkUrl":"","source":"appleMusic","seconds":2400,"playCount":12},
        {"trackKey":"b","title":"远山","artist":"云朵与树","album":"云","artworkUrl":"","source":"spotify","seconds":1800,"playCount":9},
        {"trackKey":"c","title":"风的来信","artist":"夏白","album":"信","artworkUrl":"","source":"neteaseMusic","seconds":1500,"playCount":7},
        {"trackKey":"d","title":"夏日光景","artist":"陆遥","album":"夏","artworkUrl":"","source":"appleMusic","seconds":1200,"playCount":6},
        {"trackKey":"e","title":"晴空","artist":"午夜车站","album":"晴","artworkUrl":"","source":"spotify","seconds":900,"playCount":4}
      ],
      "previous":{"seconds":24000,"count":120,"distinct":60,"streak":3}
    }
    """#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let events = json?["events"] as? [[String: Any]] ?? []
        let status = Self.server.accept(Request(method: request.httpMethod ?? "", url: url,
            authorized: request.value(forHTTPHeaderField: "Authorization") == "Bearer " + Self.token,
            contentType: request.value(forHTTPHeaderField: "Content-Type"), events: events))
        if status == 0 {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        let body: String
        if status != 200 { body = Self.token } // Never reflect server error bodies into user-facing messages.
        else if let receipt = Self.server.receipt() { body = receipt }
        else if url.path.hasSuffix("/summary") { body = Self.summary }
        else { body = #"{"inserted":\#(events.count),"merged":0,"skipped":0}"# }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class MeloSyncTests: XCTestCase {
    private let config = MeloSyncConfig(isEnabled: true, serverURL: "https://sync.example.invalid",
                                        deviceName: "家里 Mac", deviceId: UUID().uuidString)
    private let keys = MockTokenStore()
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var statsURL: URL { directory.appending(path: ListeningStatsStore.defaultFileName) }
    private var queueURL: URL { directory.appending(path: "melosync-queue.json") }
    private let track = TrackInfo(id: "a", title: "海岸线", artist: "浅海乐团", album: "听海", duration: 220)
    private let start = Date(timeIntervalSince1970: 1_800_000_000.125)

    override func setUpWithError() throws {
        SyncHTTP.server.reset()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func service(debounce: Duration = .seconds(3600), retry: Duration = .seconds(3600)) -> MeloSyncService {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [SyncHTTP.self]
        return MeloSyncService(config: config, statsURL: statsURL, credentials: keys,
                               session: URLSession(configuration: sessionConfig), debounce: debounce, retryDelays: [retry])
    }

    private func play(_ index: Int = 0, seconds: Double = 100, source: MusicPlayerSource = .appleMusic) -> ListeningPlay {
        ListeningPlay(track: track, source: source, start: start.addingTimeInterval(Double(index)), seconds: seconds)
    }

    private func defaults() throws -> UserDefaults {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testConfigurationDefaultsValidationAndStableIdentity() throws {
        let suite = try defaults()
        var value = MeloSyncConfig.load(suite)
        XCTAssertFalse(value.isEnabled)
        XCTAssertNotNil(UUID(uuidString: value.deviceId))
        XCTAssertFalse(value.deviceName.isEmpty)
        for url in ["http://127.0.0.1:3030", "http://localhost:3000", "http://192.168.2.1:4000", config.serverURL] {
            value.serverURL = " \(url)/// "
            XCTAssertNil(value.validationMessage)
            value.save(suite)
            XCTAssertEqual(MeloSyncConfig.load(suite).serverURL, url)
            XCTAssertEqual(MeloSyncConfig.load(suite).deviceId, value.deviceId)
        }
        for url in ["http://example.invalid", "http://192.168.1.1.example.invalid", "https://user:pass@example.invalid",
                    "https://example.invalid/?key=value", "https://example.invalid/#test", "file:///tmp/example"] {
            value.serverURL = url
            XCTAssertNotNil(value.validationMessage)
        }
        value.serverURL = config.serverURL
        value.deviceName = String(repeating: "🎵", count: 33)
        XCTAssertNotNil(value.validationMessage)
    }

    func testDisabledNeverReadsCredentialsOrSends() async throws {
        var disabled = config
        disabled.isEnabled = false
        let worker = service()
        try await worker.configure(disabled)
        await worker.record(play(), finished: true)
        await worker.flush(includingHistory: true)
        await worker.testConnection()
        XCTAssertEqual(keys.readCount, 0)
        XCTAssertTrue(SyncHTTP.server.requests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queueURL.path))
    }

    func testStableIDAndServerSourceNames() throws {
        let first = try XCTUnwrap(MeloSyncEvent(play(), config: config))
        XCTAssertEqual(first.clientEventId.count, 64)
        XCTAssertEqual(first.source, "apple_music")
        XCTAssertEqual(first.playedAt, "2027-01-15T08:00:00.125Z")
        var renamed = config
        renamed.deviceName = "公司 Mac"
        XCTAssertEqual(first.clientEventId, MeloSyncEvent(play(seconds: 200), config: renamed)?.clientEventId)
        XCTAssertNotEqual(first.clientEventId, MeloSyncEvent(play(1), config: config)?.clientEventId)
        XCTAssertNotEqual(first.clientEventId, MeloSyncEvent(play(source: .spotify), config: config)?.clientEventId)
        XCTAssertEqual(MeloSyncEvent(play(source: .neteaseMusic), config: config)?.source, "netease")
        XCTAssertNil(MeloSyncEvent(play(seconds: .nan), config: config))
        XCTAssertEqual(String(repeating: "🎵", count: 513).limitedUTF16(512).utf16.count, 512)
    }

    func testOfflinePersistenceRestartAndPushContract() async throws {
        let first = service()
        try await first.configure(config, token: SyncHTTP.token)
        SyncHTTP.server.respond([0])
        await first.record(play(), finished: true)
        await first.flush()
        let failed = await first.status
        XCTAssertEqual(failed.pending, 1)
        XCTAssertTrue(failed.message.contains("自动重试"))
        let data = try Data(contentsOf: queueURL)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(SyncHTTP.token))
        let second = service()
        try await second.configure(config)
        let restarted = await second.status
        XCTAssertEqual(restarted.pending, 1)
        await second.flush()
        let done = await second.status
        XCTAssertEqual(done.pending, 0)
        XCTAssertNotNil(done.lastSync)
        let request = try XCTUnwrap(SyncHTTP.server.requests.last)
        XCTAssertTrue(request.authorized)
        XCTAssertEqual(request.url.path, "/api/sync/melo/push")
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.contentType, "application/json")
        let item = try XCTUnwrap(request.events.first)
        XCTAssertEqual(item["title"] as? String, track.title)
        XCTAssertEqual(item["artist"] as? String, track.artist)
        XCTAssertEqual(item["album"] as? String, track.album)
        XCTAssertEqual(item["source"] as? String, "apple_music")
        XCTAssertEqual(item["deviceType"] as? String, "mac")
        XCTAssertEqual(item["deviceName"] as? String, config.deviceName)
        XCTAssertEqual(item["deviceId"] as? String, config.deviceId)
        XCTAssertEqual(item["durationSec"] as? Double, track.duration)
        XCTAssertEqual(item["listenedSec"] as? Double, 100)
        XCTAssertEqual(item["playedAt"] as? String, "2027-01-15T08:00:00.125Z")
        XCTAssertEqual(item["clientEventId"] as? String, MeloSyncEvent(play(), config: config)?.clientEventId)
        var disk = MeloSyncStorage(statsURL: statsURL, serverURL: config.serverURL)
        try disk.load()
        XCTAssertTrue(disk.queue.pending.isEmpty)
    }

    func testBatchFlushAndIdempotentHistoryLeaveLegacyFileUnchanged() async throws {
        let original = Data(#"{"schemaVersion":1,"days":{"2026-12-08":{"dayKey":"2026-12-08","totalSeconds":120,"trackPlayCount":1}}}"#.utf8)
        try original.write(to: statsURL)
        let worker = service()
        try await worker.configure(config, token: SyncHTTP.token)
        for index in 0...100 { await worker.record(play(index), finished: true) }
        await worker.flush(includingHistory: true)
        await worker.flush(includingHistory: true)
        let requests = SyncHTTP.server.requests
        XCTAssertEqual(requests.map { $0.events.count }, [100, 1, 100, 1])
        let ids = requests.flatMap { $0.events }.compactMap { $0["clientEventId"] as? String }
        XCTAssertEqual(ids.prefix(101), ids.suffix(101))
        XCTAssertEqual(Set(ids).count, 101)
        let status = await worker.status
        XCTAssertTrue(status.message.contains("按天汇总"))
        XCTAssertEqual(try Data(contentsOf: statsURL), original)
    }

    func testDraftRecoveryAndQueueBound() throws {
        var disk = MeloSyncStorage(statsURL: statsURL, serverURL: config.serverURL)
        disk.queue.pending = try (0..<5000).map { try XCTUnwrap(MeloSyncEvent(play($0), config: config)) }
        disk.queue.draft = MeloSyncEvent(play(5000, seconds: 45), config: config)
        try disk.persist()
        var restored = MeloSyncStorage(statsURL: statsURL, serverURL: config.serverURL)
        try restored.load()
        XCTAssertEqual(restored.queue.pending.count, 5000)
        XCTAssertEqual(restored.queue.pending.first, disk.queue.pending[1])
        XCTAssertEqual(restored.queue.pending.last, disk.queue.draft)
        XCTAssertNil(restored.queue.draft)
    }

    func testServerErrorRetriesAndNewPlayWakesOfflineQueue() async throws {
        let worker = service(debounce: .milliseconds(10), retry: .milliseconds(100))
        try await worker.configure(config, token: SyncHTTP.token)
        SyncHTTP.server.respond([503, 0, 200])
        await worker.record(play(), finished: true)
        await worker.flush()
        var status = await worker.status
        XCTAssertEqual(status.pending, 1)
        for _ in 0..<150 where SyncHTTP.server.requests.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        await worker.record(play(1), finished: true)
        for _ in 0..<150 {
            status = await worker.status
            if status.pending == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(status.pending, 0)
        XCTAssertEqual(SyncHTTP.server.requests.map(\.events.count), [1, 1, 2])
    }

    func testRejectsIncompleteReceiptsAndAcceptsSkippedOrMergedEvents() async throws {
        let worker = service()
        try await worker.configure(config, token: SyncHTTP.token)
        await worker.record(play(), finished: true)
        await worker.record(play(1), finished: true)
        SyncHTTP.server.reply(["{}", #"{"inserted":1,"merged":0,"skipped":0}"#,
                               #"{"inserted":0,"merged":1,"skipped":1}"#])
        for _ in 0..<2 {
            await worker.flush()
            let failed = await worker.status
            XCTAssertTrue(failed.failed)
            XCTAssertEqual(failed.pending, 2)
        }
        await worker.flush()
        let done = await worker.status
        XCTAssertEqual(done.pending, 0)
        XCTAssertFalse(done.failed)
    }

    func testFailedBackfillCanResumeAfterRestartWithoutNewPlays() async throws {
        let worker = service()
        try await worker.configure(config, token: SyncHTTP.token)
        await worker.record(play(), finished: true)
        await worker.flush()
        SyncHTTP.server.respond([500])
        await worker.flush(includingHistory: true)
        let failed = await worker.status
        XCTAssertTrue(failed.failed)
        let restarted = service(debounce: .milliseconds(10))
        try await restarted.configure(config)
        for _ in 0..<100 where SyncHTTP.server.requests.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        let ids = SyncHTTP.server.requests.compactMap { $0.events.first?["clientEventId"] as? String }
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(Set(ids).count, 1)
        await restarted.flush()
    }

    func testUnreadableQueueIsPreservedAndTokenDoesNotChange() async throws {
        let data = Data("broken".utf8)
        try data.write(to: queueURL)
        let worker = service()
        do {
            try await worker.configure(config, token: SyncHTTP.token)
            XCTFail("Do not overwrite an unreadable queue")
        } catch { XCTAssertEqual(error as? MeloSyncError, .storage) }
        XCTAssertEqual(try Data(contentsOf: queueURL), data)
        XCTAssertNil(keys.read())
        XCTAssertTrue(SyncHTTP.server.requests.isEmpty)
    }

    func testUnauthorizedStopsEvenAfterRestartUntilTokenReplacement() async throws {
        let worker = service(retry: .milliseconds(10))
        try await worker.configure(config, token: SyncHTTP.token)
        SyncHTTP.server.respond([401])
        await worker.record(play(), finished: true)
        await worker.flush()
        let failed = await worker.status
        XCTAssertTrue(failed.blocked)
        XCTAssertEqual(failed.message, "设备令牌无效或已撤销，请重新粘贴")
        XCTAssertFalse(failed.message.contains(SyncHTTP.token))
        let restarted = service(debounce: .milliseconds(10))
        try await restarted.configure(config)
        await restarted.record(play(1), finished: true)
        await restarted.flush()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(SyncHTTP.server.requests.count, 1)
        try await restarted.configure(config, token: SyncHTTP.token)
        await restarted.flush()
        XCTAssertEqual(SyncHTTP.server.requests.last?.events.count, 2)
        SyncHTTP.server.respond([403])
        await restarted.testConnection()
        await restarted.clearRecords()
        let blocked = await restarted.status
        XCTAssertTrue(blocked.blocked)
    }

    func testCredentialBindingServerIsolationAndDeletion() async throws {
        let worker = service()
        try await worker.configure(config, token: " \(SyncHTTP.token)\n")
        XCTAssertTrue(keys.read()?.token == SyncHTTP.token)
        await worker.record(play(), finished: true)
        var changed = config
        changed.serverURL = "https://second.example.invalid"
        do {
            try await worker.configure(changed)
            XCTFail("Changing servers must require a new credential")
        } catch { XCTAssertEqual(error as? MeloSyncError, .configuration) }
        try await worker.configure(changed, token: SyncHTTP.token)
        await worker.record(play(1), finished: true, server: config.serverURL)
        await worker.flush(includingHistory: true)
        XCTAssertTrue(SyncHTTP.server.requests.allSatisfy { $0.events.isEmpty })
        do {
            try await service().configure(config)
            XCTFail("A Keychain value bound to another server must not be used after restart")
        } catch { XCTAssertEqual(error as? MeloSyncError, .configuration) }
        try await worker.configure(config, token: SyncHTTP.token)
        await worker.flush()
        XCTAssertEqual(SyncHTTP.server.requests.last?.events.count, 1)
        try await worker.deleteToken()
        XCTAssertNil(keys.read())
        let disabled = await worker.status
        XCTAssertFalse(disabled.isConfigured)
    }

    func testReenableRecoversLatestCheckpoint() async throws {
        let worker = service()
        try await worker.configure(config, token: SyncHTTP.token)
        await worker.record(play(seconds: 15), finished: false)
        await worker.record(play(seconds: 45), finished: false)
        var disabled = config
        disabled.isEnabled = false
        try await worker.configure(disabled)
        await worker.record(play(seconds: 55), finished: true)
        try await worker.configure(config)
        await worker.flush()
        XCTAssertEqual(SyncHTTP.server.requests.first?.events.first?["listenedSec"] as? Double, 45)
    }

    func testLegacyAggregatesDoNotGenerateMidnightPlays() async throws {
        let data = Data(#"{"schemaVersion":1,"days":{"2026-12-09":{"dayKey":"2026-12-09","totalSeconds":355,"trackPlayCount":2}}}"#.utf8)
        try data.write(to: statsURL)
        let worker = service()
        try await worker.configure(config, token: SyncHTTP.token)
        await worker.flush(includingHistory: true)
        XCTAssertEqual(SyncHTTP.server.requests.map(\.method), ["GET"])
        let status = await worker.status
        XCTAssertTrue(status.message.contains("仅按天汇总"))
        XCTAssertEqual(try Data(contentsOf: statsURL), data)
    }

    func testAuthenticatedProbeAndSummaryContract() async throws {
        let worker = service()
        try await worker.configure(config, token: SyncHTTP.token)
        await worker.testConnection()
        let probe = await worker.status
        XCTAssertEqual(probe.message, "连接成功，设备令牌有效")
        for range in StatsRange.allCases {
            let result = try await worker.summary(.range(range))
            XCTAssertEqual(result.rangeTrackCount, 157)
            XCTAssertEqual(result.distinctTrackCount, 82)
            XCTAssertEqual(result.rangeTotalSeconds, 31500)
            XCTAssertEqual(result.dailySeries[0].secondsBySource["appleMusic"], 3600)
            XCTAssertEqual(result.dailySeries[0].date, ISO8601DateFormatter().date(from: "2026-12-08T16:00:00Z"))
            XCTAssertEqual(result.deviceBreakdown.map(\.name), ["家里 Mac", "iPhone", "公司 Mac"])
            XCTAssertEqual(result.sourceBreakdown.map(\.source), ["appleMusic", "spotify", "neteaseMusic"])
            XCTAssertEqual(result.topTracks.first?.title, "海岸线")
            XCTAssertEqual(result.topArtists.first?.artist, "浅海乐团")
        }
        let requests = SyncHTTP.server.requests
        XCTAssertTrue(requests.allSatisfy { $0.authorized && $0.method == "GET" && $0.url.path == "/api/sync/melo/summary" })
        XCTAssertEqual(requests.map(\.url.query), ["today", "7d", "30d", "all"].map { "range=\($0)&device=all" })
    }

    @MainActor
    func testTrackerThresholdPauseResumeAndClear() async throws {
        let worker = service()
        let store = ListeningStatsStore(storageURL: statsURL)
        let suite = try defaults()
        let model = MeloSyncModel(store: store, defaults: suite, service: worker)
        let saved = await model.save(config, token: SyncHTTP.token)
        XCTAssertTrue(saved)
        XCTAssertFalse(suite.dictionaryRepresentation().values.contains { String(describing: $0).contains(SyncHTTP.token) })
        let tracker = ListeningSessionTracker(store: store)
        func ingest(_ status: PlaybackStatus, _ second: Double) {
            tracker.ingest(status: status, track: track, now: start.addingTimeInterval(second))
        }
        ingest(.playing, 0)
        ingest(.playing, 10)
        ingest(.stopped, 11)
        await model.waitForStorage()
        var status = await worker.status
        XCTAssertEqual(status.pending, 0)
        ingest(.playing, 20)
        ingest(.playing, 35)
        ingest(.paused, 36)
        await model.waitForStorage()
        status = await worker.status
        XCTAssertEqual(status.pending, 1)
        await worker.flush()
        XCTAssertTrue(SyncHTTP.server.requests.isEmpty)
        ingest(.playing, 80)
        ingest(.playing, 90)
        ingest(.stopped, 91)
        await model.waitForStorage()
        await worker.flush()
        let events = try XCTUnwrap(SyncHTTP.server.requests.last?.events)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?["listenedSec"] as? Double, 25)
        XCTAssertEqual(events.first?["playedAt"] as? String, "2027-01-15T08:00:20.125Z")
        ingest(.playing, 100)
        ingest(.playing, 115)
        XCTAssertTrue(store.clearAll())
        ingest(.stopped, 120)
        await model.waitForStorage()
        status = await worker.status
        XCTAssertEqual(status.pending, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queueURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "melosync-history").path))
    }

    @MainActor
    func testNoUploadOfDemoOrPlayStartedBeforeOptIn() async throws {
        let worker = service()
        let store = ListeningStatsStore(storageURL: statsURL)
        let model = MeloSyncModel(store: store, defaults: try defaults(), service: worker)
        let tracker = ListeningSessionTracker(store: store)
        tracker.ingest(status: .playing, track: track, now: start)
        await model.save(config, token: SyncHTTP.token)
        tracker.ingest(status: .playing, track: track, now: start.addingTimeInterval(15))
        tracker.ingest(status: .stopped, track: nil, now: start.addingTimeInterval(16))
        for index in 2...4 {
            tracker.ingest(status: .playing, track: track, isDemoMode: true,
                           now: start.addingTimeInterval(Double(index * 15)))
        }
        await model.waitForStorage()
        let status = await worker.status
        XCTAssertEqual(status.pending, 0)
        XCTAssertTrue(SyncHTTP.server.requests.isEmpty)
        XCTAssertEqual(store.days.values.first?.trackPlayCount, 1)
    }

    @MainActor
    func testScopeChangesAndPerRangeOfflineFallback() async throws {
        let worker = service()
        try await worker.configure(config, token: SyncHTTP.token)
        let model = MeloSyncStatsModel()
        await model.refresh(from: worker)
        XCTAssertEqual(model.scope, .local)
        XCTAssertTrue(SyncHTTP.server.requests.isEmpty)
        model.scope = .all
        await model.refresh(from: worker)
        let date = try XCTUnwrap(model.snapshot?.date)
        SyncHTTP.server.respond([0, 503])
        await model.refresh(from: worker)
        XCTAssertEqual(model.snapshot?.date, date)
        XCTAssertTrue(model.error?.contains("上次") == true)
        model.period = .today
        await model.refresh(from: worker)
        XCTAssertNil(model.snapshot)
        XCTAssertTrue(model.error?.contains("切回本机") == true)
        model.scope = .local
        await model.refresh(from: worker)
        XCTAssertNil(model.error)
        XCTAssertFalse(model.loading)
        XCTAssertEqual(SyncHTTP.server.requests.count, 3)
    }
}

extension MeloSyncTests {
    /// Set MELO_SYNC_PREVIEW_DIR to export the two actual panes with fictional server data.
    @MainActor
    func testOpaqueOffscreenPanes() async throws {
        _ = NSApplication.shared
        let store = ListeningStatsStore(storageURL: statsURL)
        let worker = service()
        let settings = MeloSyncModel(store: store, defaults: try defaults(), service: worker)
        let saved = await settings.save(config, token: SyncHTTP.token)
        XCTAssertTrue(saved)
        await worker.record(play(), finished: true)
        await worker.flush(includingHistory: true)
        let model = MeloSyncStatsModel()
        model.scope = .all
        await model.refresh(from: worker)
        XCTAssertNotNil(model.snapshot)

        let dashboard = VStack(spacing: 0) {
            MeloSyncStatsHeader(model: model) {}
            MeloSyncDashboard(model: model)
        }
        .background(Color(red: 0.105, green: 0.105, blue: 0.12))
        .environment(\.colorScheme, .dark).environment(\.locale, Locale(identifier: "zh-Hans"))
        for width in [480, 800] {
            let page = dashboard.frame(width: CGFloat(width)).fixedSize(horizontal: false, vertical: true)
            let stats = try XCTUnwrap(LyricShareCardExporter.opaquePNG(page))
            try verify(stats, width: width, name: width == 800 ? "stats-all-devices" : nil)
        }

        // NSHostingView also renders the AppKit controls used by the native grouped Form.
        // The temporary window never orders in or changes the user's desktop.
        let size = CGSize(width: 620, height: 570)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        let form = MeloSyncSettings(model: settings)
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .dark).environment(\.locale, Locale(identifier: "zh-Hans"))
        let host = NSHostingView(rootView: form)
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let width = Int(size.width) * 2, height = Int(size.height) * 2
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width,
            pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(try XCTUnwrap(bitmap.cgImage), in: CGRect(x: 0, y: 0, width: width, height: height))
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try verify(png, width: Int(size.width), name: "settings-sync")
    }

    private func verify(_ data: Data, width: Int, name: String?) throws {
        let image = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(image.pixelsWide, width * 2)
        XCTAssertGreaterThan(image.pixelsHigh, 1000)
        XCTAssertFalse(image.hasAlpha)
        if let name, let path = ProcessInfo.processInfo.environment["MELO_SYNC_PREVIEW_DIR"] {
            try data.write(to: URL(fileURLWithPath: path).appending(path: "melo-v130-\(name).png"), options: .atomic)
        }
    }
}
