import Foundation
import QuartzCore

public enum SleepTimerPreset: Equatable, Sendable {
    case afterCurrentTrack
    case minutes(Int)

    public var displayName: String {
        switch self {
        case .afterCurrentTrack: return "播完当前歌曲"
        case .minutes(let m): return "\(m) 分钟后暂停"
        }
    }
}

public enum SleepTimerMode: Equatable, Sendable {
    case inactive
    case afterCurrentTrack(trackID: String)
    case countdown(endTime: TimeInterval)
}

public enum SleepTimerMath {
    /// Returns a smooth fade multiplier in `0.05...1.0` during the final `fadeDuration` seconds before pause.
    public static func fadeFactor(remainingSeconds: Double, fadeDuration: Double = 8.0) -> Double {
        guard fadeDuration > 0 else { return 1.0 }
        if remainingSeconds >= fadeDuration { return 1.0 }
        if remainingSeconds <= 0 { return 0.05 }
        let ratio = remainingSeconds / fadeDuration
        // Gentle ease-in-out cosine ramp for natural audio fade
        let eased = 0.5 - 0.5 * cos(ratio * .pi)
        return 0.05 + 0.95 * eased
    }

    public static func formattedRemaining(_ seconds: Double) -> String {
        let total = max(0, Int(ceil(seconds)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

@MainActor
public final class SleepTimerController: ObservableObject {
    @Published public private(set) var mode: SleepTimerMode = .inactive
    @Published public private(set) var remainingSeconds: Double = 0

    public var onTriggerPause: (() -> Void)?
    var audio: AudioDeviceManager?
    var canFadePlayback: () -> Bool = { false }

    private struct Fade {
        let original: AudioVolumeSnapshot
        var lastLevels: [AudioProperty: Double]
        var requestedLevels: [AudioProperty: Double] = [:]

        func owns(_ levels: [AudioProperty: Double]) -> Bool {
            // A driver may return the previous value until its listener fires. Account
            // for the Float32 conversion of our request as well as synchronous readback.
            levels == lastLevels || (levels.count == requestedLevels.count && levels.allSatisfy { key, value in
                requestedLevels[key].map { Float($0) == Float(value) } ?? false
            })
        }
    }

    private var timer: Timer?
    private var pendingRestore: Fade?
    private var fadeInterrupted = false
    private var trackGapTask: Task<Void, Never>?
    private var restoreVolumeTask: Task<Void, Never>?

    public init() {}

    public var isActive: Bool {
        mode != .inactive
    }

    var hasPendingRestore: Bool { pendingRestore != nil }

    public var badgeText: String? {
        switch mode {
        case .inactive:
            return nil
        case .afterCurrentTrack:
            return "播完本曲"
        case .countdown:
            return SleepTimerMath.formattedRemaining(remainingSeconds)
        }
    }

    public var cancellationTitle: String {
        switch mode {
        case .inactive: return "取消定时"
        case .afterCurrentTrack: return "取消定时（播完当前歌曲后暂停）"
        case .countdown: return "取消定时（剩余 \(SleepTimerMath.formattedRemaining(remainingSeconds))）"
        }
    }

    public func start(preset: SleepTimerPreset, currentTrackID: String?, now: TimeInterval = CACurrentMediaTime()) {
        cancel(restoreVolume: true)
        switch preset {
        case .afterCurrentTrack:
            guard let trackID = currentTrackID, !trackID.isEmpty else { return }
            mode = .afterCurrentTrack(trackID: trackID)
            remainingSeconds = 0
        case .minutes(let mins):
            let clamped = max(1, mins)
            let duration = TimeInterval(clamped * 60)
            mode = .countdown(endTime: now + duration)
            remainingSeconds = duration
            startTickTimer()
        }
    }

    public func cancel(restoreVolume: Bool = true) {
        timer?.invalidate()
        timer = nil
        if restoreVolume {
            restoreFade()
        } else {
            pendingRestore = nil
        }
        restoreVolumeTask?.cancel()
        restoreVolumeTask = nil
        trackGapTask?.cancel()
        trackGapTask = nil
        fadeInterrupted = pendingRestore != nil
        mode = .inactive
        remainingSeconds = 0
    }

    public func handleTrackChanged(newTrackID: String?) {
        guard case .afterCurrentTrack(let targetTrackID) = mode else { return }
        guard let newTrackID, !newTrackID.isEmpty else {
            // Metadata can disappear between songs. A prolonged stop should disarm silently.
            if trackGapTask == nil {
                trackGapTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(6.5)) } catch { return }
                    self?.cancel()
                }
            }
            return
        }
        trackGapTask?.cancel()
        trackGapTask = nil
        if newTrackID != targetTrackID { finishCurrentTrack() }
    }

    func finishCurrentTrack() {
        guard case .afterCurrentTrack = mode else { return }
        cancel()
        onTriggerPause?()
    }

    /// Exposed for deterministic unit testing of countdown ticks & fade-out.
    public func step(now: TimeInterval) {
        guard case .countdown(let endTime) = mode else { return }
        let left = max(0, endTime - now)
        remainingSeconds = left

        if left <= 8.0 && left > 0 {
            fade(remaining: left)
        }
        if left <= 0.05 { finishCountdown() }
    }

    private func fade(remaining: TimeInterval) {
        guard !fadeInterrupted, let audio else { return }
        guard canFadePlayback() else {
            if pendingRestore != nil {
                fadeInterrupted = true
                restoreFade()
            }
            return
        }
        let current = audio.currentVolumeSnapshot()
        let fade = pendingRestore ?? Fade(original: current, lastLevels: current.levels)
        guard current.deviceID == fade.original.deviceID, current.canAdjust,
              !current.isMuted, !fade.original.isMuted, fade.owns(current.levels) else {
            // Never start a second fade on a new output, undo a manual adjustment, or lift mute.
            fadeInterrupted = true
            restoreFade()
            return
        }
        let factor = SleepTimerMath.fadeFactor(remainingSeconds: remaining)
        let target = fade.original.levels.mapValues { $0 * factor }
        guard target != current.levels else {
            pendingRestore = fade
            return
        }
        let success = audio.writeLevels(target, on: current.deviceID)
        let actual = audio.readSnapshot(for: current.deviceID)
        pendingRestore = Fade(original: fade.original, lastLevels: actual.canAdjust ? actual.levels : target,
                              requestedLevels: target)
        if !success {
            fadeInterrupted = true
            restoreFade()
        }
    }

    private func restoreFade() {
        guard let fade = pendingRestore, let audio else { return }
        guard !fade.requestedLevels.isEmpty else {
            pendingRestore = nil
            return
        }
        let id = fade.original.deviceID
        let current = audio.readSnapshot(for: id)
        guard current.canAdjust else { return }
        // The timer never writes mute. A mute applied during fade must also stay in effect.
        guard fade.owns(current.levels) else {
            pendingRestore = nil // A later user volume change wins.
            return
        }
        if audio.writeLevels(fade.original.levels, on: id) {
            pendingRestore = nil
        } else {
            let actual = audio.readSnapshot(for: id)
            if actual.canAdjust { pendingRestore?.lastLevels = actual.levels }
        }
    }

    private func finishCountdown() {
        timer?.invalidate()
        timer = nil
        mode = .inactive
        remainingSeconds = 0
        if pendingRestore != nil {
            restoreVolumeTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
                self?.restoreFade()
                self?.restoreVolumeTask = nil
            }
        }
        onTriggerPause?()
    }

    private func startTickTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.step(now: CACurrentMediaTime())
            }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
