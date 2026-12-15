import Foundation

public struct SavedLyricQuote: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let translation: String?
    public let romanization: String?
    public let trackTitle: String
    public let artist: String
    public let album: String
    public let savedAt: Date

    public init(
        id: UUID = UUID(),
        text: String,
        translation: String? = nil,
        romanization: String? = nil,
        trackTitle: String,
        artist: String,
        album: String = "",
        savedAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.translation = translation
        self.romanization = romanization
        self.trackTitle = trackTitle
        self.artist = artist
        self.album = album
        self.savedAt = savedAt
    }

    public func formattedCopy(includeAttribution: Bool) -> String {
        var parts: [String] = [text.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let trans = translation?.trimmingCharacters(in: .whitespacesAndNewlines), !trans.isEmpty {
            parts.append(trans)
        }
        var body = parts.joined(separator: "\n")
        if includeAttribution {
            let cleanTitle = trackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTitle.isEmpty && !cleanArtist.isEmpty {
                body += "\n—— \(cleanArtist)《\(cleanTitle)》"
            } else if !cleanTitle.isEmpty {
                body += "\n—— 《\(cleanTitle)》"
            } else if !cleanArtist.isEmpty {
                body += "\n—— \(cleanArtist)"
            }
        }
        return body
    }

    public var deduplicationKey: String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let title = trackTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let art = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(t)\u{1F}\(title)\u{1F}\(art)"
    }
}

public enum SingleLineLoopPolicy {
    /// Returns true when playback has reached the end of the looped line and should wrap back to `line.startTime`.
    public static func shouldWrap(
        effectivePosition: Double,
        line: LyricLine,
        isPlaying: Bool,
        sinceLastWrap: TimeInterval
    ) -> Bool {
        guard isPlaying, sinceLastWrap >= 0.45 else { return false }
        let lineEnd = max(line.startTime + 0.45, line.endTime - 0.08)
        return effectivePosition >= lineEnd
    }
}

@MainActor
public final class LyricQuotesStore: ObservableObject {
    @Published public private(set) var quotes: [SavedLyricQuote] = []

    @Published public private(set) var saveError: String?
    private var savedKeys = Set<String>()
    private let storageURL: URL

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.storageURL = appSupport
                .appendingPathComponent("LumiLyric", isDirectory: true)
                .appendingPathComponent("quotes.json")
        }
        load()
    }

    @discardableResult
    public func add(
        text: String,
        translation: String? = nil,
        romanization: String? = nil,
        trackTitle: String,
        artist: String,
        album: String = ""
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let cleanTranslation = translation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRomanization = romanization?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = SavedLyricQuote(
            text: trimmed,
            translation: (cleanTranslation?.isEmpty == false) ? cleanTranslation : nil,
            romanization: (cleanRomanization?.isEmpty == false) ? cleanRomanization : nil,
            trackTitle: trackTitle,
            artist: artist,
            album: album
        )
        guard !savedKeys.contains(candidate.deduplicationKey) else {
            saveError = nil
            return false
        }
        return save([candidate] + quotes)
    }

    public func contains(text: String, trackTitle: String, artist: String) -> Bool {
        let probe = SavedLyricQuote(text: text, trackTitle: trackTitle, artist: artist)
        return savedKeys.contains(probe.deduplicationKey)
    }

    func dismissSaveError() { saveError = nil }

    public func remove(id: UUID) {
        let remaining = quotes.filter { $0.id != id }
        if remaining.count != quotes.count { _ = save(remaining) }
    }

    public func removeAll() {
        guard !quotes.isEmpty else { return }
        _ = save([])
    }

    public func filtered(query: String) -> [SavedLyricQuote] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return quotes }
        return quotes.filter { q in
            q.text.lowercased().contains(trimmed)
                || (q.translation?.lowercased().contains(trimmed) ?? false)
                || q.trackTitle.lowercased().contains(trimmed)
                || q.artist.lowercased().contains(trimmed)
                || q.album.lowercased().contains(trimmed)
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: storageURL.path),
              let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([SavedLyricQuote].self, from: data) else {
            return
        }
        savedKeys = Set(decoded.map(\.deduplicationKey))
        quotes = decoded
    }

    private func save(_ updated: [SavedLyricQuote]) -> Bool {
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(updated).write(to: storageURL, options: .atomic)
            savedKeys = Set(updated.map(\.deduplicationKey))
            quotes = updated
            saveError = nil
            return true
        } catch {
            saveError = "金句本保存失败，请检查磁盘空间和写入权限"
            return false
        }
    }
}
