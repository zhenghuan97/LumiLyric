import Foundation

public struct ExcludedAppPreset: Identifiable, Equatable, Sendable {
    public let bundleID: String
    public let name: String
    public let iconName: String

    public var id: String { bundleID }

    public init(bundleID: String, name: String, iconName: String) {
        self.bundleID = bundleID
        self.name = name
        self.iconName = iconName
    }

    public static let builtIn: [ExcludedAppPreset] = [
        ExcludedAppPreset(bundleID: "us.zoom.xos", name: "Zoom", iconName: "video.fill"),
        ExcludedAppPreset(bundleID: "com.tencent.meeting", name: "腾讯会议", iconName: "video.fill"),
        ExcludedAppPreset(bundleID: "com.electron.lark", name: "飞书", iconName: "message.fill"),
        ExcludedAppPreset(bundleID: "com.obsproject.obs-studio", name: "OBS Studio", iconName: "record.circle"),
        ExcludedAppPreset(bundleID: "com.apple.QuickTimePlayerX", name: "QuickTime 播放器", iconName: "play.rectangle.fill"),
        ExcludedAppPreset(bundleID: "com.colliderli.iina", name: "IINA", iconName: "film.fill"),
        ExcludedAppPreset(bundleID: "com.firecore.infuse", name: "Infuse", iconName: "tv.fill")
    ]
}

public enum FocusAppExclusionPolicy {
    public static func shouldSuppressOverlay(
        frontmostBundleID: String?,
        excludedBundleIDs: [String]?
    ) -> Bool {
        guard let active = frontmostBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !active.isEmpty,
              let excluded = excludedBundleIDs,
              !excluded.isEmpty else {
            return false
        }
        return excluded.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == active }
    }
}

public enum InstrumentalDetector {
    private static let markers: Set<String> = [
        "纯音乐", "純音樂", "纯音乐请欣赏", "純音樂請欣賞",
        "无歌词", "無歌詞", "暂无歌词", "暫無歌詞",
        "此歌曲为没有填词的纯音乐", "此歌曲為沒有填詞的純音樂",
        "instrumental", "musiconly", "nolyrics"
    ]

    public static func isInstrumental(document: LyricDocument?, track: TrackInfo?) -> Bool {
        let meaningful = (document?.lines ?? [])
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { PlaybackTimeline.hasLyricText($0) && !isCreditLine($0) }
        if meaningful.isEmpty {
            guard let title = track?.title.lowercased() else { return false }
            return title.contains("(instrumental)") || title.contains("[instrumental]")
                || title.hasSuffix(" - instrumental") || title.contains("（纯音乐）") || title.contains("（純音樂）")
        }
        guard meaningful.count <= 2 else { return false }
        let normalized = meaningful.map { line in
            line.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        return normalized.allSatisfy(markers.contains) || markers.contains(normalized.joined())
    }

    private static func isCreditLine(_ raw: String) -> Bool {
        let prefixes = ["作词", "作曲", "编曲", "制作人", "词：", "曲：", "词:", "曲:", "composer", "lyricist", "arranger"]
        let lower = raw.lowercased()
        return prefixes.contains { lower.hasPrefix($0) }
    }
}
