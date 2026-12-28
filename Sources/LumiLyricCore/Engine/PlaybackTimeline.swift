import AppKit
import Foundation

public struct InterludeState: Sendable, Equatable {
    public let progress: Double
    public let remainingSeconds: Double

    public init(progress: Double, remainingSeconds: Double) {
        self.progress = min(max(progress, 0), 1)
        self.remainingSeconds = max(0, remainingSeconds)
    }
}

public struct PlaybackTimeline: Sendable, Equatable {
    public private(set) var anchorPosition: Double
    public private(set) var anchorMediaTime: Double
    public private(set) var duration: Double
    public private(set) var isPlaying: Bool
    public var userOffset: Double

    public init(
        anchorPosition: Double = 0,
        anchorMediaTime: Double = 0,
        duration: Double = 0,
        isPlaying: Bool = false,
        userOffset: Double = 0
    ) {
        self.anchorPosition = max(0, anchorPosition)
        self.anchorMediaTime = anchorMediaTime
        self.duration = max(0, duration)
        self.isPlaying = isPlaying
        self.userOffset = userOffset
    }

    /// Synchronizes timeline with an authoritative sample from Spotify or Demo mode.
    /// Smoothly converges minor drift (> driftThreshold and < 1.5s) to prevent visual stutter.
    public mutating func sync(
        position: Double,
        isPlaying: Bool,
        duration: Double,
        at mediaTime: Double,
        forceSnap: Bool = false,
        driftThreshold: Double = 0.12
    ) {
        let clampedPos = max(0, position)
        let clampedDuration = max(0, duration)

        if forceSnap || self.isPlaying != isPlaying || abs(self.duration - clampedDuration) > 1.0 {
            self.anchorPosition = clampedPos
            self.anchorMediaTime = mediaTime
            self.duration = clampedDuration
            self.isPlaying = isPlaying
            return
        }

        if isPlaying {
            let predicted = rawPosition(at: mediaTime)
            let drift = clampedPos - predicted
            let absDrift = abs(drift)
            if absDrift > driftThreshold {
                if absDrift < 1.5 {
                    // Smooth convergence to avoid jarring jumps while keeping < 30ms sync
                    self.anchorPosition = max(0, predicted + drift * 0.6)
                } else {
                    // User scrubbed or switched track
                    self.anchorPosition = clampedPos
                }
                self.anchorMediaTime = mediaTime
            }
        } else {
            self.anchorPosition = clampedPos
            self.anchorMediaTime = mediaTime
        }
        self.duration = clampedDuration
        self.isPlaying = isPlaying
    }

    public mutating func seek(to position: Double, at mediaTime: Double) {
        let maxPos = duration > 0 ? duration : position
        self.anchorPosition = min(max(0, position), maxPos)
        self.anchorMediaTime = mediaTime
    }

    public func rawPosition(at mediaTime: Double) -> Double {
        let base: Double
        if isPlaying {
            base = anchorPosition + max(0, mediaTime - anchorMediaTime)
        } else {
            base = anchorPosition
        }
        if duration > 0 {
            return min(max(0, base), duration)
        }
        return max(0, base)
    }

    public func effectivePosition(at mediaTime: Double) -> Double {
        max(0, rawPosition(at: mediaTime) + userOffset)
    }

    public func activeLineIndex(in lines: [LyricLine], at mediaTime: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        let t = effectivePosition(at: mediaTime)
        if t < lines[0].startTime {
            return nil
        }

        var low = 0
        var high = lines.count - 1
        var answer = 0
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].startTime <= t {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    public func displayLineIndex(in lines: [LyricLine], at mediaTime: Double) -> Int? {
        previousDisplayLineIndex(in: lines, at: mediaTime) ?? nextDisplayLineIndex(in: lines, after: -1)
    }

    private func previousDisplayLineIndex(in lines: [LyricLine], at mediaTime: Double) -> Int? {
        guard let active = activeLineIndex(in: lines, at: mediaTime) else { return nil }
        return previousDisplayLineIndex(in: lines, before: active + 1)
    }

    func previousDisplayLineIndex(in lines: [LyricLine], before index: Int) -> Int? {
        lines.indices.prefix(index).reversed().first { Self.hasLyricText(lines[$0].text) }
    }

    func nextDisplayLineIndex(in lines: [LyricLine], after index: Int) -> Int? {
        lines.indices.dropFirst(index + 1).first { Self.hasLyricText(lines[$0].text) }
    }

    static func hasLyricText(_ text: String) -> Bool {
        text.contains { !$0.isWhitespace && !"・·•.…。．♪♫♩♬—–-－～~".contains($0) }
    }

    var hasFiniteTiming: Bool {
        anchorPosition.isFinite && anchorMediaTime.isFinite && duration.isFinite && userOffset.isFinite
    }

    public func lineProgress(for line: LyricLine, at mediaTime: Double) -> Double {
        let t = effectivePosition(at: mediaTime)
        let span = line.endTime - line.startTime
        guard hasFiniteTiming, mediaTime.isFinite, t.isFinite, span.isFinite, span > 0 else { return 0 }
        if t <= line.startTime { return 0 }
        if t >= line.endTime { return 1 }

        if line.hasWordTiming, let first = line.words.first, let last = line.words.last {
            let totalChars = max(1, line.words.reduce(0) { $0 + $1.text.count })
            var completedChars: Double = 0
            for word in line.words {
                let count = Double(word.text.count)
                if t >= word.endTime {
                    completedChars += count
                } else if t > word.startTime {
                    let frac = (t - word.startTime) / max(0.01, word.duration)
                    completedChars += count * min(max(frac, 0), 1)
                    break
                } else {
                    break
                }
            }
            if t < first.startTime { return 0 }
            if t >= last.endTime { return 1 }
            return min(max(completedChars / Double(totalChars), 0), 1)
        }

        return min(max((t - line.startTime) / span, 0), 1)
    }

    public func interludeState(in lines: [LyricLine], at mediaTime: Double, threshold: Double = 8) -> InterludeState? {
        guard let first = nextDisplayLineIndex(in: lines, after: -1) else { return nil }
        let t = effectivePosition(at: mediaTime)

        // Intro interlude before first lyric
        if t < lines[first].startTime {
            let firstStart = lines[first].startTime
            let remaining = firstStart - t
            if remaining >= threshold {
                let progress = min(max(t / max(firstStart, 0.1), 0), 1)
                return InterludeState(progress: progress, remainingSeconds: remaining)
            }
            return nil
        }

        guard let activeIdx = previousDisplayLineIndex(in: lines, at: mediaTime),
              let nextIdx = nextDisplayLineIndex(in: lines, after: activeIdx) else {
            return nil
        }

        let current = lines[activeIdx]
        let next = lines[nextIdx]
        let vocalEnd: Double
        let qualifyingGap: Double
        if let lastWordEnd = current.words.last?.endTime {
            vocalEnd = min(lastWordEnd, next.startTime)
            qualifyingGap = next.startTime - vocalEnd
        } else if current.endTime >= lines[activeIdx + 1].startTime {
            // Timestamp-only LRC uses the next timestamp as a display end, not a vocal end.
            qualifyingGap = next.startTime - current.startTime
            vocalEnd = current.startTime + min(3.8, qualifyingGap * 0.45)
        } else {
            vocalEnd = current.endTime
            qualifyingGap = next.startTime - vocalEnd
        }

        let interludeDuration = next.startTime - vocalEnd
        if qualifyingGap >= threshold && t >= vocalEnd && t < next.startTime {
            let progress = (t - vocalEnd) / max(interludeDuration, 0.1)
            return InterludeState(progress: progress, remainingSeconds: next.startTime - t)
        }
        return nil
    }
}

public enum DemoTrackProvider {
    public static let track = TrackInfo(
        id: "lumilyric:demo:starlight_resonance",
        title: "星海流光 (Starlight Resonance)",
        artist: "LumiLyric Studio",
        album: "Midnight Aurora",
        duration: 64.0,
        artworkURL: nil,
        isDemo: true
    )

    public static let document: LyricDocument = {
        let demoLines: [LyricLine] = [
            makeWordLine(
                id: "demo_0",
                start: 4.0,
                translation: "当夜色在桌面玻璃上轻轻落定",
                segments: [
                    ("When ", 0.35), ("midnight ", 0.55), ("settles ", 0.50), ("softly ", 0.50),
                    ("on ", 0.30), ("the ", 0.25), ("glass", 0.75)
                ]
            ),
            makeWordLine(
                id: "demo_1",
                start: 7.8,
                translation: "每一段旋律都在此刻化作流光",
                segments: [
                    ("Every ", 0.45), ("melody ", 0.65), ("awakens ", 0.60),
                    ("into ", 0.40), ("glowing ", 0.55), ("light", 0.85)
                ]
            ),
            makeWordLine(
                id: "demo_2",
                start: 11.8,
                translation: "星河穿过刘海屏边缘，在指尖轻轻呼吸",
                segments: [
                    ("Starlight ", 0.60), ("drifts ", 0.45), ("across ", 0.50),
                    ("the ", 0.25), ("quiet ", 0.50), ("sky", 0.85)
                ]
            ),
            makeWordLine(
                id: "demo_3",
                start: 15.8,
                translation: "逐字跃动的节拍，随呼吸一起起伏",
                segments: [
                    ("Word ", 0.40), ("by ", 0.30), ("word ", 0.45), ("the ", 0.25),
                    ("rhythm ", 0.55), ("starts ", 0.45), ("to ", 0.25), ("rise", 0.85)
                ]
            ),
            makeWordLine(
                id: "demo_4",
                start: 20.0,
                translation: "听见微光在耳畔轻轻流淌，带走所有喧嚣",
                segments: [
                    ("Hear ", 0.42), ("the ", 0.25), ("soft ", 0.45), ("glow ", 0.50),
                    ("flowing ", 0.58), ("past ", 0.45), ("the ", 0.25), ("noise", 0.90)
                ]
            ),
            makeWordLine(
                id: "demo_5",
                start: 25.0,
                translation: "让这一刻的色彩，与专辑封面同频共振",
                segments: [
                    ("Colors ", 0.50), ("bloom ", 0.45), ("in ", 0.28), ("ambient ", 0.62),
                    ("aurora ", 0.65), ("waves", 0.80)
                ]
            ),
            // This short gap retains the preceding line until the next one begins.
            makeWordLine(
                id: "demo_6",
                start: 33.8,
                translation: "短暂间奏之后，星海再次点亮整片夜空",
                segments: [
                    ("After ", 0.45), ("the ", 0.25), ("breath ", 0.50), ("of ", 0.25),
                    ("silence ", 0.65), ("comes ", 0.40), ("the ", 0.25), ("chorus", 0.85)
                ]
            ),
            makeWordLine(
                id: "demo_7",
                start: 38.2,
                translation: "无论专注写代码，还是沉浸听歌",
                segments: [
                    ("Floating ", 0.55), ("effortlessly ", 0.78), ("above ", 0.45),
                    ("your ", 0.35), ("focus ", 0.55), ("space", 0.82)
                ]
            ),
            makeWordLine(
                id: "demo_8",
                start: 42.6,
                translation: "每一句歌词都恰到好处地停留在视线边",
                segments: [
                    ("Every ", 0.48), ("lyric ", 0.52), ("shines ", 0.55), ("right ", 0.42),
                    ("beside ", 0.58), ("your ", 0.35), ("eyes", 0.95)
                ]
            ),
            makeWordLine(
                id: "demo_9",
                start: 48.0,
                translation: "风吹过屏幕一角，温柔不打扰任何灵感",
                segments: [
                    ("Gentle ", 0.48), ("motion ", 0.52), ("never ", 0.45),
                    ("breaks ", 0.45), ("your ", 0.35), ("flow", 0.85)
                ]
            ),
            makeWordLine(
                id: "demo_10",
                start: 52.4,
                translation: "在极简与灵动之间，找到属于你的节拍",
                segments: [
                    ("Find ", 0.42), ("your ", 0.35), ("own ", 0.38), ("horizon ", 0.68),
                    ("in ", 0.28), ("the ", 0.25), ("sound", 0.88)
                ]
            ),
            makeWordLine(
                id: "demo_11",
                start: 57.0,
                translation: "直到下一曲响起，星光依旧为你停留",
                segments: [
                    ("Until ", 0.45), ("the ", 0.25), ("next ", 0.45), ("song ", 0.45),
                    ("begins ", 0.65), ("again", 1.15)
                ]
            )
        ]

        var finalized = demoLines
        for idx in finalized.indices {
            if idx + 1 < finalized.count {
                let wordEnd = finalized[idx].words.last?.endTime ?? (finalized[idx].startTime + 3.6)
                finalized[idx].endTime = min(finalized[idx + 1].startTime, max(wordEnd, finalized[idx].startTime + 2.5))
            } else {
                finalized[idx].endTime = 63.0
            }
        }

        return LyricDocument(
            trackKey: track.cacheKey,
            source: .demo,
            sourceLabel: "内置逐字双语演示",
            lines: finalized,
            offsetFromFile: 0,
            isSynced: true
        )
    }()

    public static let demoTracks: [TrackInfo] = [
        track,
        TrackInfo(
            id: "lumilyric:demo:amber_rain",
            title: "琥珀微雨 (Amber Rain)",
            artist: "LumiLyric Acoustic",
            album: "Warm Evening Sessions",
            duration: 54.0,
            artworkURL: nil,
            isDemo: true
        ),
        TrackInfo(
            id: "lumilyric:demo:neon_drift",
            title: "霓虹海岸 (Neon Drift)",
            artist: "Synthwave Collective",
            album: "Midnight Drive",
            duration: 58.0,
            artworkURL: nil,
            isDemo: true
        ),
        TrackInfo(
            id: "lumilyric:demo:morning_glass",
            title: "晨雾微风 (Morning Glass)",
            artist: "Kaze & Piano",
            album: "Quiet Horizon",
            duration: 52.0,
            artworkURL: nil,
            isDemo: true
        )
    ]

    public static var demoPlaylistState: PlaylistState {
        PlaylistState(
            title: "演示播放列表",
            entries: demoTracks.map(PlaylistEntry.init(track:)),
            isLiveQueue: true,
            isLoading: false
        )
    }

    public static func track(for id: String) -> TrackInfo {
        demoTracks.first(where: { $0.id == id }) ?? track
    }

    public static func document(for trackID: String) -> LyricDocument {
        switch trackID {
        case "lumilyric:demo:amber_rain":
            return buildMiniDemoDocument(
                track: track(for: trackID),
                entries: [
                    (2.0, "Warm amber raindrops trace the windowpane", "琥珀色的细雨轻轻滑过窗棂"),
                    (6.8, "Coffee steam rises with a quiet refrain", "咖啡的热气伴着轻柔副歌升腾"),
                    (11.6, "Soft strings are glowing in the evening haze", "温柔弦乐在傍晚薄雾里缓缓发光"),
                    (16.8, "Holding the rhythm of unhurried days", "留住那些不疾不徐的美好节拍"),
                    (22.2, "Let every shadow melt into the gold", "让每一道暮色都融进暖金灯火"),
                    (27.8, "Stories of autumn gently unfold", "秋夜的故事在旋律中慢慢展开"),
                    (33.4, "Stay in this moment where the tempo slows", "停在这一刻，让节拍随呼吸放慢"),
                    (39.0, "Music keeps shining as the midnight grows", "午夜渐深，音乐仍在耳边轻亮")
                ]
            )
        case "lumilyric:demo:neon_drift":
            return buildMiniDemoDocument(
                track: track(for: trackID),
                entries: [
                    (2.0, "Cyan reflections shimmer on the bay", "青色霓虹在海湾水面轻轻跃动"),
                    (6.5, "Cruising through midnight on a silver wave", "乘着银色电波穿行于午夜公路"),
                    (11.4, "Basslines are pulsing like a distant star", "低音节拍如远方星辰持续脉动"),
                    (16.6, "Chasing horizons never felt this far", "追逐地平线从未如此自由畅快"),
                    (22.0, "Electric echoes paint the velvet sky", "电音回响点亮丝绒般的夜空"),
                    (27.6, "Watch all the city lights go drifting by", "看满城流光在车窗外缓缓掠过"),
                    (33.2, "Hands on the wheel and melodies in flight", "握紧方向，让旋律在夜风中飞驰"),
                    (39.0, "We own the rhythm of the neon night", "今晚的霓虹与节拍都属于此刻")
                ]
            )
        case "lumilyric:demo:morning_glass":
            return buildMiniDemoDocument(
                track: track(for: trackID),
                entries: [
                    (2.0, "Pale silver sunlight meets the morning mist", "清浅晨光穿过薄雾落在桌面"),
                    (6.8, "Notes on the piano like a gentle breeze", "钢琴音符像微风拂过指尖"),
                    (11.8, "Clear skies awakening beyond the glass", "窗外晴空正悄然苏醒"),
                    (17.0, "Watching the quiet early hours pass", "静静感受清晨时光缓缓流淌"),
                    (22.4, "Simple and weightless as a floating cloud", "如流云般轻盈澄澈，毫无负担"),
                    (28.0, "Peace in the melody instead of the crowd", "喧嚣之外，只在旋律里找到安宁"),
                    (33.6, "Open the day with an unhurried chord", "用一串从容和弦开启新的一天"),
                    (39.2, "Light in every note waiting to be heard", "每个音符都藏着等待被听见的光")
                ]
            )
        default:
            return document
        }
    }

    private static func buildMiniDemoDocument(
        track: TrackInfo,
        entries: [(Double, String, String)]
    ) -> LyricDocument {
        var lines: [LyricLine] = []
        for (idx, item) in entries.enumerated() {
            let parts = item.1.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            let span: Double = (idx + 1 < entries.count) ? max(2.8, entries[idx + 1].0 - item.0 - 0.5) : 4.2
            let wordDur = span / Double(max(1, parts.count))
            let segments = parts.enumerated().map { wIdx, word in
                (wIdx + 1 < parts.count ? "\(word) " : word, wordDur)
            }
            lines.append(makeWordLine(
                id: "\(track.id)_\(idx)",
                start: item.0,
                translation: item.2,
                segments: segments
            ))
        }
        for idx in lines.indices {
            if idx + 1 < lines.count {
                lines[idx].endTime = min(lines[idx + 1].startTime, max(lines[idx].endTime, lines[idx].startTime + 2.5))
            } else {
                lines[idx].endTime = min(track.duration, lines[idx].startTime + 4.8)
            }
        }
        return LyricDocument(
            trackKey: track.cacheKey,
            source: .demo,
            sourceLabel: "内置逐字双语演示",
            lines: lines,
            offsetFromFile: 0,
            isSynced: true
        )
    }

    private static func makeWordLine(
        id: String,
        start: Double,
        translation: String,
        segments: [(String, Double)]
    ) -> LyricLine {
        var cursor = start
        var words: [LyricWord] = []
        var fullText = ""
        for (text, duration) in segments {
            words.append(LyricWord(startTime: cursor, duration: duration, text: text))
            cursor += duration
            fullText += text
        }
        return LyricLine(
            id: id,
            startTime: start,
            endTime: cursor,
            text: fullText,
            translation: translation,
            words: words
        )
    }

    @MainActor
    public static func generateDemoArtwork(for trackID: String? = nil, size: CGFloat = 512) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        defer { image.unlockFocus() }

        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        let paletteColors: ([NSColor], [(CGPoint, CGFloat, NSColor)])
        switch trackID {
        case "lumilyric:demo:amber_rain":
            paletteColors = (
                [
                    NSColor(srgbRed: 0.22, green: 0.11, blue: 0.08, alpha: 1.0),
                    NSColor(srgbRed: 0.48, green: 0.24, blue: 0.10, alpha: 1.0),
                    NSColor(srgbRed: 0.28, green: 0.15, blue: 0.18, alpha: 1.0)
                ],
                [
                    (CGPoint(x: size * 0.25, y: size * 0.72), size * 0.54, NSColor(srgbRed: 1.0, green: 0.68, blue: 0.24, alpha: 0.70)),
                    (CGPoint(x: size * 0.78, y: size * 0.30), size * 0.54, NSColor(srgbRed: 0.96, green: 0.42, blue: 0.30, alpha: 0.58))
                ]
            )
        case "lumilyric:demo:neon_drift":
            paletteColors = (
                [
                    NSColor(srgbRed: 0.04, green: 0.08, blue: 0.20, alpha: 1.0),
                    NSColor(srgbRed: 0.08, green: 0.24, blue: 0.42, alpha: 1.0),
                    NSColor(srgbRed: 0.24, green: 0.09, blue: 0.38, alpha: 1.0)
                ],
                [
                    (CGPoint(x: size * 0.26, y: size * 0.74), size * 0.52, NSColor(srgbRed: 0.14, green: 0.94, blue: 0.92, alpha: 0.68)),
                    (CGPoint(x: size * 0.78, y: size * 0.30), size * 0.56, NSColor(srgbRed: 0.92, green: 0.30, blue: 0.96, alpha: 0.60))
                ]
            )
        case "lumilyric:demo:morning_glass":
            paletteColors = (
                [
                    NSColor(srgbRed: 0.14, green: 0.26, blue: 0.38, alpha: 1.0),
                    NSColor(srgbRed: 0.24, green: 0.44, blue: 0.54, alpha: 1.0),
                    NSColor(srgbRed: 0.20, green: 0.32, blue: 0.46, alpha: 1.0)
                ],
                [
                    (CGPoint(x: size * 0.28, y: size * 0.74), size * 0.55, NSColor(srgbRed: 0.62, green: 0.92, blue: 0.96, alpha: 0.65)),
                    (CGPoint(x: size * 0.76, y: size * 0.28), size * 0.52, NSColor(srgbRed: 0.72, green: 0.80, blue: 1.0, alpha: 0.58))
                ]
            )
        default:
            paletteColors = (
                [
                    NSColor(srgbRed: 0.09, green: 0.11, blue: 0.27, alpha: 1.0),
                    NSColor(srgbRed: 0.25, green: 0.16, blue: 0.48, alpha: 1.0),
                    NSColor(srgbRed: 0.11, green: 0.34, blue: 0.56, alpha: 1.0)
                ],
                [
                    (CGPoint(x: size * 0.24, y: size * 0.74), size * 0.52, NSColor(srgbRed: 0.98, green: 0.36, blue: 0.65, alpha: 0.68)),
                    (CGPoint(x: size * 0.78, y: size * 0.30), size * 0.58, NSColor(srgbRed: 0.24, green: 0.85, blue: 0.94, alpha: 0.62)),
                    (CGPoint(x: size * 0.56, y: size * 0.66), size * 0.42, NSColor(srgbRed: 0.58, green: 0.45, blue: 0.98, alpha: 0.55))
                ]
            )
        }

        let baseGradient = NSGradient(colors: paletteColors.0)
        baseGradient?.draw(in: rect, angle: -42)

        for (center, radius, color) in paletteColors.1 {
            let radial = NSGradient(starting: color, ending: color.withAlphaComponent(0.0))
            let orbRect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            radial?.draw(in: orbRect, relativeCenterPosition: .zero)
        }

        // Subtle luminous soundwave rings
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            for idx in 0..<3 {
                let r = size * (0.19 + CGFloat(idx) * 0.085)
                let ringRect = CGRect(x: size * 0.5 - r, y: size * 0.5 - r, width: r * 2, height: r * 2)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24 - CGFloat(idx) * 0.06).cgColor)
                ctx.setLineWidth(size * 0.008)
                ctx.strokeEllipse(in: ringRect)
            }

            // Center glowing note emblem
            let badgeR = size * 0.15
            let badgeRect = CGRect(x: size * 0.5 - badgeR, y: size * 0.5 - badgeR, width: badgeR * 2, height: badgeR * 2)
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.16).cgColor)
            ctx.fillEllipse(in: badgeRect)

            // Draw minimalist music bars inside the circle
            let barHeights: [CGFloat] = [0.065, 0.115, 0.085, 0.135, 0.075]
            let barW = size * 0.018
            let gap = size * 0.014
            let totalW = CGFloat(barHeights.count) * barW + CGFloat(barHeights.count - 1) * gap
            let startX = size * 0.5 - totalW * 0.5
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
            for (i, hRatio) in barHeights.enumerated() {
                let h = size * hRatio
                let x = startX + CGFloat(i) * (barW + gap)
                let y = size * 0.5 - h * 0.5
                let path = CGPath(roundedRect: CGRect(x: x, y: y, width: barW, height: h), cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
            }
            ctx.restoreGState()
        }

        return image
    }
}
