import Foundation

public enum MusicPlayerSource: String, Codable, CaseIterable, Sendable {
    case spotify, appleMusic, neteaseMusic

    public var displayName: String {
        switch self {
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        case .neteaseMusic: "网易云音乐"
        }
    }

    public var bundleIdentifier: String {
        switch self {
        case .spotify: "com.spotify.client"
        case .appleMusic: "com.apple.Music"
        case .neteaseMusic: "com.netease.163music"
        }
    }
}

public enum PlaybackStatus: String, Codable, Sendable, Equatable {
    case playing
    case paused
    case stopped
    case notRunning
    case adOrPodcast

    public var displayLabel: String {
        switch self {
        case .playing: return "正在播放"
        case .paused: return "已暂停"
        case .stopped: return "已停止"
        case .notRunning: return "播放器未运行"
        case .adOrPodcast: return "播客或广告"
        }
    }
}

public struct TrackInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let duration: Double
    public let artworkURL: String?
    public let isDemo: Bool
    public var source: MusicPlayerSource
    var legacyTrackIDs: [String]?
    var appleMusicPersistentID: String?
    var appleMusicDatabaseID: String?

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, duration, artworkURL, isDemo, source, legacyTrackIDs, appleMusicPersistentID, appleMusicDatabaseID
    }

    public init(
        id: String,
        title: String,
        artist: String,
        album: String,
        duration: Double,
        artworkURL: String? = nil,
        isDemo: Bool = false,
        source: MusicPlayerSource = .spotify
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = max(duration, 0)
        self.artworkURL = artworkURL
        self.isDemo = isDemo
        self.source = source
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: values.decode(String.self, forKey: .id),
            title: values.decode(String.self, forKey: .title),
            artist: values.decode(String.self, forKey: .artist),
            album: values.decode(String.self, forKey: .album),
            duration: values.decode(Double.self, forKey: .duration),
            artworkURL: values.decodeIfPresent(String.self, forKey: .artworkURL),
            isDemo: values.decode(Bool.self, forKey: .isDemo),
            source: values.decodeIfPresent(MusicPlayerSource.self, forKey: .source) ?? .spotify
        )
        legacyTrackIDs = try values.decodeIfPresent([String].self, forKey: .legacyTrackIDs)
        appleMusicPersistentID = try values.decodeIfPresent(String.self, forKey: .appleMusicPersistentID)
        appleMusicDatabaseID = try values.decodeIfPresent(String.self, forKey: .appleMusicDatabaseID)
    }

    public var cacheKey: String {
        let idSuffix = String(format: "%08llx", UInt64(truncatingIfNeeded: Self.fnv1a64(id)))
        let raw = "\(artist.lowercased())_\(title.lowercased())_\(Int(duration.rounded()))"
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let collapsed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if collapsed.isEmpty {
            return "track_\(idSuffix)"
        }
        return "\(String(collapsed.prefix(80)))_\(idSuffix)"
    }

    private static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }

    public var subtitleLine: String {
        if album.isEmpty {
            return artist
        }
        return "\(artist) · \(album)"
    }
}

public struct LyricWord: Codable, Sendable, Equatable, Hashable {
    public let startTime: Double
    public let duration: Double
    public let text: String

    public init(startTime: Double, duration: Double, text: String) {
        self.startTime = max(0, startTime)
        self.duration = max(0.01, duration)
        self.text = text
    }

    public var endTime: Double {
        startTime + duration
    }
}

public struct LyricLine: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let startTime: Double
    public var endTime: Double
    public let text: String
    public var translation: String?
    public var romanization: String?
    public let words: [LyricWord]

    public init(
        id: String? = nil,
        startTime: Double,
        endTime: Double = 0,
        text: String,
        translation: String? = nil,
        words: [LyricWord] = [],
        romanization: String? = nil
    ) {
        self.startTime = max(0, startTime)
        self.endTime = max(self.startTime, endTime)
        self.text = text
        self.translation = translation
        self.romanization = romanization
        self.words = words
        self.id = id ?? String(format: "%.3f_%llu", self.startTime, UInt64(text.hashValue.magnitude))
    }

    public var hasWordTiming: Bool {
        !words.isEmpty
    }

    public var duration: Double {
        max(0.15, endTime - startTime)
    }
}

public enum LyricsSourceKind: String, Codable, Sendable, Equatable {
    case netease
    case lrclib
    case local
    case demo
    case none

    public var displayName: String {
        switch self {
        case .netease: return "网易云音乐"
        case .lrclib: return "LRCLIB"
        case .local: return "本地 LRC"
        case .demo: return "演示歌词"
        case .none: return "暂无歌词"
        }
    }

    public var shortLabel: String {
        switch self {
        case .netease: return "网易云"
        case .lrclib: return "LRCLIB"
        case .local: return "本地"
        case .demo: return "演示"
        case .none: return ""
        }
    }
}

public struct LyricDocument: Codable, Sendable, Equatable {
    public let trackKey: String
    public let source: LyricsSourceKind
    public let sourceLabel: String
    public let lines: [LyricLine]
    public let offsetFromFile: Double
    public let isSynced: Bool
    // Optional so previously cached lyrics continue to decode.
    var artworkURL: URL?

    public init(
        trackKey: String,
        source: LyricsSourceKind,
        sourceLabel: String,
        lines: [LyricLine],
        offsetFromFile: Double = 0,
        isSynced: Bool = true
    ) {
        self.trackKey = trackKey
        self.source = source
        self.sourceLabel = sourceLabel
        self.lines = lines
        self.offsetFromFile = offsetFromFile
        self.isSynced = isSynced
    }

    public var hasWordTiming: Bool {
        lines.contains(where: \.hasWordTiming)
    }

    public var hasTranslation: Bool {
        lines.contains { ($0.translation?.isEmpty == false) }
    }
}

public struct LyricCandidate: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let source: LyricsSourceKind
    public let title: String
    public let artist: String
    public let album: String
    public let duration: Double
    public let hasWordTiming: Bool
    public let hasTranslation: Bool
    public let neteaseSongID: Int?
    public let document: LyricDocument?

    public init(
        id: String,
        source: LyricsSourceKind,
        title: String,
        artist: String,
        album: String = "",
        duration: Double = 0,
        hasWordTiming: Bool = false,
        hasTranslation: Bool = false,
        neteaseSongID: Int? = nil,
        document: LyricDocument? = nil
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.hasWordTiming = hasWordTiming
        self.hasTranslation = hasTranslation
        self.neteaseSongID = neteaseSongID
        self.document = document
    }

    public var badgeSummary: String {
        var tags: [String] = [source.displayName]
        if let doc = document, !doc.isSynced {
            tags.append("纯文本")
        }
        if hasWordTiming { tags.append("逐字") }
        if hasTranslation { tags.append("双语") }
        if document?.lines.contains(where: { $0.romanization?.isEmpty == false }) == true { tags.append("罗马音") }
        return tags.joined(separator: " · ")
    }
}

public enum RepeatMode: String, Codable, Sendable, Equatable {
    case off
    case all
    case one

    public var symbolName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    public var displayName: String {
        switch self {
        case .off: return "关闭循环"
        case .all: return "列表循环"
        case .one: return "单曲循环"
        }
    }

    public func next(supportsSingleTrack: Bool) -> RepeatMode {
        switch self {
        case .off: return .all
        case .all: return supportsSingleTrack ? .one : .off
        case .one: return .off
        }
    }
}

public struct SpotifySnapshot: Sendable, Equatable {
    public let status: PlaybackStatus
    public let track: TrackInfo?
    public let position: Double
    public let sampledAt: Double
    public let isShuffling: Bool?
    public let repeatMode: RepeatMode?

    public init(
        status: PlaybackStatus,
        track: TrackInfo?,
        position: Double,
        sampledAt: Double,
        isShuffling: Bool? = nil,
        repeatMode: RepeatMode? = nil
    ) {
        self.status = status
        self.track = track
        self.position = max(0, position)
        self.sampledAt = sampledAt
        self.isShuffling = isShuffling
        self.repeatMode = repeatMode
    }
}

public struct PlaylistEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let duration: Double
    public let artworkURL: String?
    public let source: MusicPlayerSource
    public let isDemo: Bool
    public let appleMusicPersistentID: String?
    public let appleMusicDatabaseID: String?
    public let appleMusicPlaylistIndex: Int?
    public let appleMusicPlaylistID: String?

    public init(
        id: String,
        title: String,
        artist: String,
        album: String = "",
        duration: Double = 0,
        artworkURL: String? = nil,
        source: MusicPlayerSource = .spotify,
        isDemo: Bool = false,
        appleMusicPersistentID: String? = nil,
        appleMusicDatabaseID: String? = nil,
        appleMusicPlaylistIndex: Int? = nil,
        appleMusicPlaylistID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = max(0, duration)
        self.artworkURL = artworkURL
        self.source = source
        self.isDemo = isDemo
        self.appleMusicPersistentID = appleMusicPersistentID
        self.appleMusicDatabaseID = appleMusicDatabaseID
        self.appleMusicPlaylistIndex = appleMusicPlaylistIndex
        self.appleMusicPlaylistID = appleMusicPlaylistID
    }

    public init(track: TrackInfo) {
        self.init(
            id: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
            artworkURL: track.artworkURL,
            source: track.source,
            isDemo: track.isDemo,
            appleMusicPersistentID: track.appleMusicPersistentID,
            appleMusicDatabaseID: track.appleMusicDatabaseID
        )
    }

    public var canDirectSwitch: Bool {
        if isDemo { return true }
        switch source {
        case .spotify:
            return id.hasPrefix("spotify:track:")
        case .appleMusic:
            return AppleMusicScript.identifier(appleMusicPersistentID) != nil
                || AppleMusicScript.number(appleMusicDatabaseID) != nil
                || AppleMusicScript.objectID(id) != nil || (appleMusicPlaylistIndex ?? 0) > 0
        case .neteaseMusic:
            return false
        }
    }
}

public struct PlaylistState: Sendable, Equatable {
    public let title: String
    public let entries: [PlaylistEntry]
    public let isLiveQueue: Bool
    public let isLoading: Bool
    public let totalCount: Int
    public let currentEntryID: String?
    public let subtitle: String?

    public init(
        title: String = "播放列表",
        entries: [PlaylistEntry] = [],
        isLiveQueue: Bool = false,
        isLoading: Bool = false,
        totalCount: Int? = nil,
        currentEntryID: String? = nil,
        subtitle: String? = nil
    ) {
        self.title = title
        self.entries = entries
        self.isLiveQueue = isLiveQueue
        self.isLoading = isLoading
        self.totalCount = max(entries.count, totalCount ?? 0)
        self.currentEntryID = currentEntryID
        self.subtitle = subtitle
    }
}
