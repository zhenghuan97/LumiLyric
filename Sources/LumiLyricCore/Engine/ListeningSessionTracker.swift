import Foundation

struct ListeningPlay: Sendable {
    let track: TrackInfo
    let source: MusicPlayerSource
    let start: Date
    var seconds: Double
}

/// Pure, event-driven listening session tracker.
///
/// The tracker never creates timers or background tasks: `LyricsViewModel` forwards the existing
/// playback snapshots (event-driven updates plus the 2-second calibration timer that only runs
/// while playing). Time is injected with every `ingest` call, so all behavior is deterministic
/// and unit-testable without waiting on wall-clock time.
///
/// ## Continuous step / sleep-jump policy
/// Normal sampling happens every ~2 seconds. Two valid `.playing` samples for the same track
/// credit `delta = now - lastRecordedTimestamp` when `0 < delta <= maxContinuousStepSeconds` (15s).
/// A delta above 15s almost always means system sleep, lid close, screen lock, or the app being
/// suspended/backgrounded. In that case the entire gap is treated as an interruption: **zero**
/// seconds are credited and the baseline timestamp is reset to `now` so the next sample resumes
/// normally (the sleep duration never inflates listening time). Keeping the threshold at 15s
/// (rather than 8s) also guarantees that a legitimate 10-second cross-midnight sample such as
/// 23:59:55 → 00:00:05 is credited in full and split 5s/5s across the two days.
///
/// Non-positive deltas (duplicate or out-of-order samples) are ignored; a backwards clock jump
/// resets the baseline without crediting time.
///
/// ## Play count policy
/// A track earns one play when its uninterrupted per-track effective listening time reaches
/// 15 seconds, or the full duration when the track is shorter than 15 seconds. Pausing and
/// resuming the same track preserves the accumulated progress and never double counts. Switching
/// to another track (or stopping / demo mode) resets the progress, so switching back later can
/// earn a new play.
///
/// ## Demo mode & invalid playback
/// `isDemoMode == true`, a demo track, `status != .playing`, or `track == nil` never credits
/// time. They close the active session and call `store.flush(now:)`, which is a cheap no-op when
/// nothing is dirty (so paused polling causes zero disk writes and creates no timers).
@MainActor
public final class ListeningSessionTracker {
    /// Gaps larger than this are treated as sleep/background interruption and never credited.
    public static let maxContinuousStepSeconds: TimeInterval = 15.0
    /// Effective listening time required before a play is counted for a regular-length track.
    public static let trackPlayThresholdSeconds: TimeInterval = 15.0

    private let store: ListeningStatsStore
    private var clearGeneration: Int

    private var lastRecordedTimestamp: Date?
    private var currentTrackKey: String?
    private var currentTrackEffectiveSeconds: Double = 0
    private var hasCountedCurrentPlay = false
    private var firstCreditedStart: Date?
    private var pendingPlay: ListeningPlay?
    private var reportPlay: ((ListeningPlay, Bool) -> Void)?
    private var savedSeconds: Double = 0

    public init(store: ListeningStatsStore) {
        self.store = store
        clearGeneration = store.clearGeneration
    }

    public func ingest(
        status: PlaybackStatus,
        track: TrackInfo?,
        source: MusicPlayerSource? = nil,
        isDemoMode: Bool = false,
        now: Date = Date()
    ) {
        // Never carry pre-clear time or an already-counted play into the new history.
        if clearGeneration != store.clearGeneration {
            clearGeneration = store.clearGeneration
            lastRecordedTimestamp = nil
            pendingPlay = nil
            resetTrackTracking()
        }

        // Demo mode (or a bundled demo track) must never pollute real statistics.
        if isDemoMode || track?.isDemo == true {
            lastRecordedTimestamp = nil
            resetTrackTracking()
            _ = store.flush(now: now)
            return
        }

        // Non-playing states and missing metadata never credit new seconds.
        guard status == .playing, let track else {
            lastRecordedTimestamp = nil
            _ = store.flush(now: now)
            if status == .paused, let pausedTrack = track {
                // Pause keeps per-track progress so resuming the same song never double counts.
                checkpoint()
                updateTrackTracking(track: pausedTrack, source: source ?? pausedTrack.source, now: now)
            } else {
                resetTrackTracking()
            }
            return
        }

        let resolvedSource = source ?? track.source
        let trackKey = TrackListeningStat.canonicalKey(
            title: track.title,
            artist: track.artist,
            source: resolvedSource
        )

        if currentTrackKey != trackKey {
            // Track change: flush the outgoing track immediately, then start a fresh anchor.
            // The unobserved gap between the last outgoing sample and this new-track sample is
            // intentionally not credited to either track.
            if store.hasPendingChanges {
                _ = store.flush(now: now)
            }
            resetTrackTracking()
            currentTrackKey = trackKey
            reportPlay = store.onPlay
            lastRecordedTimestamp = now
            store.markPlaybackActivity(at: now)
            return
        }

        guard let lastTimestamp = lastRecordedTimestamp else {
            // First sample of a new playing session (or resume after pause for the same track).
            if firstCreditedStart == nil { reportPlay = store.onPlay }
            lastRecordedTimestamp = now
            store.markPlaybackActivity(at: now)
            return
        }

        let delta = now.timeIntervalSince(lastTimestamp)
        if delta <= 0 {
            if delta < 0 {
                // Clock moved backwards: reset the baseline without crediting time.
                lastRecordedTimestamp = now
            }
            return
        }
        if delta > Self.maxContinuousStepSeconds {
            // Sleep / lid close / lock screen / large jump: credit nothing and reset baseline.
            lastRecordedTimestamp = now
            return
        }

        store.recordListening(
            track: track,
            source: resolvedSource,
            start: lastTimestamp,
            seconds: delta,
            now: now
        )
        if firstCreditedStart == nil { firstCreditedStart = lastTimestamp }
        currentTrackEffectiveSeconds += delta

        let duration = track.duration
        let playThreshold = duration > 0
            ? min(Self.trackPlayThresholdSeconds, duration)
            : Self.trackPlayThresholdSeconds
        if !hasCountedCurrentPlay && currentTrackEffectiveSeconds + 1e-9 >= playThreshold {
            hasCountedCurrentPlay = true
            store.recordTrackPlay(track: track, source: resolvedSource, now: now)
            if reportPlay != nil, let start = firstCreditedStart {
                pendingPlay = ListeningPlay(track: track, source: resolvedSource, start: start,
                                            seconds: currentTrackEffectiveSeconds)
                checkpoint()
            }
        } else if pendingPlay != nil {
            pendingPlay?.seconds = currentTrackEffectiveSeconds
            if currentTrackEffectiveSeconds - savedSeconds >= 30 { checkpoint() }
        }

        lastRecordedTimestamp = now
    }

    private func updateTrackTracking(track: TrackInfo, source: MusicPlayerSource, now: Date) {
        let key = TrackListeningStat.canonicalKey(
            title: track.title,
            artist: track.artist,
            source: source
        )
        if currentTrackKey != key {
            if store.hasPendingChanges {
                _ = store.flush(now: now)
            }
            resetTrackTracking()
            currentTrackKey = key
        }
    }

    private func checkpoint() {
        guard let pendingPlay, pendingPlay.seconds > savedSeconds else { return }
        reportPlay?(pendingPlay, false)
        savedSeconds = pendingPlay.seconds
    }

    private func resetTrackTracking() {
        if let pendingPlay { reportPlay?(pendingPlay, true) }
        reportPlay = nil
        pendingPlay = nil
        firstCreditedStart = nil
        savedSeconds = 0
        currentTrackKey = nil
        currentTrackEffectiveSeconds = 0
        hasCountedCurrentPlay = false
    }
}
