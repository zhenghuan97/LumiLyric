import AppKit
import Carbon
import Foundation

@MainActor
public final class GlobalHotKeyManager {
    public struct Callbacks {
        public var onToggleFloating: () -> Void
        public var onToggleClickThrough: () -> Void
        public var onTogglePlayPause: () -> Void
        public var onPreviousTrack: () -> Void
        public var onNextTrack: () -> Void
        public var onOffsetBackward: () -> Void
        public var onOffsetForward: () -> Void
        public var onToggleTranslation: () -> Void
        public var onCopyCurrentLyric: () -> Void
        public var onToggleImmersiveMode: () -> Void

        public init(
            onToggleFloating: @escaping () -> Void,
            onToggleClickThrough: @escaping () -> Void,
            onTogglePlayPause: @escaping () -> Void,
            onPreviousTrack: @escaping () -> Void = {},
            onNextTrack: @escaping () -> Void = {},
            onOffsetBackward: @escaping () -> Void = {},
            onOffsetForward: @escaping () -> Void = {},
            onToggleTranslation: @escaping () -> Void = {},
            onCopyCurrentLyric: @escaping () -> Void = {},
            onToggleImmersiveMode: @escaping () -> Void = {}
        ) {
            self.onToggleFloating = onToggleFloating
            self.onToggleClickThrough = onToggleClickThrough
            self.onTogglePlayPause = onTogglePlayPause
            self.onPreviousTrack = onPreviousTrack
            self.onNextTrack = onNextTrack
            self.onOffsetBackward = onOffsetBackward
            self.onOffsetForward = onOffsetForward
            self.onToggleTranslation = onToggleTranslation
            self.onCopyCurrentLyric = onCopyCurrentLyric
            self.onToggleImmersiveMode = onToggleImmersiveMode
        }
    }

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var callbacks: Callbacks?
    private static let signature: OSType = 0x4C554D49 // 'LUMI'

    private static weak var sharedInstance: GlobalHotKeyManager?

    public init() {}

    public func register(callbacks: Callbacks) {
        unregister()
        self.callbacks = callbacks
        Self.sharedInstance = self

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }
                let id = hotKeyID.id
                Task { @MainActor in
                    GlobalHotKeyManager.sharedInstance?.handleHotKey(id: id)
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )

        guard status == noErr else { return }

        let modifiers = UInt32(controlKey | optionKey)
        registerSingle(keyCode: UInt32(kVK_ANSI_L), modifiers: modifiers, id: 1)          // ⌃⌥L
        registerSingle(keyCode: UInt32(kVK_ANSI_K), modifiers: modifiers, id: 2)          // ⌃⌥K
        registerSingle(keyCode: UInt32(kVK_ANSI_P), modifiers: modifiers, id: 3)          // ⌃⌥P
        registerSingle(keyCode: UInt32(kVK_LeftArrow), modifiers: modifiers, id: 4)       // ⌃⌥←
        registerSingle(keyCode: UInt32(kVK_RightArrow), modifiers: modifiers, id: 5)      // ⌃⌥→
        registerSingle(keyCode: UInt32(kVK_ANSI_LeftBracket), modifiers: modifiers, id: 6) // ⌃⌥[
        registerSingle(keyCode: UInt32(kVK_ANSI_RightBracket), modifiers: modifiers, id: 7)// ⌃⌥]
        registerSingle(keyCode: UInt32(kVK_ANSI_T), modifiers: modifiers, id: 8)          // ⌃⌥T
        registerSingle(keyCode: UInt32(kVK_ANSI_C), modifiers: modifiers, id: 9)          // ⌃⌥C
        registerSingle(keyCode: UInt32(kVK_ANSI_F), modifiers: modifiers, id: 10)         // ⌃⌥F
    }

    public func unregister() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()

        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func registerSingle(keyCode: UInt32, modifiers: UInt32, id: UInt32) {
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let err = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if err == noErr, let ref {
            hotKeyRefs.append(ref)
        }
    }

    private func handleHotKey(id: UInt32) {
        switch id {
        case 1: callbacks?.onToggleFloating()
        case 2: callbacks?.onToggleClickThrough()
        case 3: callbacks?.onTogglePlayPause()
        case 4: callbacks?.onPreviousTrack()
        case 5: callbacks?.onNextTrack()
        case 6: callbacks?.onOffsetBackward()
        case 7: callbacks?.onOffsetForward()
        case 8: callbacks?.onToggleTranslation()
        case 9: callbacks?.onCopyCurrentLyric()
        case 10: callbacks?.onToggleImmersiveMode()
        default: break
        }
    }
}
