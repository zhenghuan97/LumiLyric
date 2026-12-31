import Foundation

struct ArtworkMatch {
    let title: String
    let artist: String
    let album: String
    let url: URL
    var duration: Double = 0

    static func containsHan(_ value: String) -> Bool {
        value.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
    }

    private static func folded(_ value: String) -> String {
        let simplified = containsHan(value) ? LyricTextConverter.toSimplified(value) : value
        return simplified.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func compact(_ value: String) -> String {
        value.components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }

    // Only strip recognized trailing annotations. Parentheses can be part of a song's name.
    static func searchTitle(_ value: String) -> String {
        value.replacingOccurrences(
            of: #"(?i)(?:\s*[\(（\[【]\s*(?:(?:\d{4}\s+)?(?:live\b|remaster(?:ed)?\b|现场|現場|伴奏|feat\.|ft\.|featuring\b|instrumental\b))[^)）\]】]*[)）\]】])+\s*$"#,
            with: "", options: .regularExpression)
    }

    static func normalized(_ value: String) -> String {
        compact(folded(searchTitle(value)))
    }

    // Storefronts use different stage names even for the same recording.
    private static let aliases = [
        "jaychou": "周杰伦", "easonchan": "陈奕迅", "lironghao": "李荣浩", "ronghaoli": "李荣浩",
        "jjlin": "林俊杰", "stefaniesun": "孙燕姿", "jolintsai": "蔡依林", "fayewong": "王菲",
        "gem": "邓紫棋", "mayday": "五月天", "davidtao": "陶喆", "jackycheung": "张学友"
    ]

    static func artists(_ value: String) -> Set<String> {
        let names = folded(value).replacingOccurrences(
            of: #"\b(?:feat\.|ft\.|feat\b|featuring\b)|[/、&,]"#, with: "|", options: .regularExpression)
        return Set(names.components(separatedBy: "|").compactMap {
            let name = compact(searchTitle($0))
            return name.isEmpty ? nil : aliases[name] ?? name
        })
    }

    private static func romanized(_ names: Set<String>) -> Set<String> {
        Set(names.map { name in
            guard containsHan(name), let pinyin = name.applyingTransform(.mandarinToLatin, reverse: false)
            else { return name }
            return compact(folded(pinyin))
        })
    }

    private static func knownAlbum(_ name: String) -> Bool {
        !["", "unknownalbum", "未知专辑", "single", "unknown", "未知"].contains(name)
    }

    static func albumKey(for track: TrackInfo) -> String? {
        // Keep edition labels in cache keys so studio and live albums never share a file.
        let artist = artists(track.artist).sorted().joined(separator: "|")
        let album = compact(folded(track.album))
        guard !artist.isEmpty, knownAlbum(album) else { return nil }
        return "\(artist):\(album)"
    }

    static func best(in hits: [ArtworkMatch], for track: TrackInfo) -> URL? {
        let target = artists(track.artist), title = normalized(track.title), album = normalized(track.album)
        guard !target.isEmpty, !title.isEmpty else { return nil }
        let fullTitle = compact(folded(track.title))
        let hasHan = target.contains(where: containsHan)
        var best: (url: URL, score: Int)?
        for hit in hits {
            let sameTitle = normalized(hit.title) == title
            let sameAlbum = knownAlbum(album) && normalized(hit.album) == album
            guard sameTitle || sameAlbum else { continue }
            let names = artists(hit.artist)
            guard !names.isEmpty else { continue }
            let closeDuration = track.duration > 0 && hit.duration > 0 && abs(track.duration - hit.duration) <= 3
            let sameArtist = names == target
            let differentScripts = hasHan != names.contains(where: containsHan)
            let pinyin = differentScripts && romanized(target) == romanized(names)
            // A same-title cover by another artist is common. Never trust duration alone.
            // An untranslated stage name needs an independent, distinctive album match.
            let localized = differentScripts && sameTitle && sameAlbum && album != title
                && !target.contains(where: aliases.values.contains) && !names.contains(where: aliases.values.contains)
                && (closeDuration || track.duration == 0 || hit.duration == 0)
            guard sameArtist || pinyin || localized else { continue }
            // Adjacent tracks can supply album art only for a verified artist and album.
            var score = sameArtist || pinyin ? 60 : 25
            if sameTitle { score += 40 }
            if sameAlbum { score += 35 }
            if sameTitle && compact(folded(hit.title)) == fullTitle { score += 10 }
            if sameTitle && closeDuration { score += 15 }
            if score >= 95 && score > (best?.score ?? 0) { best = (hit.url, score) }
        }
        return best?.url
    }

    static func playerURL(for track: TrackInfo) -> URL? {
        // AppleScript can return the literal "missing value" for absent URLs.
        // Invalid placeholders must never become a shared cache key for unrelated tracks.
        guard let raw = track.artworkURL, var parts = URLComponents(string: raw),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty else { return nil }
        parts.scheme = "https"
        return parts.url
    }

    static func netEaseURL(_ raw: String) -> URL? {
        guard var parts = URLComponents(string: raw), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host?.lowercased(), !host.hasPrefix("."),
              host.hasSuffix(".music.126.net") || host.hasSuffix(".music.163.com") else { return nil }
        parts.scheme = "https"
        parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "param" }
            + [URLQueryItem(name: "param", value: "600y600")]
        return parts.url
    }

    static func searchURL(for track: TrackInfo, country: String) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: "\(track.artist) \(searchTitle(track.title))"),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "25"),
            URLQueryItem(name: "country", value: country)
        ]
        let query = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            .replacingOccurrences(of: "%20", with: "+")
        components?.percentEncodedQuery = query
        return components?.url
    }

    static func itunesURL(_ data: Data, for track: TrackInfo) -> URL? {
        struct Response: Decodable {
            struct Hit: Decodable {
                let artistName, trackName, collectionName, artworkUrl100: String?
                let trackTimeMillis: Double?
            }
            let results: [Hit]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let covers = response.results.compactMap { hit -> ArtworkMatch? in
            guard let raw = hit.artworkUrl100, var parts = URLComponents(string: raw),
                  parts.host?.lowercased().hasSuffix(".mzstatic.com") == true else { return nil }
            parts.scheme = "https"
            parts.percentEncodedPath = parts.percentEncodedPath.replacingOccurrences(
                of: #"/\d+x\d+bb\.(jpg|png|jpeg)$"#, with: "/600x600bb.jpg", options: .regularExpression)
            guard let url = parts.url else { return nil }
            return ArtworkMatch(title: hit.trackName ?? "", artist: hit.artistName ?? "",
                                album: hit.collectionName ?? "", url: url, duration: (hit.trackTimeMillis ?? 0) / 1000)
        }
        return best(in: covers, for: track)
    }
}
