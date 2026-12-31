import Foundation
import ImageIO

struct DecodedArtwork: Sendable {
    let data: Data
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
        self.data = data
        self.image = image
        self.palette = ArtworkColorExtractor.extractPalette(from: image)
    }
}

struct ArtworkLoader: Sendable {
    var native: @Sendable (TrackInfo) -> Data? = { SpotifyBridge.fetchAppleMusicArtwork(for: $0) }
    var mediaRemote: @Sendable (TrackInfo) -> Data? = { track in
        let arguments = NetEaseMediaRemote.streamArguments + ["artwork", track.source.bundleIdentifier]
        guard case let .success(json) = SpotifyBridge.executeOSA(arguments: arguments, timeout: 1) else { return nil }
        return mediaRemoteData(Data(json.utf8), for: track)
    }
    var download: @Sendable (URL) async -> Data? = { await fetch($0, using: .shared) }
    var cachedCover: @Sendable (TrackInfo) async -> URL? = { _ in nil }
    var netEase: @Sendable (TrackInfo) async -> URL? = { await LyricsService().netEaseArtworkURL(for: $0) }

    var searchBudget: Duration = .seconds(6)

    static func fetch(_ url: URL, using session: URLSession) async -> Data? {
        let request = URLRequest(url: url, timeoutInterval: url.host == "itunes.apple.com" ? 3 : 4)
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        return data
    }

    static func mediaRemoteData(_ json: Data, for track: TrackInfo) -> Data? {
        struct Item: Decodable {
            let bundle, title, artist: String
            let album: String?
            let artwork: Data
        }
        guard let item = try? JSONDecoder().decode(Item.self, from: json),
              item.bundle == track.source.bundleIdentifier else { return nil }
        let title = ArtworkMatch.normalized(track.title)
        let album = ArtworkMatch.normalized(track.album)
        let reportedAlbum = ArtworkMatch.normalized(item.album ?? "")
        guard !title.isEmpty, ArtworkMatch.normalized(item.title) == title,
              ArtworkMatch.artists(item.artist) == ArtworkMatch.artists(track.artist),
              album.isEmpty || reportedAlbum.isEmpty || reportedAlbum == album else { return nil }
        return item.artwork
    }

    // Both script bridges wait synchronously for a child process. Keep that wait
    // off the main actor and Swift's cooperative executor.
    private func runScript(_ script: @escaping @Sendable (TrackInfo) -> Data?, for track: TrackInfo) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: script(track))
            }
        }
    }

    func load(_ track: TrackInfo, cache: (disk: ArtworkDiskCache, key: String)? = nil) async -> DecodedArtwork? {
        let playerURL = ArtworkMatch.playerURL(for: track)
        // A player-supplied URL is itself the cache key. Avoid a repeat CDN request.
        if playerURL != nil, let cache, let hit = await cache.disk.read(cache.key) { return hit }
        let result: DecodedArtwork?
        if let local = await playerArtwork(track, url: playerURL) {
            result = local
        } else if playerURL == nil, let cache, let hit = await cache.disk.read(cache.key) {
            return hit
        } else {
            result = await networkArtwork(track)
        }
        if let result, let cache { await cache.disk.store(result.data, for: cache.key) }
        return result
    }

    private func playerArtwork(_ track: TrackInfo, url: URL?) async -> DecodedArtwork? {
        guard !Task.isCancelled else { return nil }
        if track.source == .appleMusic, let result = DecodedArtwork(await runScript(native, for: track)) {
            return result
        }
        guard !Task.isCancelled else { return nil }
        if let url, let result = DecodedArtwork(await download(url)) { return result }
        guard !Task.isCancelled else { return nil }
        return DecodedArtwork(await runScript(mediaRemote, for: track))
    }

    private func networkArtwork(_ track: TrackInfo) async -> DecodedArtwork? {
        guard !Task.isCancelled, !track.artist.isEmpty, !track.title.isEmpty else { return nil }
        return await withTaskGroup(of: DecodedArtwork?.self) { group in
            group.addTask { await search(track) }
            group.addTask {
                try? await Task.sleep(for: searchBudget)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    private enum SearchEvent: Sendable {
        case candidate(URL?)
        case image(DecodedArtwork?)
    }

    private func search(_ track: TrackInfo) async -> DecodedArtwork? {
        var tried = Set<URL>()
        if let url = await cachedCover(track), !Task.isCancelled {
            tried.insert(url)
            if let result = DecodedArtwork(await download(url)) { return result }
        }
        guard !Task.isCancelled else { return nil }
        let chinese = ArtworkMatch.containsHan(track.title + track.artist)
        let regions = chinese ? ["tw", "hk", "us", "jp"] : ["us", "jp", "tw", "hk"]
        return await withTaskGroup(of: SearchEvent.self) { group in
            defer { group.cancelAll() }
            group.addTask { .candidate(await netEase(track)) }
            for (index, country) in regions.enumerated() {
                group.addTask {
                    // Give the two preferred regions a head start. A slow or rate-limited
                    // storefront never serializes the other searches or NetEase.
                    if index >= 2 { try? await Task.sleep(for: .milliseconds(350)) }
                    guard !Task.isCancelled, let query = ArtworkMatch.searchURL(for: track, country: country),
                          let data = await download(query), !Task.isCancelled else { return .candidate(nil) }
                    return .candidate(ArtworkMatch.itunesURL(data, for: track))
                }
            }
            // Several storefronts often return the same CDN URL. Race distinct images,
            // not just metadata, since a CDN may send invalid bytes with HTTP 200.
            for await event in group {
                guard !Task.isCancelled else { return nil }
                switch event {
                case .candidate(let url):
                    if let url, tried.insert(url).inserted {
                        group.addTask { .image(DecodedArtwork(await download(url))) }
                    }
                case .image(let image):
                    if let image { return image }
                }
            }
            return nil
        }
    }
}

extension ArtworkLoader {
    init(lyricsService: LyricsService) {
        self.init(cachedCover: { await lyricsService.cachedArtworkURL(for: $0) },
                  netEase: { await lyricsService.netEaseArtworkURL(for: $0) })
    }
}
