import CoreFoundation
import Foundation

public struct LyricsFetchOutcome: Sendable {
    public let document: LyricDocument?
    public let candidates: [LyricCandidate]
    public let selectedIndex: Int
    public let fromCache: Bool
    public let errorDescription: String?

    public init(
        document: LyricDocument?,
        candidates: [LyricCandidate],
        selectedIndex: Int = 0,
        fromCache: Bool,
        errorDescription: String? = nil
    ) {
        self.document = document
        self.candidates = candidates
        self.selectedIndex = selectedIndex
        self.fromCache = fromCache
        self.errorDescription = errorDescription
    }
}

public enum LyricsImportError: Error, LocalizedError {
    case unsupportedEncoding

    public var errorDescription: String? {
        switch self {
        case .unsupportedEncoding:
            return "未能读取文件，请确认为 UTF-8、UTF-16 或 GB18030 编码的 LRC 文件。"
        }
    }
}

public actor LyricsService {
    private let session: URLSession
    private let cacheDirectory: URL

    public init(cacheDirectory: URL? = nil, sessionConfiguration: URLSessionConfiguration = .default) {
        let config = sessionConfiguration.copy() as! URLSessionConfiguration
        config.timeoutIntervalForRequest = 6.0
        config.timeoutIntervalForResource = 10.0
        config.httpAdditionalHeaders = [
            "User-Agent": "Melo/1.3.0 (macOS; Spotify Lyrics Companion)"
        ]
        self.session = URLSession(configuration: config)

        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.cacheDirectory = caches
                .appendingPathComponent("LumiLyric", isDirectory: true)
                .appendingPathComponent("lyrics", isDirectory: true)
        }

        try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
    }

    public func fetchLyrics(for track: TrackInfo, bypassCache: Bool = false) async -> LyricsFetchOutcome {
        if track.isDemo {
            let demoDoc = DemoTrackProvider.document(for: track.id)
            let candidate = LyricCandidate(
                id: "demo_\(track.id)",
                source: .demo,
                title: track.title,
                artist: track.artist,
                album: track.album,
                duration: track.duration,
                hasWordTiming: true,
                hasTranslation: true,
                document: demoDoc
            )
            return LyricsFetchOutcome(document: demoDoc, candidates: [candidate], selectedIndex: 0, fromCache: true)
        }

        if !bypassCache, let cached = loadPreferredDocument(for: track) ?? loadCachedDocument(for: track.cacheKey) {
            let cachedCandidate = LyricCandidate(
                id: "cached_\(track.cacheKey)",
                source: cached.source,
                title: track.title,
                artist: track.artist,
                album: track.album,
                duration: track.duration,
                hasWordTiming: cached.hasWordTiming,
                hasTranslation: cached.hasTranslation,
                document: cached
            )
            return LyricsFetchOutcome(
                document: cached,
                candidates: [cachedCandidate],
                selectedIndex: 0,
                fromCache: true
            )
        }

        let neteaseSearch = sharedNetEaseSearch(for: track, refresh: bypassCache)
        async let lrclibSearch = searchLRCLIBCandidates(for: track)

        let (neteaseRes, lrclibRes) = await (neteaseSearch.value, lrclibSearch)
        let hadNetworkError = neteaseRes.hadError && lrclibRes.hadError

        // 1) Rank NetEase raw hits first so we resolve the top 2 NetEase songs (with real yrc/tlyric)
        //    BEFORE competing against LRCLIB's already-populated documents.
        let topNetEaseRaw = Self.rankCandidates(neteaseRes.candidates, for: track, includeDocumentBonuses: false)
        let toResolve = Array(topNetEaseRaw.prefix(2))
        let remainingNetEase = Array(topNetEaseRaw.dropFirst(2))

        var resolvedNetEase: [LyricCandidate] = []
        await withTaskGroup(of: LyricCandidate.self) { group in
            for candidate in toResolve {
                group.addTask { [weak self] in
                    guard let self, let songID = candidate.neteaseSongID else { return candidate }
                    if let doc = await self.fetchNetEaseLyricDocument(songID: songID, track: track) {
                        return LyricCandidate(
                            id: candidate.id,
                            source: .netease,
                            title: candidate.title,
                            artist: candidate.artist,
                            album: candidate.album,
                            duration: candidate.duration,
                            hasWordTiming: doc.hasWordTiming,
                            hasTranslation: doc.hasTranslation,
                            neteaseSongID: songID,
                            document: doc
                        )
                    }
                    return candidate
                }
            }
            for await item in group {
                resolvedNetEase.append(item)
            }
        }

        // 2) Fairly rank ALL candidates together now that both NetEase and LRCLIB carry real documents
        let combined = resolvedNetEase + lrclibRes.candidates + remainingNetEase
        let sorted = Self.rankCandidates(combined, for: track, includeDocumentBonuses: true)

        var selectedIndex = 0
        var selectedDocument: LyricDocument?
        for (idx, candidate) in sorted.enumerated() {
            if let doc = candidate.document, !doc.lines.isEmpty {
                selectedDocument = doc
                selectedIndex = idx
                break
            }
        }

        selectedDocument?.artworkURL = neteaseRes.artworkURL
        if let selectedDocument, !Task.isCancelled {
            saveCachedDocument(selectedDocument, for: bypassCache ? preferredKey(for: track) : track.cacheKey)
        }

        let errorMessage: String?
        if selectedDocument == nil {
            if hadNetworkError {
                errorMessage = "网络连接异常，暂时无法从网易云音乐和 LRCLIB 获取歌词。"
            } else {
                errorMessage = nil
            }
        } else {
            errorMessage = nil
        }

        return LyricsFetchOutcome(
            document: selectedDocument,
            candidates: sorted,
            selectedIndex: selectedIndex,
            fromCache: false,
            errorDescription: errorMessage
        )
    }

    public func searchLyricsManually(title: String, artist: String, for track: TrackInfo) async -> [LyricCandidate] {
        let query = TrackInfo(id: track.id, title: title, artist: artist, album: "", duration: track.duration, source: track.source)
        async let netease = searchNetEaseCandidates(for: query)
        async let lrclib = fetchLRCLIBSearch(for: query, documentTrack: track)
        let (netEaseResults, lrclibResults) = await (netease, lrclib)
        return Self.rankCandidates(netEaseResults.candidates + lrclibResults.candidates, for: query)
    }

    private func preferredKey(for track: TrackInfo, legacyID: String? = nil) -> String {
        let identity = TrackInfo(id: legacyID ?? track.id, title: "", artist: "", album: "", duration: 0, source: track.source)
        return "preferred_\(track.source.rawValue)_\(identity.cacheKey)"
    }

    private func loadPreferredDocument(for track: TrackInfo) -> LyricDocument? {
        let key = preferredKey(for: track)
        if let current = loadCachedDocument(for: key) { return current }
        for legacyID in track.legacyTrackIDs ?? [] {
            if let legacy = loadCachedDocument(for: preferredKey(for: track, legacyID: legacyID)) {
                saveCachedDocument(legacy, for: key)
                return legacy
            }
        }
        return nil
    }

    public func resolveCandidate(_ candidate: LyricCandidate, for track: TrackInfo) async -> LyricDocument? {
        if let doc = candidate.document {
            guard !Task.isCancelled else { return nil }
            saveCachedDocument(doc, for: preferredKey(for: track))
            return doc
        }
        if candidate.source == .netease, let songID = candidate.neteaseSongID {
            if let doc = await fetchNetEaseLyricDocument(songID: songID, track: track) {
                guard !Task.isCancelled else { return nil }
                saveCachedDocument(doc, for: preferredKey(for: track))
                return doc
            }
        }
        return nil
    }

    public func importLocalLRC(from url: URL, for track: TrackInfo) throws -> LyricDocument {
        let data = try Data(contentsOf: url)
        let rawContent = try Self.decodeLyricsData(data)
        let doc = LRCParser.parse(
            mainContent: rawContent,
            translationContent: nil,
            trackKey: track.cacheKey,
            source: .local,
            sourceLabel: "本地导入 · \(url.lastPathComponent)",
            trackDuration: track.duration
        )
        saveCachedDocument(doc, for: preferredKey(for: track))
        return doc
    }

    public nonisolated static func decodeLyricsData(_ data: Data) throws -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let value = String(data: data, encoding: .utf16) else { throw LyricsImportError.unsupportedEncoding }
            return value
        }

        if let encoding = bomlessUTF16Encoding(data), let text = String(data: data, encoding: encoding),
           !text.contains("\0") {
            return text
        }
        if let utf8 = String(data: data, encoding: .utf8), !utf8.contains("\0") { return utf8 }
        let gbEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let gb = String(data: data, encoding: String.Encoding(rawValue: gbEncoding)), !gb.contains("\0") {
            return gb
        }
        throw LyricsImportError.unsupportedEncoding
    }

    private nonisolated static func bomlessUTF16Encoding(_ data: Data) -> String.Encoding? {
        guard data.count >= 4, data.count.isMultiple(of: 2) else { return nil }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> String.Encoding? in
            var littleASCII = 0
            var bigASCII = 0
            let length = min(bytes.count, 4096)
            for index in stride(from: 0, to: length, by: 2) {
                let first = bytes[index]
                let second = bytes[index + 1]
                if second == 0, (first == 10 || first == 13 || (32...126).contains(first)) { littleASCII += 1 }
                if first == 0, (second == 10 || second == 13 || (32...126).contains(second)) { bigASCII += 1 }
                if index + 3 < length {
                    if first == 91, second == 0, bytes[index + 3] == 0,
                       (48...57).contains(bytes[index + 2]) { return .utf16LittleEndian }
                    if first == 0, second == 91, bytes[index + 2] == 0,
                       (48...57).contains(bytes[index + 3]) { return .utf16BigEndian }
                }
            }
            if littleASCII >= 2, littleASCII > bigASCII * 3 { return .utf16LittleEndian }
            if bigASCII >= 2, bigASCII > littleASCII * 3 { return .utf16BigEndian }
            return nil
        }
    }

    public func clearCache() {
        activeSearch?.task.cancel()
        activeSearch = nil
        guard let files = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for file in files {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - Disk Cache

    private func cacheFileURL(for cacheKey: String) -> URL {
        cacheDirectory.appendingPathComponent("\(cacheKey).json")
    }

    private func loadCachedDocument(for cacheKey: String) -> LyricDocument? {
        let url = cacheFileURL(for: cacheKey)
        guard let data = try? Data(contentsOf: url),
              let doc = try? JSONDecoder().decode(LyricDocument.self, from: data),
              !doc.lines.isEmpty else {
            return nil
        }
        return doc
    }

    private func saveCachedDocument(_ document: LyricDocument, for cacheKey: String) {
        let url = cacheFileURL(for: cacheKey)
        guard let data = try? JSONEncoder().encode(document) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Source 1: NetEase Cloud Music

    private struct SourceSearchResult: Sendable {
        let candidates: [LyricCandidate]
        let hadError: Bool
        var artworkURL: URL?
    }

    // Share the active song search with artwork, even when lyrics finish first.
    // Only one song is retained. Manual lyric queries never replace this result.
    private var activeSearch: (track: TrackInfo, task: Task<SourceSearchResult, Never>)?

    private func sharedNetEaseSearch(for track: TrackInfo, refresh: Bool = false) -> Task<SourceSearchResult, Never> {
        if !refresh, let activeSearch, activeSearch.track == track {
            return activeSearch.task
        }
        activeSearch?.task.cancel()
        let task = Task { await searchNetEaseCandidates(for: track) }
        activeSearch = (track, task)
        return task
    }

    func cachedArtworkURL(for track: TrackInfo) -> URL? {
        let url = loadPreferredDocument(for: track)?.artworkURL ?? loadCachedDocument(for: track.cacheKey)?.artworkURL
        return url.flatMap { ArtworkMatch.netEaseURL($0.absoluteString) }
    }

    func netEaseArtworkURL(for track: TrackInfo) async -> URL? {
        guard !Task.isCancelled else { return nil }
        // A winning storefront or the artwork deadline can stop waiting without
        // cancelling the same request that is still supplying lyric candidates.
        let task = sharedNetEaseSearch(for: track)
        let (stream, continuation) = AsyncStream<URL>.makeStream()
        Task {
            if let url = await task.value.artworkURL {
                continuation.yield(url)
            } else if activeSearch?.task == task {
                // Share even a miss with lyrics once, but let the next artwork retry search again.
                activeSearch = nil
            }
            continuation.finish()
        }
        for await url in stream { return url }
        return nil
    }

    private struct NetEaseSearchResponse: Decodable {
        struct ResultBody: Decodable {
            let songs: [Song]?
        }
        struct Song: Decodable {
            struct Artist: Decodable { let name: String? }
            struct Album: Decodable { let name, picUrl: String? }
            let id: Int
            let name: String
            // Cloud search uses abbreviated keys. Legacy web responses omit picUrl.
            let ar, artists: [Artist]?
            let al, album: Album?
            let dt, duration: Double?
        }
        let result: ResultBody?
    }

    private struct NetEaseLyricResponse: Decodable {
        struct LyricBlock: Decodable {
            let lyric: String?
        }
        let lrc: LyricBlock?
        let tlyric: LyricBlock?
        let yrc: LyricBlock?
        let romalrc: LyricBlock?
    }

    private func searchNetEaseCandidates(for track: TrackInfo) async -> SourceSearchResult {
        let cloud = await searchNetEaseCandidates(for: track, path: "/api/cloudsearch/pc")
        guard cloud.candidates.isEmpty, !Task.isCancelled else { return cloud }
        return await searchNetEaseCandidates(for: track, path: "/api/search/get/web")
    }

    private func searchNetEaseCandidates(for track: TrackInfo, path: String) async -> SourceSearchResult {
        let query = "\(ArtworkMatch.searchTitle(track.title)) \(track.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SourceSearchResult(candidates: [], hadError: false) }

        var components = URLComponents(string: "https://music.163.com\(path)")
        components?.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "10")
        ]
        guard let url = components?.url else { return SourceSearchResult(candidates: [], hadError: false) }

        var request = URLRequest(url: url, timeoutInterval: 3)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return SourceSearchResult(candidates: [], hadError: true)
            }
            guard let decoded = try? JSONDecoder().decode(NetEaseSearchResponse.self, from: data),
                  let songs = decoded.result?.songs else {
                return SourceSearchResult(candidates: [], hadError: false)
            }
            let candidates = songs.map { song in
                let artistNames = (song.ar ?? song.artists ?? []).compactMap(\.name).joined(separator: ", ")
                let durSec = (song.dt ?? song.duration ?? 0) / 1000.0
                return LyricCandidate(
                    id: "netease_\(song.id)",
                    source: .netease,
                    title: song.name,
                    artist: artistNames,
                    album: song.al?.name ?? song.album?.name ?? "",
                    duration: durSec,
                    hasWordTiming: false,
                    hasTranslation: false,
                    neteaseSongID: song.id,
                    document: nil
                )
            }
            let covers = zip(songs, candidates).compactMap { song, candidate -> ArtworkMatch? in
                guard let raw = song.al?.picUrl ?? song.album?.picUrl, let url = ArtworkMatch.netEaseURL(raw) else { return nil }
                return ArtworkMatch(title: candidate.title, artist: candidate.artist, album: candidate.album,
                                    url: url, duration: candidate.duration)
            }
            return SourceSearchResult(candidates: candidates, hadError: false,
                                      artworkURL: ArtworkMatch.best(in: covers, for: track))
        } catch {
            return SourceSearchResult(candidates: [], hadError: true)
        }
    }

    private func fetchNetEaseLyricDocument(songID: Int, track: TrackInfo) async -> LyricDocument? {
        var components = URLComponents(string: "https://music.163.com/api/song/lyric")
        components?.queryItems = [
            URLQueryItem(name: "id", value: String(songID)),
            URLQueryItem(name: "lv", value: "1"),
            URLQueryItem(name: "kv", value: "1"),
            URLQueryItem(name: "tv", value: "1"),
            URLQueryItem(name: "yv", value: "1"),
            URLQueryItem(name: "rv", value: "1")
        ]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(NetEaseLyricResponse.self, from: data) else {
            return nil
        }

        let yrcText = decoded.yrc?.lyric?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lrcText = decoded.lrc?.lyric?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tlyricText = decoded.tlyric?.lyric?.trimmingCharacters(in: .whitespacesAndNewlines)

        let primaryContent = !yrcText.isEmpty ? yrcText : lrcText
        guard !primaryContent.isEmpty else { return nil }

        var doc = LRCParser.parse(
            mainContent: primaryContent,
            translationContent: tlyricText,
            romanizationContent: decoded.romalrc?.lyric,
            trackKey: track.cacheKey,
            source: .netease,
            sourceLabel: yrcText.isEmpty ? "网易云音乐" : "网易云音乐（逐字）",
            trackDuration: track.duration
        )

        if doc.lines.isEmpty && !lrcText.isEmpty && primaryContent == yrcText {
            doc = LRCParser.parse(
                mainContent: lrcText,
                translationContent: tlyricText,
                romanizationContent: decoded.romalrc?.lyric,
                trackKey: track.cacheKey,
                source: .netease,
                sourceLabel: "网易云音乐",
                trackDuration: track.duration
            )
        }

        return doc.lines.isEmpty ? nil : doc
    }

    // MARK: - Source 2: LRCLIB

    private struct LRCLIBRecord: Decodable {
        let id: Int?
        let trackName: String?
        let artistName: String?
        let albumName: String?
        let duration: Double?
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    private func searchLRCLIBCandidates(for track: TrackInfo) async -> SourceSearchResult {
        async let exactRes = fetchLRCLIBExact(for: track)
        async let searchRes = fetchLRCLIBSearch(for: track)

        let (exact, search) = await (exactRes, searchRes)
        var candidates: [LyricCandidate] = []
        if let exactCandidate = exact.candidate {
            candidates.append(exactCandidate)
        }
        for c in search.candidates where !candidates.contains(where: { $0.id == c.id }) {
            candidates.append(c)
        }
        return SourceSearchResult(candidates: candidates, hadError: exact.hadError && search.hadError)
    }

    private func fetchLRCLIBExact(for track: TrackInfo) async -> (candidate: LyricCandidate?, hadError: Bool) {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var items = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist)
        ]
        if !track.album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: track.album))
        }
        if track.duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(track.duration.rounded()))))
        }
        components?.queryItems = items
        guard let url = components?.url else { return (nil, false) }

        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else { return (nil, true) }
            if http.statusCode == 404 { return (nil, false) }
            guard (200...299).contains(http.statusCode),
                  let record = try? JSONDecoder().decode(LRCLIBRecord.self, from: data) else {
                return (nil, true)
            }
            return (buildLRCLIBCandidate(from: record, track: track), false)
        } catch {
            return (nil, true)
        }
    }

    private func fetchLRCLIBSearch(for track: TrackInfo, documentTrack: TrackInfo? = nil) async -> SourceSearchResult {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist)
        ]
        guard let url = components?.url else { return SourceSearchResult(candidates: [], hadError: false) }

        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return SourceSearchResult(candidates: [], hadError: true)
            }
            guard let records = try? JSONDecoder().decode([LRCLIBRecord].self, from: data) else {
                return SourceSearchResult(candidates: [], hadError: false)
            }
            let candidates = records.prefix(5).compactMap { buildLRCLIBCandidate(from: $0, track: documentTrack ?? track) }
            return SourceSearchResult(candidates: candidates, hadError: false)
        } catch {
            return SourceSearchResult(candidates: [], hadError: true)
        }
    }

    private func buildLRCLIBCandidate(from record: LRCLIBRecord, track: TrackInfo) -> LyricCandidate? {
        let synced = record.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plain = record.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = !synced.isEmpty ? synced : plain
        guard !raw.isEmpty else { return nil }

        let doc = LRCParser.parse(
            mainContent: raw,
            translationContent: nil,
            trackKey: track.cacheKey,
            source: .lrclib,
            sourceLabel: synced.isEmpty ? "LRCLIB（纯文本）" : "LRCLIB",
            trackDuration: track.duration
        )
        guard !doc.lines.isEmpty else { return nil }

        let idToken = record.id.map(String.init) ?? String(raw.hashValue.magnitude)
        return LyricCandidate(
            id: "lrclib_\(idToken)",
            source: .lrclib,
            title: record.trackName ?? track.title,
            artist: record.artistName ?? track.artist,
            album: record.albumName ?? track.album,
            duration: record.duration ?? track.duration,
            hasWordTiming: doc.hasWordTiming,
            hasTranslation: doc.hasTranslation,
            neteaseSongID: nil,
            document: doc
        )
    }

    // MARK: - Fair Ranking

    public nonisolated static func rankCandidates(
        _ candidates: [LyricCandidate],
        for track: TrackInfo,
        includeDocumentBonuses: Bool = true
    ) -> [LyricCandidate] {
        let targetTitle = normalizeText(track.title)
        let targetArtist = normalizeText(track.artist)

        func score(_ c: LyricCandidate) -> Double {
            var s: Double = 0
            let cTitle = normalizeText(c.title)
            let cArtist = normalizeText(c.artist)

            if cTitle == targetTitle { s += 45 }
            else if !targetTitle.isEmpty && (cTitle.contains(targetTitle) || targetTitle.contains(cTitle)) { s += 28 }

            if !targetArtist.isEmpty {
                if cArtist == targetArtist { s += 35 }
                else if cArtist.contains(targetArtist) || targetArtist.contains(cArtist) { s += 22 }
            }

            if track.duration > 0 && c.duration > 0 {
                let diff = abs(track.duration - c.duration)
                if diff <= 2.0 { s += 26 }
                else if diff <= 5.0 { s += 16 }
                else if diff <= 10.0 { s += 6 }
                else { s -= min(25, diff * 0.6) }
            }

            if c.source == .netease { s += 8 }

            if includeDocumentBonuses {
                if let doc = c.document {
                    if doc.isSynced { s += 24 }
                    else { s -= 15 }
                    if doc.hasWordTiming { s += 16 }
                    if doc.hasTranslation { s += 12 }
                } else {
                    // Unresolved fallback candidates stay below resolved synced documents
                    s -= 8
                }
            }
            return s
        }

        return candidates.sorted { score($0) > score($1) }
    }

    private nonisolated static func normalizeText(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }
}
