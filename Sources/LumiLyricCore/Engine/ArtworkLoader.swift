import Foundation
import ImageIO

struct ArtworkMatch {
    let title: String
    let artist: String
    let album: String
    let url: URL

    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }

    static func albumKey(for track: TrackInfo) -> String? {
        let artist = normalized(track.artist), album = normalized(track.album)
        guard !artist.isEmpty, !album.isEmpty, !["unknownalbum", "未知专辑", "single"].contains(album) else { return nil }
        return "\(artist):\(album)"
    }

    static func best(in hits: [ArtworkMatch], for track: TrackInfo) -> URL? {
        let artist = normalized(track.artist), title = normalized(track.title), album = normalized(track.album)
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        let knownAlbum = albumKey(for: track) != nil
        var best: (url: URL, score: Int)?
        for hit in hits where normalized(hit.artist) == artist {
            // Search can omit the requested song yet return its adjacent album tracks.
            let sameTitle = normalized(hit.title) == title
            let sameAlbum = knownAlbum && normalized(hit.album) == album
            guard sameTitle || sameAlbum else { continue }
            let score = 35 + (sameTitle ? 30 : 0) + (sameAlbum ? 40 : 0)
            if score > (best?.score ?? 0) { best = (hit.url, score) }
        }
        return best?.url
    }

    static func netEaseURL(_ raw: String) -> URL? {
        guard var parts = URLComponents(string: raw), let host = parts.host?.lowercased(),
              host.hasSuffix(".music.126.net") || host.hasSuffix(".music.163.com") else { return nil }
        parts.scheme = "https"
        parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "param" }
            + [URLQueryItem(name: "param", value: "600y600")]
        return parts.url
    }

    static func searchURL(for track: TrackInfo, country: String) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: "\(track.artist) \(track.title)"),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "5"),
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
                                album: hit.collectionName ?? "", url: url)
        }
        return best(in: covers, for: track)
    }
}

struct DecodedArtwork: Sendable {
    let image: CGImage
    let palette: ArtworkPalette

    init?(_ data: Data?) {
        guard !Task.isCancelled, let data, !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        self.image = image
        self.palette = ArtworkColorExtractor.extractPalette(from: image)
    }
}

struct ArtworkLoader: Sendable {
    var native: @Sendable (TrackInfo) -> Data? = { SpotifyBridge.fetchAppleMusicArtwork(for: $0) }
    var mediaRemote: @Sendable (TrackInfo) -> Data? = { track in
        let arguments = NetEaseMediaRemote.streamArguments + ["artwork"]
        guard case let .success(json) = SpotifyBridge.executeOSA(arguments: arguments, timeout: 1) else { return nil }
        return mediaRemoteData(Data(json.utf8), for: track)
    }
    var download: @Sendable (URL) async -> Data? = { url in
        let request = URLRequest(url: url, timeoutInterval: 4)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        return data
    }
    var netEase: @Sendable (TrackInfo) async -> URL? = { await LyricsService().netEaseArtworkURL(for: $0) }

    static func mediaRemoteData(_ json: Data, for track: TrackInfo) -> Data? {
        struct Item: Decodable {
            let bundle, title, artist, album: String
            let artwork: Data
        }
        guard let item = try? JSONDecoder().decode(Item.self, from: json),
              item.bundle == MusicPlayerSource.appleMusic.bundleIdentifier,
              !track.title.isEmpty, item.title == track.title, item.artist == track.artist,
              track.album.isEmpty || item.album.isEmpty || item.album == track.album else { return nil }
        return item.artwork
    }

    // Executed outside the main actor. Decode each tier before committing to it,
    // since both Music and image CDNs can return non-empty, invalid image bytes.
    func load(_ track: TrackInfo) async -> DecodedArtwork? {
        guard !Task.isCancelled else { return nil }
        if track.source == .appleMusic {
            if let result = DecodedArtwork(native(track)) { return result }
            guard !Task.isCancelled else { return nil }
            if let result = DecodedArtwork(mediaRemote(track)) { return result }
        }
        if !Task.isCancelled, let raw = track.artworkURL, let url = URL(string: raw),
           let result = DecodedArtwork(await download(url)) { return result }
        guard track.source == .appleMusic, !track.artist.isEmpty, !track.title.isEmpty else { return nil }
        var tried = Set<URL>()
        for country in ["cn", "us"] {
            guard !Task.isCancelled else { return nil }
            guard let query = ArtworkMatch.searchURL(for: track, country: country),
                  let response = await download(query), !Task.isCancelled,
                  let url = ArtworkMatch.itunesURL(response, for: track), tried.insert(url).inserted else { continue }
            if let result = DecodedArtwork(await download(url)) { return result }
        }
        guard !Task.isCancelled, let url = await netEase(track), !Task.isCancelled else { return nil }
        return DecodedArtwork(await download(url))
    }
}
