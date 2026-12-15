import AudioToolbox
import Combine
import CoreAudio
import Foundation

public struct AudioOutputDevice: Identifiable, Equatable, Sendable {
    public let id: UInt32
    public let name: String
    public let transportType: UInt32
    public let isDefault: Bool

    public init(id: UInt32, name: String, transportType: UInt32, isDefault: Bool) {
        self.id = id
        self.name = name
        self.transportType = transportType
        self.isDefault = isDefault
    }

    public var symbolName: String {
        AudioDeviceIconPolicy.symbol(name: name, transportType: transportType)
    }
}

public enum AudioDeviceIconPolicy {
    public static func symbol(name: String, transportType: UInt32) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") {
            return "airpodsmax"
        }
        if lower.contains("airpods pro") {
            return "airpodspro"
        }
        if lower.contains("airpods") {
            return "airpods"
        }
        if lower.contains("beats") || lower.contains("headphone") || lower.contains("耳机") || lower.contains("earbud") {
            return "headphones"
        }
        if lower.contains("homepod") {
            return "homepodmini.fill"
        }
        switch transportType {
        case kAudioDeviceTransportTypeBuiltIn:
            if lower.contains("headphone") || lower.contains("耳机") {
                return "headphones"
            }
            return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "display"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeFireWire, kAudioDeviceTransportTypeThunderbolt:
            return "hifispeaker.fill"
        default:
            return "speaker.wave.2.fill"
        }
    }
}

enum AudioProperty: Hashable {
    case devices, defaultOutput, mainVolume, channelVolume(UInt32), mute

    var address: AudioObjectPropertyAddress {
        let selector: AudioObjectPropertySelector
        var element = kAudioObjectPropertyElementMain
        var scope = kAudioDevicePropertyScopeOutput
        switch self {
        case .devices:
            selector = kAudioHardwarePropertyDevices
            scope = kAudioObjectPropertyScopeGlobal
        case .defaultOutput:
            selector = kAudioHardwarePropertyDefaultOutputDevice
            scope = kAudioObjectPropertyScopeGlobal
        case .mainVolume:
            selector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        case .channelVolume(let channel):
            selector = kAudioDevicePropertyVolumeScalar
            element = channel
        case .mute:
            selector = kAudioDevicePropertyMute
        }
        return AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }
}

@MainActor
protocol AudioDeviceBackend {
    var defaultOutputID: AudioDeviceID { get }
    func outputs(defaultID: AudioDeviceID) -> [AudioOutputDevice]
    func select(_ id: AudioDeviceID)
    func read(_ property: AudioProperty, on id: AudioDeviceID) -> Double?
    func canWrite(_ property: AudioProperty, on id: AudioDeviceID) -> Bool
    func write(_ value: Double, to property: AudioProperty, on id: AudioDeviceID) -> Bool
    func observe(_ property: AudioProperty, on id: AudioObjectID,
                 change: @escaping @MainActor @Sendable () -> Void) -> AnyCancellable?
}

struct AudioVolumeSnapshot {
    let deviceID: AudioDeviceID
    // Keep separate channel levels so a fade never changes stereo balance.
    let levels: [AudioProperty: Double]
    let isMuted: Bool

    var volume: Double { levels.values.max() ?? 0 }
    var canAdjust: Bool { !levels.isEmpty }
}

@MainActor
public final class AudioDeviceManager: ObservableObject {
    @Published public private(set) var outputDevices: [AudioOutputDevice] = []
    @Published public private(set) var defaultOutputDeviceID: AudioDeviceID = 0
    @Published public private(set) var volume: Double = 0
    @Published public private(set) var isMuted = false
    @Published public private(set) var supportsVolumeControl = false
    @Published public private(set) var supportsMuteControl = false

    private let backend: any AudioDeviceBackend
    private var observing = false
    private var systemListeners: [AnyCancellable] = []
    private var deviceListeners: [AnyCancellable] = []
    private var observedDeviceID: AudioDeviceID = 0
    private var volumeRefresh: Task<Void, Never>?

    public convenience init() { self.init(backend: CoreAudioBackend()) }

    init(backend: any AudioDeviceBackend) { self.backend = backend }

    public var activeOutputDevice: AudioOutputDevice? {
        outputDevices.first(where: \.isDefault)
    }

    var volumeLabel: String {
        if isMuted { return "已静音" }
        if !supportsVolumeControl { return defaultOutputDeviceID == 0 ? "—" : "不可调节" }
        return "\(Int((volume * 100).rounded()))%"
    }

    public var volumeSymbolName: String {
        if !supportsVolumeControl && !isMuted { return "speaker.fill" }
        if isMuted || volume <= 0.005 {
            return "speaker.slash.fill"
        }
        if volume < 0.34 {
            return "speaker.wave.1.fill"
        }
        if volume < 0.68 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }

    public func start() {
        if !observing {
            observing = true
            systemListeners = [AudioProperty.devices, .defaultOutput].compactMap { property in
                backend.observe(property, on: AudioObjectID(kAudioObjectSystemObject)) { [weak self] in
                    guard let self, self.observing else { return }
                    self.refresh()
                }
            }
        }
        refresh()
    }

    public func stop() {
        observing = false
        systemListeners.removeAll()
        observeDevice(0)
    }

    private func observeDevice(_ id: AudioDeviceID) {
        guard observedDeviceID != id else { return }
        observedDeviceID = id
        volumeRefresh?.cancel()
        volumeRefresh = nil
        deviceListeners.removeAll()
        guard id != 0 else { return }
        // Some drivers notify only the underlying channels when the main volume changes.
        let properties: [AudioProperty] = [.mainVolume, .channelVolume(0), .channelVolume(1), .channelVolume(2), .mute]
        deviceListeners = properties.compactMap { property in
            backend.observe(property, on: id) { [weak self] in
                guard let self, self.observedDeviceID == id, self.volumeRefresh == nil else { return }
                // Coalesce simultaneous channel notifications. Only read back, never echo writes.
                self.volumeRefresh = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    guard let self, self.observedDeviceID == id else { return }
                    self.volumeRefresh = nil
                    _ = self.currentVolumeSnapshot()
                }
            }
        }
    }

    public func refresh() {
        let id = backend.defaultOutputID
        updateOutput(id)
        _ = readSnapshot(for: id)
    }

    private func updateOutput(_ id: AudioDeviceID) {
        if observing { observeDevice(id) }
        if defaultOutputDeviceID != id { defaultOutputDeviceID = id }
        let devices = backend.outputs(defaultID: id)
        if outputDevices != devices { outputDevices = devices }
    }

    public func selectOutputDevice(_ deviceID: AudioDeviceID) {
        guard deviceID != 0 else { return }
        backend.select(deviceID)
        refresh()
    }

    func currentVolumeSnapshot() -> AudioVolumeSnapshot {
        let id = backend.defaultOutputID
        if id != defaultOutputDeviceID { updateOutput(id) }
        return readSnapshot(for: id)
    }

    func readSnapshot(for id: AudioDeviceID) -> AudioVolumeSnapshot {
        var levels: [AudioProperty: Double] = [:]
        var mute: Double?
        if id != 0 {
            for group: [AudioProperty] in [[.mainVolume], [.channelVolume(0)], [.channelVolume(1), .channelVolume(2)]] {
                let values = group.compactMap { backend.read($0, on: id) }
                guard values.count == group.count, group.allSatisfy({ backend.canWrite($0, on: id) }) else { continue }
                levels = Dictionary(uniqueKeysWithValues: zip(group, values))
                break
            }
            mute = backend.read(.mute, on: id)
        }
        let snapshot = AudioVolumeSnapshot(deviceID: id, levels: levels, isMuted: (mute ?? 0) != 0)
        if id == defaultOutputDeviceID {
            let canMute = mute != nil && backend.canWrite(.mute, on: id)
            if volume != snapshot.volume { volume = snapshot.volume }
            if isMuted != snapshot.isMuted { isMuted = snapshot.isMuted }
            if supportsVolumeControl != snapshot.canAdjust { supportsVolumeControl = snapshot.canAdjust }
            if supportsMuteControl != canMute { supportsMuteControl = canMute }
        }
        return snapshot
    }

    @discardableResult
    func writeLevels(_ levels: [AudioProperty: Double], on id: AudioDeviceID) -> Bool {
        guard id != 0, !levels.isEmpty, levels.values.allSatisfy(\.isFinite) else { return false }
        var success = true
        for (property, value) in levels {
            if !backend.write(min(max(value, 0), 1), to: property, on: id) { success = false }
        }
        return success
    }

    private func setVolume(_ value: Double, using snapshot: AudioVolumeSnapshot) {
        let id = snapshot.deviceID
        _ = writeLevels(snapshot.levels.mapValues { _ in value }, on: id)
        _ = readSnapshot(for: id)
    }

    public func setVolume(_ value: Double) {
        setVolume(value, using: currentVolumeSnapshot())
    }

    func setSliderVolume(_ value: Double, deviceID: AudioDeviceID) {
        let snapshot = currentVolumeSnapshot()
        guard snapshot.deviceID == deviceID, snapshot.canAdjust else { return }
        let success = writeLevels(snapshot.levels.mapValues { _ in value }, on: deviceID)
        if success, value > 0, snapshot.isMuted, supportsMuteControl {
            _ = backend.write(0, to: .mute, on: deviceID)
        }
        _ = readSnapshot(for: deviceID)
    }

    public func adjustVolume(by delta: Double) {
        let snapshot = currentVolumeSnapshot()
        setVolume(snapshot.volume + delta, using: snapshot)
    }

    public func toggleMute() {
        let snapshot = currentVolumeSnapshot()
        setMuted(!snapshot.isMuted, on: snapshot.deviceID)
    }

    public func setMuted(_ muted: Bool) {
        setMuted(muted, on: currentVolumeSnapshot().deviceID)
    }

    private func setMuted(_ muted: Bool, on id: AudioDeviceID) {
        guard id != 0, supportsMuteControl else { return }
        _ = backend.write(muted ? 1 : 0, to: .mute, on: id)
        _ = readSnapshot(for: id)
    }
}

private struct CoreAudioBackend: AudioDeviceBackend {
    func observe(_ property: AudioProperty, on id: AudioObjectID,
                 change: @escaping @MainActor @Sendable () -> Void) -> AnyCancellable? {
        var address = property.address
        guard AudioObjectHasProperty(id, &address) else { return nil }
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { change() }
        }
        guard AudioObjectAddPropertyListenerBlock(id, &address, .main, block) == noErr else { return nil }
        return AnyCancellable {
            var address = property.address
            AudioObjectRemovePropertyListenerBlock(id, &address, .main, block)
        }
    }

    func read(_ property: AudioProperty, on id: AudioDeviceID) -> Double? {
        var address = property.address
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var bits: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &bits) == noErr else { return nil }
        if property == .mute { return Double(bits) }
        let value = Float32(bitPattern: bits)
        return value.isFinite ? Double(min(max(value, 0), 1)) : nil
    }

    func canWrite(_ property: AudioProperty, on id: AudioDeviceID) -> Bool {
        var address = property.address
        var writable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(id, &address, &writable) == noErr && writable.boolValue
    }

    func write(_ value: Double, to property: AudioProperty, on id: AudioDeviceID) -> Bool {
        guard canWrite(property, on: id) else { return false }
        var address = property.address
        var bits = property == .mute ? UInt32(value) : Float32(value).bitPattern
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: bits)), &bits) == noErr
    }

    func select(_ id: AudioDeviceID) {
        var mutableID = id
        var address = AudioProperty.defaultOutput.address
        _ = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                       UInt32(MemoryLayout<AudioDeviceID>.size), &mutableID)
    }

    var defaultOutputID: AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioProperty.defaultOutput.address
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return deviceID
    }

    func outputs(defaultID: AudioDeviceID) -> [AudioOutputDevice] {
        var address = AudioProperty.devices.address
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return []
        }

        var result: [AudioOutputDevice] = []
        for id in deviceIDs {
            guard hasOutputChannels(deviceID: id) else { continue }
            guard let name = readDeviceName(deviceID: id), !name.isEmpty else { continue }
            let transport = readTransportType(deviceID: id)
            result.append(AudioOutputDevice(
                id: id,
                name: name,
                transportType: transport,
                isDefault: id == defaultID
            ))
        }
        return result
    }

    private func hasOutputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return false
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPtr) == noErr else {
            return false
        }
        let bufferList = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.contains { $0.mNumberChannels > 0 }
    }

    private func readDeviceName(deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name) == noErr,
              let cfName = name?.takeRetainedValue() else {
            return nil
        }
        return cfName as String
    }

    private func readTransportType(deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport)
        return transport
    }
}
