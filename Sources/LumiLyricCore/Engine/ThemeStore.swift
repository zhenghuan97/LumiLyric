import AppKit
import Combine
import Foundation

@MainActor
public final class ThemeStore: ObservableObject {
    @Published public var config: ThemeConfig {
        didSet {
            if config != oldValue {
                scheduleSaveConfig()
            }
        }
    }

    @Published public private(set) var trackOffsets: [String: Double] = [:]

    let defaults: UserDefaults
    private let configKey: String
    private let offsetsKey: String
    private let saveDebounceInterval: TimeInterval
    private var pendingSaveWorkItem: DispatchWorkItem?
    private(set) var persistedWriteCount: Int = 0

    public init(
        userDefaults: UserDefaults = .standard,
        configKey: String = "com.zhenghuan.LumiLyric.themeConfig.v1",
        offsetsKey: String = "com.zhenghuan.LumiLyric.trackOffsets.v1",
        saveDebounceInterval: TimeInterval = 0.25
    ) {
        self.defaults = userDefaults
        self.configKey = configKey
        self.offsetsKey = offsetsKey
        self.saveDebounceInterval = max(0, saveDebounceInterval)

        if let data = defaults.data(forKey: configKey),
           var decoded = try? JSONDecoder().decode(ThemeConfig.self, from: data) {
            decoded.primaryFontSize = min(max(decoded.primaryFontSize, 18), 40)
            decoded.translationFontSize = min(max(decoded.translationFontSize, 11), 24)
            decoded.enableSpotifySource = decoded.enableSpotifySource ?? true
            decoded.enableAppleMusicSource = decoded.enableAppleMusicSource ?? true
            decoded.enableNetEaseSource = decoded.enableNetEaseSource ?? true
            decoded.showRomanization = decoded.showRomanization ?? false
            decoded.convertTraditionalToSimplified = decoded.convertTraditionalToSimplified ?? false
            self.config = decoded
        } else {
            self.config = ThemeConfig.preset(.minimalSubtitle)
        }

        if let offsetData = defaults.data(forKey: offsetsKey),
           let decodedOffsets = try? JSONDecoder().decode([String: Double].self, from: offsetData) {
            self.trackOffsets = decodedOffsets
        }
    }

    public func applyPreset(_ presetID: ThemePresetID) {
        var next = ThemeConfig.preset(presetID)
        next.floatingAnchor = config.floatingAnchor
        next.floatingRelativeOrigin = config.floatingRelativeOrigin
        next.floatingScreenID = config.floatingScreenID
        next.subtitleMaxWidth = config.subtitleMaxWidth
        next.vinylWidth = config.vinylWidth
        if config.resolvedFloatingStyle == .vinylMini { next.floatingStyle = .vinylMini }
        next.hoverRevealControls = config.hoverRevealControls
        next.notchLiveUpdates = config.notchLiveUpdates
        next.notchIslandPinned = config.notchIslandPinned
        next.notchShowNextLine = config.notchShowNextLine
        next.notchCompactLyricEnabled = config.notchCompactLyricEnabled
        next.menuBarFollowScroll = config.menuBarFollowScroll
        next.showFloatingInFullScreen = config.showFloatingInFullScreen
        next.showNextLine = config.showNextLine
        next.previewBackdrop = config.previewBackdrop
        // Flagship presets are defined by their text effect; legacy presets keep the user's choice.
        if !presetID.isFlagship {
            next.textEffect = config.textEffect
        }
        next.autoContrastBackdrop = config.autoContrastBackdrop
        next.inkOverride = config.inkOverride
        next.showInterludeDots = config.showInterludeDots
        // Preserve user's workspace placement, display modes, and system preferences
        next.showFloatingWindow = config.showFloatingWindow
        next.showMenuBarLyrics = config.showMenuBarLyrics
        next.showNotchPill = config.showNotchPill
        next.menuBarMaxWidth = config.menuBarMaxWidth
        next.floatingClickThrough = config.floatingClickThrough
        next.floatingAlwaysOnTop = config.floatingAlwaysOnTop
        next.floatingWidth = config.floatingWidth
        next.floatingOriginX = config.floatingOriginX
        next.floatingOriginY = config.floatingOriginY
        next.launchAtLogin = config.launchAtLogin
        next.globalHotkeysEnabled = config.globalHotkeysEnabled
        next.enableSpotifySource = config.enableSpotifySource
        next.enableAppleMusicSource = config.enableAppleMusicSource
        next.enableNetEaseSource = config.enableNetEaseSource
        next.showRomanization = config.showRomanization
        next.convertTraditionalToSimplified = config.convertTraditionalToSimplified
        next.autoHideInstrumental = config.autoHideInstrumental
        next.excludedAppBundleIDs = config.excludedAppBundleIDs
        config = next
    }

    public func flushPendingSave() {
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        saveConfigNow()
    }

    public func resetToDefault() {
        applyPreset(.minimalSubtitle)
    }

    public func offset(for trackID: String?) -> Double {
        guard let trackID, !trackID.isEmpty else { return 0 }
        return trackOffsets[trackID] ?? 0
    }

    func restoreOffset(for track: TrackInfo?) -> Double {
        guard let track else { return 0 }
        if let offset = trackOffsets[track.id] { return offset }
        let legacyIDs = track.legacyTrackIDs ?? []
        guard let legacy = legacyIDs.lazy.compactMap({ self.trackOffsets[$0] }).first else { return 0 }
        trackOffsets[track.id] = legacy
        for id in legacyIDs { trackOffsets.removeValue(forKey: id) }
        saveOffsets()
        return legacy
    }

    public func adjustOffset(for trackID: String?, delta: Double) {
        guard let trackID, !trackID.isEmpty else { return }
        let raw = (trackOffsets[trackID] ?? 0) + delta
        let clamped = min(max(raw, -15.0), 15.0)
        let rounded = (clamped * 20.0).rounded() / 20.0
        if abs(rounded) < 0.001 {
            trackOffsets.removeValue(forKey: trackID)
        } else {
            trackOffsets[trackID] = rounded
        }
        saveOffsets()
    }

    func resetOffset(for track: TrackInfo) {
        for id in track.legacyTrackIDs ?? [] { trackOffsets.removeValue(forKey: id) }
        setOffset(for: track.id, value: 0)
    }

    public func setOffset(for trackID: String?, value: Double) {
        guard let trackID, !trackID.isEmpty else { return }
        let clamped = min(max(value, -15.0), 15.0)
        let rounded = (clamped * 20.0).rounded() / 20.0
        if abs(rounded) < 0.001 {
            trackOffsets.removeValue(forKey: trackID)
        } else {
            trackOffsets[trackID] = rounded
        }
        saveOffsets()
    }

    public func saveFloatingPosition(origin: CGPoint, width: CGFloat) {
        var updated = config
        updated.floatingOriginX = Double(origin.x)
        updated.floatingOriginY = Double(origin.y)
        let bounds = ThemeConfig.floatingWidthRange
        updated.floatingWidth = min(max(Double(width), bounds.lowerBound), bounds.upperBound)
        if updated != config {
            config = updated
        }
    }

    public static var installedFontFamilies: [String] {
        NSFontManager.shared.availableFontFamilies.sorted()
    }

    private func scheduleSaveConfig() {
        pendingSaveWorkItem?.cancel()
        if saveDebounceInterval <= 0 {
            pendingSaveWorkItem = nil
            saveConfigNow()
            return
        }
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingSaveWorkItem = nil
                self?.saveConfigNow()
            }
        }
        pendingSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + saveDebounceInterval, execute: workItem)
    }

    private func saveConfigNow() {
        guard let data = try? JSONEncoder().encode(config) else { return }
        defaults.set(data, forKey: configKey)
        persistedWriteCount += 1
    }

    private func saveOffsets() {
        guard let data = try? JSONEncoder().encode(trackOffsets) else { return }
        defaults.set(data, forKey: offsetsKey)
    }
}
