import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

public enum LyricPosterStyle: String, CaseIterable, Identifiable {
    case aurora, midnightVinyl, frostCard

    public var id: Self { self }
    public var title: String {
        switch self {
        case .aurora: "极光弥散"
        case .midnightVinyl: "暗夜黑胶"
        case .frostCard: "霜白明信片"
        }
    }
}

public enum LyricPosterPolicy {
    public static func selection(anchor: Int, endpoint: Int, lineCount: Int) -> ClosedRange<Int>? {
        guard lineCount > 0 else { return nil }
        let start = min(max(0, anchor), lineCount - 1)
        let end = min(max(max(0, start - 3), endpoint), min(lineCount - 1, start + 3))
        return min(start, end)...max(start, end)
    }

    public static func updatedSelection(current: ClosedRange<Int>, tapped: Int, lineCount: Int) -> ClosedRange<Int>? {
        guard let current = selection(anchor: current.lowerBound, endpoint: current.upperBound, lineCount: lineCount) else {
            return nil
        }
        let tapped = min(max(0, tapped), lineCount - 1)
        if tapped < current.lowerBound {
            return tapped...(tapped + min(3, current.upperBound - tapped))
        }
        if tapped > current.upperBound {
            return (tapped - min(3, tapped - current.lowerBound))...tapped
        }
        if tapped == current.lowerBound || tapped == current.upperBound {
            return tapped...tapped
        }
        let leading = tapped - current.lowerBound
        let trailing = current.upperBound - tapped
        return leading >= trailing ? current.lowerBound...tapped : tapped...current.upperBound
    }

    public static func safeFilename(title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?*<>|\"").union(.controlCharacters)
        let filtered = title.components(separatedBy: forbidden).joined(separator: " ")
        let cleaned = filtered.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var stem = ""
        var byteCount = 0
        for character in cleaned.prefix(60) {
            byteCount += String(character).utf8.count
            guard byteCount <= 220 else { break }
            stem.append(character)
        }
        return "\(stem.isEmpty ? "歌词海报" : stem) - LumiLyric.png"
    }

    public static func fontSize(lineCount: Int) -> CGFloat {
        [58, 46, 37, 31][min(4, max(1, lineCount)) - 1]
    }
}

struct LyricPosterContent {
    let title: String
    let artist: String
    let artwork: NSImage?
    let palette: ArtworkPalette
    let lines: [LyricLine]
}

struct LyricPoster: View {
    static let size = CGSize(width: 540, height: 720)
    let content: LyricPosterContent
    let style: LyricPosterStyle
    let showTranslation: Bool

    private var frost: Bool { style == .frostCard }
    private var ink: Color { frost ? Color(red: 0.10, green: 0.12, blue: 0.15) : Color(red: 1, green: 0.96, blue: 0.90) }
    private var accent: Color {
        switch style {
        case .aurora: .white.opacity(0.72)
        case .midnightVinyl: Color(red: 0.89, green: 0.73, blue: 0.48)
        case .frostCard: Color(red: 0.32, green: 0.38, blue: 0.46)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                cover
                VStack(alignment: .leading, spacing: 6) {
                    Text(content.title).font(.system(size: 21, weight: .semibold)).foregroundStyle(ink)
                    Text(content.artist).font(.system(size: 15, weight: .medium)).foregroundStyle(accent)
                }
                .lineLimit(2)
            }
            .frame(height: 94, alignment: .leading)

            lyrics
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            Rectangle().fill(accent.opacity(0.35)).frame(height: 0.5)
            Label("LumiLyric", systemImage: "music.note")
                .font(.system(size: 13, weight: .semibold))
                .tracking(1.4)
                .foregroundStyle(accent)
                .padding(.top, 19)
        }
        .padding(.horizontal, 48)
        .padding(.vertical, 48)
        .frame(width: Self.size.width, height: Self.size.height)
        .background { background }
        .clipped()
        .environment(\.colorScheme, frost ? .light : .dark)
    }

    private var lyrics: some View {
        let size = LyricPosterPolicy.fontSize(lineCount: content.lines.count)
        return ViewThatFits(in: .vertical) {
            verses(size)
            verses(size * 0.84)
            verses(size * 0.68)
            verses(size * 0.50)
            verses(size * 0.34)
            GeometryReader { proxy in
                // Preserve even unusually long pasted lines by scaling the complete block.
                let minimum: CGFloat = 9
                let height = measuredHeight(size: minimum, width: proxy.size.width)
                let scale = min(1, proxy.size.height / max(1, height))
                verses(minimum)
                    .frame(width: proxy.size.width, alignment: .leading)
                    .scaleEffect(scale, anchor: .leading)
                    .frame(height: proxy.size.height, alignment: .leading)
            }
        }
    }

    private func verses(_ size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: size * 0.48) {
            ForEach(Array(content.lines.enumerated()), id: \.offset) { _, line in
                VStack(alignment: .leading, spacing: size * 0.16) {
                    Text(line.text)
                        .font(.system(size: size, weight: .semibold))
                        .tracking(-size * 0.027)
                        .foregroundStyle(ink)
                    if showTranslation, let translation = line.translation, !translation.isEmpty {
                        Text(translation)
                            .font(.system(size: size * 0.52, weight: .medium))
                            .foregroundStyle(accent)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func measuredHeight(size: CGFloat, width: CGFloat) -> CGFloat {
        func height(_ text: String, size: CGFloat) -> CGFloat {
            (text as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)]
            ).height
        }
        return content.lines.reduce(CGFloat.zero) { total, line in
            total + height(line.text, size: size) + size * 0.65
                + (showTranslation ? line.translation.map { height($0, size: size * 0.52) } ?? 0 : 0)
        } * 1.2
    }

    private var cover: some View {
        ZStack {
            LinearGradient(colors: [content.palette.primary.color, content.palette.secondary.color],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let artwork = content.artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").font(.system(size: 34, weight: .light)).foregroundStyle(.white)
            }
        }
        .frame(width: 82, height: 82)
        .clipShape(.rect(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.52), lineWidth: 0.5) }
        .shadow(color: content.palette.primary.color.opacity(frost ? 0.30 : 0.58), radius: 16, y: 8)
    }

    @ViewBuilder private var background: some View {
        switch style {
        case .aurora:
            ZStack {
                Color(red: 0.07, green: 0.085, blue: 0.15)
                FluidAuroraBackground(palette: content.palette, animating: false, intensity: 1)
                RadialGradient(colors: [.clear, .black.opacity(0.42)], center: .center, startRadius: 80, endRadius: 525)
                LinearGradient(colors: [.black.opacity(0.08), .black.opacity(0.48)],
                               startPoint: .top, endPoint: .bottom)
            }
        case .midnightVinyl:
            LinearGradient(colors: [Color(red: 0.13, green: 0.115, blue: 0.12), .black],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
                .overlay(alignment: .topTrailing) {
                    VinylGrooves(tint: accent.opacity(0.22), grooveCount: 14)
                        .frame(width: 380, height: 380).offset(x: 145, y: -140)
                }
        case .frostCard:
            LinearGradient(colors: [.white, Color(red: 0.88, green: 0.92, blue: 0.96)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay {
                    RadialGradient(colors: [content.palette.secondary.color.opacity(0.14), .clear],
                                   center: .bottomTrailing, startRadius: 0, endRadius: 350)
                }
        }
    }
}

@MainActor
public enum LyricShareCardExporter {
    static func png(content: LyricPosterContent, style: LyricPosterStyle, showTranslation: Bool) -> Data? {
        opaquePNG(LyricPoster(content: content, style: style, showTranslation: showTranslation))
    }

    static func opaquePNG<Content: View>(_ content: Content) -> Data? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.isOpaque = true
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static func writePNG(_ png: Data, to board: NSPasteboard) -> Bool {
        guard let image = NSImage(data: png), let tiff = image.tiffRepresentation else { return false }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setData(tiff, forType: .tiff)
        board.clearContents()
        return board.writeObjects([item])
    }

    static func present(viewModel: LyricsViewModel, index: Int?) {
        guard viewModel.currentTrack != nil, let document = viewModel.displayLyrics else { return }
        let indexed = document.lines.enumerated().filter { PlaybackTimeline.hasLyricText($0.element.text) }
        guard !indexed.isEmpty else { return }
        let requested = index ?? viewModel.timeline.displayLineIndex(in: document.lines, at: CACurrentMediaTime()) ?? 0
        let anchor = indexed.firstIndex { $0.offset >= requested } ?? indexed.count - 1
        let content = LyricPosterContent(title: viewModel.displayTitle,
                                        artist: viewModel.displayArtist,
                                        artwork: viewModel.artworkManager.currentImage,
                                        palette: viewModel.artworkManager.palette, lines: indexed.map(\.element))
        PosterWindow.open(content: content, anchor: anchor, showTranslation: viewModel.themeStore.config.showTranslation)
    }

    public static func present(quote: SavedLyricQuote) {
        let line = LyricLine(
            startTime: 0,
            endTime: 1,
            text: quote.text,
            translation: quote.translation,
            romanization: quote.romanization
        )
        let content = LyricPosterContent(
            title: quote.trackTitle.isEmpty ? "收藏歌词" : quote.trackTitle,
            artist: quote.artist,
            artwork: nil,
            palette: .default,
            lines: [line]
        )
        PosterWindow.open(content: content, anchor: 0, showTranslation: quote.translation?.isEmpty == false)
    }
}

@MainActor
private final class PosterWindow: NSObject, NSWindowDelegate {
    private static var active: PosterWindow?
    private let window: NSWindow

    static func open(content: LyricPosterContent, anchor: Int, showTranslation: Bool) {
        active?.window.close()
        let controller = PosterWindow(content: content, anchor: anchor, showTranslation: showTranslation)
        active = controller
        NSApp.activate()
        controller.window.makeKeyAndOrderFront(nil)
    }

    private init(content: LyricPosterContent, anchor: Int, showTranslation: Bool) {
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 580),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "生成歌词海报"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: PosterEditor(
            content: content, anchor: anchor, showTranslation: showTranslation
        ))
        window.center()
    }

    func windowWillClose(_ notification: Notification) {
        if Self.active === self { Self.active = nil }
    }
}

struct PosterEditor: View {
    let content: LyricPosterContent
    let anchor: Int
    @State private var selection: ClosedRange<Int>
    @State private var style: LyricPosterStyle = .aurora
    @State private var showTranslation: Bool
    @State private var feedback: String?

    init(content: LyricPosterContent, anchor: Int, showTranslation: Bool) {
        self.content = content
        self.anchor = anchor
        _selection = State(initialValue: anchor...anchor)
        _showTranslation = State(initialValue: showTranslation)
    }

    private var selectedContent: LyricPosterContent {
        LyricPosterContent(title: content.title, artist: content.artist, artwork: content.artwork,
                          palette: content.palette, lines: Array(content.lines[selection]))
    }

    var body: some View {
        HStack(spacing: 0) {
            LyricPoster(content: selectedContent, style: style, showTranslation: showTranslation)
                .scaleEffect(0.66)
                .frame(width: 356.4, height: 475.2)
                .clipShape(.rect(cornerRadius: 8))
                .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
                .frame(width: 410, height: 580)
                .background(Color(nsColor: .underPageBackgroundColor))
                .accessibilityLabel("海报预览")

            VStack(alignment: .leading, spacing: 14) {
                Picker("海报风格", selection: $style) {
                    ForEach(LyricPosterStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text("选择连续歌词 · \(selection.count)/4 句")
                    .font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(max(0, anchor - 4)...min(content.lines.count - 1, anchor + 4), id: \.self) { index in
                            Button {
                                changeSelection(index)
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: selection.contains(index) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selection.contains(index) ? Color.accentColor : .secondary)
                                    Text(content.lines[index].text).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection.contains(index) ? .isSelected : [])
                        }
                    }
                }
                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))

                Toggle("显示译文", isOn: $showTranslation)
                    .disabled(!selectedContent.lines.contains { $0.translation?.isEmpty == false })
                Text(feedback ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                HStack {
                    Button("复制到剪贴板", action: copy)
                        .buttonStyle(.borderedProminent)
                    Button("保存 PNG…", action: save)
                }
            }
            .padding(22)
            .frame(width: 350, height: 580)
        }
        .frame(width: 760, height: 580)
    }

    private func changeSelection(_ index: Int) {
        feedback = nil
        if let range = LyricPosterPolicy.updatedSelection(current: selection, tapped: index, lineCount: content.lines.count) {
            selection = range
        }
    }

    private func copy() {
        guard let png = LyricShareCardExporter.png(content: selectedContent, style: style, showTranslation: showTranslation) else {
            feedback = "海报生成失败，请重试。"
            return
        }
        feedback = LyricShareCardExporter.writePNG(png, to: .general) ? "已复制到剪贴板" : "复制失败，请重试。"
    }

    private func save() {
        guard let window = NSApp.keyWindow else { return }
        let content = selectedContent
        let exportStyle = style
        let translation = showTranslation
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = LyricPosterPolicy.safeFilename(title: content.title)
        panel.beginSheetModal(for: window) { result in
            MainActor.assumeIsolated {
                guard result == .OK, let url = panel.url else { return }
                guard let png = LyricShareCardExporter.png(content: content, style: exportStyle, showTranslation: translation) else {
                    feedback = "海报生成失败，请重试。"
                    return
                }
                do {
                    try png.write(to: url, options: .atomic)
                    feedback = "已保存 PNG"
                } catch {
                    feedback = "无法保存海报，请检查目标文件夹。"
                }
            }
        }
    }
}

