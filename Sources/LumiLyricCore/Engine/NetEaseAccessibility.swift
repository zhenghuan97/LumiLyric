import AppKit
import ApplicationServices
import QuartzCore

/// PID-scoped controls and fallback metadata for NetEase Music.
enum NetEaseAccessibility {
    enum Command: Equatable, Sendable {
        case toggle, pause, next, previous, seek(Double)
    }

    static func observe(pid: pid_t, context: UnsafeMutableRawPointer, callback: AXObserverCallback) -> AXObserver? {
        guard let application = application(pid) else { return nil }
        var observer: AXObserver?
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return nil }
        for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] {
            AXObserverAddNotification(observer, application, name as CFString, context)
        }
        if let controls = controls(application), let toggle = find(controls, titles: playTitles.union(pauseTitles)) {
            AXObserverAddNotification(observer, toggle, kAXTitleChangedNotification as CFString, context)
        }
        return observer
    }

    static func sample(pid: pid_t, previous: SpotifySnapshot?) -> SpotifySnapshot? {
        guard let application = application(pid), let controls = controls(application),
              let toggle = find(controls, titles: playTitles.union(pauseTitles)),
              let action = value(toggle, kAXTitleAttribute) as? String else { return nil }
        let windows = value(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
        guard let window = windows.first(where: { node in
            (value(node, kAXTitleAttribute) as? String).flatMap(parseWindowTitle) != nil
        }), let title = value(window, kAXTitleAttribute) as? String,
              let (song, artist) = parseWindowTitle(title) else { return nil }

        let now = CACurrentMediaTime()
        let playing = pauseTitles.contains(action)
        let trackID = NetEaseSamplingPolicy.trackID(title: song, artist: artist)
        let elapsed: Double
        if let previous, previous.track?.id == trackID {
            elapsed = previous.position + (previous.status == .playing ? max(0, now - previous.sampledAt) : 0)
        } else {
            elapsed = 0
        }

        let slider = progressSlider(in: window)
        let duration = slider.flatMap { number($0, kAXMaxValueAttribute) }
            ?? (previous?.track?.id == trackID ? previous?.track?.duration : nil) ?? 0
        let progress = slider.flatMap { number($0, kAXValueAttribute) } ?? elapsed
        var track = TrackInfo(id: trackID, title: song, artist: artist, album: previous?.track?.id == trackID ? previous?.track?.album ?? "" : "", duration: duration, source: .neteaseMusic)
        let legacyID = "neteaseMusic:\(artist):\(song)"
        let previousIDs = previous?.track?.id == trackID ? previous?.track?.legacyTrackIDs ?? [] : []
        track.legacyTrackIDs = previousIDs.contains(legacyID) ? previousIDs : previousIDs + [legacyID]
        return .init(status: playing ? .playing : .paused, track: track, position: progress, sampledAt: now)
    }

    static func perform(_ command: Command, pid: pid_t) {
        guard let application = application(pid) else { return }
        switch command {
        case .seek(let time):
            let windows = value(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
            guard let slider = windows.lazy.compactMap({ progressSlider(in: $0) }).first,
                  let maximum = number(slider, kAXMaxValueAttribute) else { return }
            let position = min(max(0, time), maximum)
            AXUIElementSetAttributeValue(slider, kAXValueAttribute as CFString, NSNumber(value: position))
        case .toggle, .pause, .next, .previous:
            guard let controls = controls(application) else { return }
            let titles: Set<String>
            switch command {
            case .pause: titles = pauseTitles
            case .toggle: titles = playTitles.union(pauseTitles)
            case .next: titles = ["下一个", "下一首", "Next", "Next Track"]
            case .previous: titles = ["上一个", "上一首", "Previous", "Previous Track"]
            case .seek: return
            }
            guard let item = find(controls, titles: titles) else { return }
            AXUIElementPerformAction(item, kAXPressAction as CFString)
        }
    }

    private static let playTitles: Set<String> = ["播放", "Play"]
    private static let pauseTitles: Set<String> = ["暂停", "Pause"]

    private static func application(_ pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.3)
        return application
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func controls(_ application: AXUIElement) -> [AXUIElement]? {
        guard let menuBar = value(application, kAXMenuBarAttribute), CFGetTypeID(menuBar) == AXUIElementGetTypeID(),
              let group = find(children(menuBar as! AXUIElement), titles: ["控制", "Control", "Controls"]),
              let menu = children(group).first else { return nil }
        return children(menu)
    }

    private static func find(_ elements: [AXUIElement], titles: Set<String>) -> AXUIElement? {
        elements.first { node in
            guard let title = value(node, kAXTitleAttribute) as? String else { return false }
            return titles.contains(title)
        }
    }

    private static func number(_ element: AXUIElement, _ attribute: String) -> Double? {
        guard let number = value(element, attribute) as? NSNumber, number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    static func parseWindowTitle(_ title: String) -> (String, String)? {
        var title = title
        for suffix in [" - 网易云音乐", " - NetEase Music", " - NetEase Cloud Music"] where title.hasSuffix(suffix) {
            title.removeLast(suffix.count)
            break
        }
        for separator in [" - ", " — ", " – "] {
            guard let range = title.range(of: separator, options: .backwards) else { continue }
            let song = title[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = title[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !song.isEmpty, !artist.isEmpty,
                  !["网易云音乐", "NetEase Music", "NetEase Cloud Music"].contains(artist) else { continue }
            return (song, artist)
        }
        return nil
    }

    private static func progressSlider(in window: AXUIElement) -> AXUIElement? {
        var level = [window]
        var remaining = 100
        let labels: Set<String> = ["播放进度", "进度条", "Playback progress", "Playback position"]
        for _ in 0..<10 {
            guard !level.isEmpty, remaining > 0 else { break }
            var next: [AXUIElement] = []
            for element in level.prefix(remaining) {
                remaining -= 1
                if value(element, kAXRoleAttribute) as? String == kAXSliderRole,
                   [kAXTitleAttribute, kAXDescriptionAttribute].contains(where: {
                       (value(element, $0) as? String).map(labels.contains) == true
                   }),
                   number(element, kAXMinValueAttribute) == 0,
                   let maximum = number(element, kAXMaxValueAttribute), maximum > 2 {
                    return element
                }
                if next.count < remaining { next.append(contentsOf: children(element).prefix(remaining - next.count)) }
            }
            level = next
        }
        return nil
    }
}

