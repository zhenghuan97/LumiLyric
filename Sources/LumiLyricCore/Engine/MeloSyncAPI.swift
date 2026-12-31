import CryptoKit
import Foundation

enum MeloSyncError: Error, Equatable {
    case configuration, keychain, unauthorized, unavailable, rejected, invalidResponse, storage, history

    var message: String {
        switch self {
        case .configuration: "请检查服务器地址、本机名称和设备令牌"
        case .keychain: "无法访问钥匙串，请解锁后重试"
        case .unauthorized: "设备令牌无效或已撤销，请重新粘贴"
        case .unavailable: "暂时无法连接服务器，请检查网络或稍后重试"
        case .rejected: "服务器拒绝了请求，请检查地址和服务版本"
        case .invalidResponse: "无法识别服务器响应，请检查 MeloSync 版本"
        case .storage: "无法读写同步队列，请检查磁盘空间和文件权限"
        case .history: "无法读取历史记录，本机统计文件未改动"
        }
    }
}

struct MeloSyncEvent: Codable, Equatable, Sendable {
    let clientEventId: String
    let deviceId: String
    let deviceName: String
    let deviceType: String
    let title: String
    let artist: String
    let album: String
    let source: String
    let playedAt: String
    let durationSec: Double
    let listenedSec: Double

    init?(_ play: ListeningPlay, config: MeloSyncConfig) {
        let track = play.track
        guard !track.isDemo, play.seconds.isFinite, play.seconds >= 0.001,
              (0..<253370764800).contains(play.start.timeIntervalSince1970) else { return nil }
        title = track.title.trimmingCharacters(in: .whitespacesAndNewlines).limitedUTF16(512)
        guard !title.isEmpty else { return nil }
        artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).limitedUTF16(512)
        album = track.album.trimmingCharacters(in: .whitespacesAndNewlines).limitedUTF16(512)
        deviceId = config.deviceId
        deviceName = config.deviceName
        deviceType = "mac"
        switch play.source {
        case .appleMusic: source = "apple_music"
        case .spotify: source = "spotify"
        case .neteaseMusic: source = "netease"
        }
        playedAt = play.start.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        durationSec = track.duration.isFinite && track.duration >= 0.001 ? min(track.duration, 86400) : 0
        listenedSec = min(play.seconds, 86400)
        // Length-prefix each field to keep boundaries unambiguous even for titles containing separators.
        let key = [deviceId, playedAt, source, track.title, track.artist].map { "\($0.utf8.count):\($0)" }.joined()
        clientEventId = Self.digest(key)
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension ListeningStatsPeriod {
    var serverRange: String {
        switch self {
        case .today: "today"
        case .range(.week7): "7d"
        case .range(.days30): "30d"
        case .range(.all): "all"
        }
    }
}

/// Summary responses use Swift source names and may include "other" from cloud imports.
/// Keep these separate from the three players that can actually be controlled on this Mac.
struct MeloSyncSummary: Decodable, Sendable {
    struct Platform: Decodable, Sendable {
        let source: String
        let seconds: Double
        let ratio: Double
    }
    struct Device: Decodable, Sendable {
        let name: String
        let seconds: Double
        let ratio: Double
    }
    struct Artist: Decodable, Sendable {
        let artist: String
        let seconds: Double
        let ratio: Double
    }
    struct Track: Decodable, Sendable {
        let trackKey: String
        let title: String
        let artist: String
        let album: String
        let source: String
        let seconds: Double
        let playCount: Int
    }
    let todaySeconds: Double
    let yesterdaySeconds: Double
    let todayTrackCount: Int
    let rangeTotalSeconds: Double
    let rangeTrackCount: Int
    let rangeDailyAverageSeconds: Double
    let distinctTrackCount: Int
    let currentStreakDays: Int
    let longestStreakDays: Int
    let rangeStartDayKey: String?
    let rangeDayCount: Int
    let dailySeries: [DailyBarPoint]
    let hourlyDistribution: [Double]
    let peakHourRangeLabel: String
    let sourceBreakdown: [Platform]
    let deviceBreakdown: [Device]
    let topArtists: [Artist]
    let topTracks: [Track]

    var chartSummary: ListeningStatsSummary {
        ListeningStatsSummary(todaySeconds: todaySeconds, yesterdaySeconds: yesterdaySeconds,
                              todayTrackCount: todayTrackCount, rangeTotalSeconds: rangeTotalSeconds,
                              rangeDailyAverageSeconds: rangeDailyAverageSeconds, rangeTrackCount: rangeTrackCount,
                              currentStreakDays: currentStreakDays, longestStreakDays: longestStreakDays,
                              rangeStartDayKey: rangeStartDayKey, rangeDayCount: rangeDayCount, dailySeries: dailySeries,
                              hourlyDistribution: hourlyDistribution, peakHourRangeLabel: peakHourRangeLabel)
    }
}

/// Forbid redirects, including 307/308, which could forward private request bodies.
private final class MeloSyncRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct MeloSyncAPI: Sendable {
    private let baseURL: URL
    private let token: String
    private let session: URLSession

    init(config: MeloSyncConfig, token: String, session: URLSession) throws {
        guard config.isEnabled, config.validationMessage == nil, let url = URL(string: config.normalized.serverURL),
              !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw MeloSyncError.configuration
        }
        baseURL = url.appending(path: "api/sync/melo")
        self.token = token
        self.session = session
    }

    func summary(_ period: ListeningStatsPeriod) async throws -> MeloSyncSummary {
        let url = baseURL.appending(path: "summary").appending(queryItems: [
            URLQueryItem(name: "range", value: period.serverRange), URLQueryItem(name: "device", value: "all")
        ])
        return try await send(URLRequest(url: url))
    }

    // 100 entries at the field limits fit comfortably below the 4 MiB / 2,000 entry ceilings.
    static let batchSize = 100
    private struct Batch: Encodable { let events: [MeloSyncEvent] }
    private struct Receipt: Decodable { let inserted, merged, skipped: Int }

    func push(_ events: [MeloSyncEvent]) async throws {
        guard (1...Self.batchSize).contains(events.count) else { throw MeloSyncError.rejected }
        var request = URLRequest(url: baseURL.appending(path: "push"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Batch(events: events))
        let counts: Receipt = try await send(request)
        let values = [counts.inserted, counts.merged, counts.skipped]
        guard values.allSatisfy({ (0...events.count).contains($0) }),
              values.reduce(0, +) == events.count else { throw MeloSyncError.invalidResponse }
    }

    private func send<T: Decodable>(_ input: URLRequest) async throws -> T {
        var request = input
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: MeloSyncRedirectPolicy())
        } catch {
            try Task.checkCancellation()
            throw MeloSyncError.unavailable
        }
        try Task.checkCancellation()
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200:
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let result = try? decoder.decode(T.self, from: data) else { throw MeloSyncError.invalidResponse }
            return result
        case 401, 403: throw MeloSyncError.unauthorized
        case 408, 429, 500...599: throw MeloSyncError.unavailable
        default: throw MeloSyncError.rejected
        }
    }
}
