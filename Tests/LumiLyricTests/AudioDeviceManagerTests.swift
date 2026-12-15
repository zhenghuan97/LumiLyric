import Combine
import CoreAudio
import XCTest
@testable import LumiLyricCore

@MainActor
final class SimulatedAudioBackend: AudioDeviceBackend {
    var defaultOutputID: UInt32 = 9901
    var values: [UInt32: [AudioProperty: Double]] = [
        9901: [.mainVolume: 0.8, .mute: 0],
        9902: [.mainVolume: 0.12, .mute: 0]
    ]
    var readOnly: Set<AudioProperty> = []
    var deferWrite = false
    var writes: [(id: UInt32, property: AudioProperty, value: Double)] = []
    var listeners: [UInt32: [AudioProperty: @MainActor @Sendable () -> Void]] = [:]
    var registrations = 0
    var removals = 0

    func outputs(defaultID: UInt32) -> [AudioOutputDevice] {
        values.keys.sorted().map {
            AudioOutputDevice(id: $0, name: $0 == 9901 ? "内置扬声器" : "蓝牙耳机",
                              transportType: $0 == 9901 ? kAudioDeviceTransportTypeBuiltIn : kAudioDeviceTransportTypeBluetooth,
                              isDefault: defaultID == $0)
        }
    }

    func select(_ id: UInt32) {
        defaultOutputID = id
        listeners[AudioObjectID(kAudioObjectSystemObject)]?[.defaultOutput]?()
    }

    func read(_ property: AudioProperty, on id: UInt32) -> Double? { values[id]?[property] }
    func canWrite(_ property: AudioProperty, on id: UInt32) -> Bool {
        values[id]?[property] != nil && !readOnly.contains(property)
    }

    func write(_ value: Double, to property: AudioProperty, on id: UInt32) -> Bool {
        writes.append((id, property, value))
        guard canWrite(property, on: id) else { return false }
        if deferWrite { return true }
        values[id]?[property] = value
        listeners[id]?[property]?()
        return true
    }

    func observe(_ property: AudioProperty, on id: UInt32,
                 change: @escaping @MainActor @Sendable () -> Void) -> AnyCancellable? {
        guard id == kAudioObjectSystemObject || values[id]?[property] != nil else { return nil }
        registrations += 1
        listeners[id, default: [:]][property] = change
        return AnyCancellable { [weak self] in
            self?.listeners[id]?[property] = nil
            self?.removals += 1
        }
    }
}

final class AudioDeviceManagerTests: XCTestCase {
    func testAudioDeviceIconPolicyClassifiesDevicesAccurately() {
        XCTAssertEqual(
            AudioDeviceIconPolicy.symbol(name: "郑欢的 AirPods Pro", transportType: kAudioDeviceTransportTypeBluetooth),
            "airpodspro"
        )
        XCTAssertEqual(
            AudioDeviceIconPolicy.symbol(name: "AirPods Max", transportType: kAudioDeviceTransportTypeBluetooth),
            "airpodsmax"
        )
        XCTAssertEqual(
            AudioDeviceIconPolicy.symbol(name: "MacBook Pro 扬声器", transportType: kAudioDeviceTransportTypeBuiltIn),
            "laptopcomputer"
        )
        XCTAssertEqual(
            AudioDeviceIconPolicy.symbol(name: "外接耳机", transportType: kAudioDeviceTransportTypeBuiltIn),
            "headphones"
        )
        XCTAssertEqual(
            AudioDeviceIconPolicy.symbol(name: "LG UltraFine Display", transportType: kAudioDeviceTransportTypeDisplayPort),
            "display"
        )
        XCTAssertEqual(
            AudioDeviceIconPolicy.symbol(name: "Studio USB DAC", transportType: kAudioDeviceTransportTypeUSB),
            "hifispeaker.fill"
        )
    }

    func testThreeTabHorizontalSwipeWalksLyricsPlaylistAudioAndBack() {
        var detector = HorizontalTabSwipeDetector(threshold: 20, cooldown: 0.2)

        let step1 = detector.process(
            deltaX: -24, deltaY: 0, isDirectionInvertedFromDevice: true,
            phase: .changed, momentumPhase: [], now: 1.0, currentTab: .lyrics
        )
        XCTAssertEqual(step1, .playlist)

        let step2 = detector.process(
            deltaX: -24, deltaY: 0, isDirectionInvertedFromDevice: true,
            phase: .changed, momentumPhase: [], now: 1.5, currentTab: .playlist
        )
        XCTAssertEqual(step2, .audio)

        // Past last tab returns nil
        let step3 = detector.process(
            deltaX: -24, deltaY: 0, isDirectionInvertedFromDevice: true,
            phase: .changed, momentumPhase: [], now: 2.0, currentTab: .audio
        )
        XCTAssertNil(step3)

        // Swipe right back to playlist, then lyrics
        let back1 = detector.process(
            deltaX: 24, deltaY: 0, isDirectionInvertedFromDevice: true,
            phase: .changed, momentumPhase: [], now: 2.5, currentTab: .audio
        )
        XCTAssertEqual(back1, .playlist)

        let back2 = detector.process(
            deltaX: 24, deltaY: 0, isDirectionInvertedFromDevice: true,
            phase: .changed, momentumPhase: [], now: 3.0, currentTab: .playlist
        )
        XCTAssertEqual(back2, .lyrics)
    }

    @MainActor
    func testHardwareChangesAndSymmetricListenerLifetime() async throws {
        let backend = SimulatedAudioBackend()
        let manager = AudioDeviceManager(backend: backend)
        manager.start()
        manager.start()
        XCTAssertEqual(backend.registrations, 4)
        backend.values[9901]?[.mainVolume] = 0.1
        backend.values[9901]?[.mute] = 1
        backend.listeners[9901]?[.mainVolume]?()
        backend.listeners[9901]?[.mute]?()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(manager.volume, 0.1)
        XCTAssertTrue(manager.isMuted)
        XCTAssertTrue(backend.writes.isEmpty)
        backend.select(9902)
        XCTAssertEqual(manager.volume, 0.12)
        XCTAssertFalse(manager.isMuted)
        XCTAssertEqual(backend.listeners[9901]?.count, 0)
        XCTAssertEqual(backend.listeners[9902]?.count, 2)
        manager.stop()
        manager.stop()
        XCTAssertEqual(backend.registrations, backend.removals)
        XCTAssertTrue(backend.listeners.values.allSatisfy(\.isEmpty))
    }

    @MainActor
    func testRelativeChangesRereadHardwareAndOnlySliderExplicitlyUnmutes() {
        let backend = SimulatedAudioBackend()
        let manager = AudioDeviceManager(backend: backend)
        manager.refresh()
        backend.values[9901]?[.mainVolume] = 0.1
        backend.values[9901]?[.mute] = 1
        manager.adjustVolume(by: -0.1)
        XCTAssertEqual(manager.volume, 0)
        manager.setVolume(0.5)
        XCTAssertTrue(manager.isMuted)
        XCTAssertFalse(backend.writes.contains { $0.property == .mute })
        manager.setSliderVolume(0.4, deviceID: 9901)
        XCTAssertFalse(manager.isMuted)
        backend.values[9901]?[.mute] = 1
        manager.toggleMute()
        XCTAssertEqual(backend.values[9901]?[.mute], 0)
        backend.defaultOutputID = 9902
        manager.setSliderVolume(1, deviceID: 9901)
        XCTAssertEqual(backend.values[9902]?[.mainVolume], 0.12)
        manager.adjustVolume(by: 0.1)
        XCTAssertEqual(manager.volume, 0.22, accuracy: 0.001)
    }

    @MainActor
    func testReadOnlyAndDisconnectedDevicesDoNotRetainState() {
        let backend = SimulatedAudioBackend()
        let manager = AudioDeviceManager(backend: backend)
        backend.values[9901]?[.mute] = 1
        manager.refresh()
        XCTAssertTrue(manager.supportsVolumeControl && manager.supportsMuteControl)
        backend.readOnly = [.mainVolume, .mute]
        manager.refresh()
        XCTAssertFalse(manager.supportsVolumeControl || manager.supportsMuteControl)
        XCTAssertFalse(manager.volumeLabel.contains("%"))
        manager.toggleMute()
        manager.setVolume(1)
        XCTAssertTrue(backend.writes.isEmpty)
        backend.defaultOutputID = 0
        backend.values.removeAll()
        manager.refresh()
        XCTAssertFalse(manager.isMuted)
        XCTAssertEqual(manager.volume, 0)
        XCTAssertEqual(manager.volumeLabel, "—")
        XCTAssertTrue(manager.outputDevices.isEmpty)
    }

    @MainActor
    func testChannelFallbackRequiresBothWritableAndRestoresBalance() {
        let backend = SimulatedAudioBackend()
        backend.values[9901] = [.channelVolume(1): 0.4, .channelVolume(2): 0.8]
        let manager = AudioDeviceManager(backend: backend)
        manager.start()
        defer { manager.stop() }
        XCTAssertEqual(backend.listeners[9901]?.count, 2)
        XCTAssertFalse(manager.supportsMuteControl)
        let timer = SleepTimerController()
        timer.audio = manager
        timer.canFadePlayback = { true }
        timer.start(preset: .minutes(1), currentTrackID: "a", now: 100)
        timer.step(now: 156)
        XCTAssertEqual(backend.values[9901]?[.channelVolume(1)] ?? 0, 0.21, accuracy: 0.001)
        timer.cancel()
        XCTAssertEqual(backend.values[9901]?[.channelVolume(1)], 0.4)
        XCTAssertEqual(backend.values[9901]?[.channelVolume(2)], 0.8)
        backend.readOnly = [.channelVolume(1)]
        manager.refresh()
        XCTAssertFalse(manager.supportsVolumeControl)
    }
}
