import CryptoKit
import Foundation

/// Only the original encoded bytes are persisted. Modification dates are explicitly
/// touched on hits since the filesystem may not update access times.
actor ArtworkDiskCache {
    private let directory: URL
    private let maxCount: Int
    private let maxBytes: Int
    private let files = FileManager.default

    init(directory: URL? = nil, maxCount: Int = 120, maxBytes: Int = 30 * 1024 * 1024) {
        self.directory = directory ?? URL.cachesDirectory.appending(path: "LumiLyric/ArtworkCache", directoryHint: .isDirectory)
        self.maxCount = maxCount
        self.maxBytes = maxBytes
    }

    private func file(_ key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash + ".cover")
    }

    func touch(_ key: String) {
        try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: file(key).path)
    }

    func read(_ key: String) -> DecodedArtwork? {
        let url = file(key)
        guard !Task.isCancelled, let data = try? Data(contentsOf: url) else { return nil }
        guard let result = DecodedArtwork(data) else {
            if !Task.isCancelled { try? files.removeItem(at: url) }
            return nil
        }
        touch(key)
        return result
    }

    func store(_ data: Data, for key: String) {
        guard !Task.isCancelled, maxCount > 0, data.count <= maxBytes else { return }
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file(key), options: .atomic)
            try trim()
        } catch {
            // A read-only or full cache must never prevent the image from rendering.
        }
    }

    private func trim() throws {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let urls = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        let entries = urls.compactMap { url -> (url: URL, date: Date, bytes: Int)? in
            guard url.pathExtension == "cover", let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }.sorted { $0.date < $1.date }
        var bytes = entries.reduce(0) { $0 + $1.bytes }
        var count = entries.count
        for entry in entries {
            guard count > maxCount || bytes > maxBytes else { break }
            try files.removeItem(at: entry.url)
            bytes -= entry.bytes
            count -= 1
        }
    }
}
