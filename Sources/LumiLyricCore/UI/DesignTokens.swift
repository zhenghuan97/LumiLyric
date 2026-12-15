import AppKit
import SwiftUI

enum LL {
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Radius {
        static let control: CGFloat = 6
        static let row: CGFloat = 8
        static let card: CGFloat = 12
        static let panel: CGFloat = 20
    }

    enum Typography {
        static let title = Font.system(size: 15, weight: .semibold)
        static let body = Font.system(size: 13, weight: .regular)
        static let caption = Font.system(size: 11, weight: .regular)
        static let digits = Font.system(size: 10.5, weight: .medium).monospacedDigit()
    }

    static let hairline: CGFloat = 0.5
    static let pillHeight: CGFloat = 28
    static let gap: CGFloat = 8
    static let fade = Animation.easeOut(duration: 0.18)
    static let ui = Animation.spring(response: 0.30, dampingFraction: 0.88)
    static let line = Animation.spring(response: 0.45, dampingFraction: 0.86)
    static let island = Animation.spring(response: 0.40, dampingFraction: 0.82)

    static let specularDark = LinearGradient(
        colors: [.white.opacity(0.24), .white.opacity(0.06)],
        startPoint: .top, endPoint: .bottom
    )
    static let specularLight = LinearGradient(
        colors: [.black.opacity(0.14), .black.opacity(0.04)],
        startPoint: .top, endPoint: .bottom
    )

    /// Liquid Glass refraction rim: bright top edge, quiet flanks, soft bounce light along the bottom.
    static let refractionRim = LinearGradient(
        stops: [
            .init(color: .white.opacity(0.42), location: 0),
            .init(color: .white.opacity(0.08), location: 0.5),
            .init(color: .white.opacity(0.22), location: 1)
        ],
        startPoint: UnitPoint(x: 0.3, y: 0), endPoint: UnitPoint(x: 0.7, y: 1)
    )

    static let refractionInnerRim = LinearGradient(
        stops: [
            .init(color: .white.opacity(0.20), location: 0),
            .init(color: .white.opacity(0.0), location: 0.45),
            .init(color: .white.opacity(0.10), location: 1)
        ],
        startPoint: .top, endPoint: .bottom
    )

    static let inkCharcoal = Color(.sRGB, red: 0.094, green: 0.106, blue: 0.133, opacity: 1)
    static let outlineInk = Color(.sRGB, red: 0.035, green: 0.043, blue: 0.063, opacity: 1)
}

/// Applies one of the four text rendering effects (`cinemaShadow`, `crispOutline`, `softGlow`, `none`).
struct LyricTextEffectModifier: ViewModifier {
    let effect: LyricTextEffect
    let subtle: Bool
    let isLight: Bool
    let glowColor: Color

    func body(content: Content) -> some View {
        switch effect {
        case .none:
            content
        case .crispOutline:
            // Optical micro-outline: two hairline halos hug the glyph edge, then one tight contact shadow.
            if isLight {
                content
                    .shadow(color: .white.opacity(0.92), radius: 0.4)
                    .shadow(color: .white.opacity(0.68), radius: 0.8)
                    .shadow(color: .white.opacity(subtle ? 0.22 : 0.36), radius: 3)
            } else {
                content
                    .shadow(color: LL.outlineInk.opacity(0.86), radius: 0.4)
                    .shadow(color: LL.outlineInk.opacity(0.64), radius: 0.85)
                    .shadow(color: .black.opacity(subtle ? 0.23 : 0.38), radius: 2.8, y: 0.8)
            }
        case .cinemaShadow:
            if isLight {
                content
                    .shadow(color: .white.opacity(0.55), radius: 1.5, y: 0.5)
            } else if subtle {
                content
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
            } else {
                content
                    .shadow(color: .black.opacity(0.60), radius: 1, y: 0.5)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    .shadow(color: .black.opacity(0.22), radius: 14, y: 3)
            }
        case .softGlow:
            if isLight {
                content
                    .shadow(color: glowColor.opacity(0.34), radius: 5, y: 0)
                    .shadow(color: glowColor.opacity(0.18), radius: 11, y: 0)
            } else {
                content
                    .shadow(color: .black.opacity(subtle ? 0.25 : 0.42), radius: 1.5, y: 0.5)
                    .shadow(color: glowColor.opacity(0.55), radius: 7, y: 0)
                    .shadow(color: glowColor.opacity(0.28), radius: 16, y: 0)
            }
        }
    }
}

struct CinemaShadowModifier: ViewModifier {
    let enabled: Bool
    let subtle: Bool

    func body(content: Content) -> some View {
        content.modifier(
            LyricTextEffectModifier(
                effect: enabled ? .cinemaShadow : .none,
                subtle: subtle,
                isLight: false,
                glowColor: .white
            )
        )
    }
}

struct HoverHalo: ViewModifier {
    @State private var hovering = false
    var opacity: Double = 0.12

    func body(content: Content) -> some View {
        content
            .background(.white.opacity(hovering ? opacity : 0), in: Circle())
            .onHover { hovering = $0 }
            .animation(LL.fade, value: hovering)
    }
}

struct HoverHaloButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.92

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(HoverHalo())
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Tactile interactive button style for clickable album artwork & vinyl records:
/// subtle hover scale, specular ring highlight, pointing-hand cursor, and optional corner jump glyph.
struct ArtworkLaunchButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 10
    var isCircular: Bool = false
    var showLaunchGlyph: Bool = true
    var hoverScale: CGFloat = 1.045

    func makeBody(configuration: Configuration) -> some View {
        ArtworkLaunchBody(
            configuration: configuration,
            cornerRadius: cornerRadius,
            isCircular: isCircular,
            showLaunchGlyph: showLaunchGlyph,
            hoverScale: hoverScale
        )
    }

    private struct ArtworkLaunchBody: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        let isCircular: Bool
        let showLaunchGlyph: Bool
        let hoverScale: CGFloat
        @State private var isHovered = false

        var body: some View {
            let scale: CGFloat = configuration.isPressed ? 0.94 : (isHovered ? hoverScale : 1.0)
            configuration.label
                .overlay {
                    if isHovered {
                        Group {
                            if isCircular {
                                Circle().strokeBorder(.white.opacity(0.38), lineWidth: 1)
                            } else {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .strokeBorder(.white.opacity(0.38), lineWidth: 1)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if showLaunchGlyph && isHovered {
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 16, height: 16)
                            .background(.black.opacity(0.62), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
                            .padding(3)
                            .transition(.opacity.combined(with: .scale(scale: 0.75)))
                            .allowsHitTesting(false)
                    }
                }
                .scaleEffect(scale)
                .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isHovered)
                .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
                .onHover(perform: updateHover)
                .onDisappear { updateHover(false) }
        }

        private func updateHover(_ hovering: Bool) {
            guard hovering != isHovered else { return }
            isHovered = hovering
            if hovering { NSCursor.pointingHand.push() }
            else { NSCursor.pop() }
        }
    }
}

enum LyricDepthTreatment {
    static func radius(_ depth: CGFloat, intensity: AnimationIntensity, focused: Bool = false) -> CGFloat {
        intensity.enablesDepthBlur && !focused ? depth : 0
    }
}

struct LyricGlass<S: InsettableShape>: View {
    let shape: S
    let tint: Color?
    let shade: Double
    var isLight: Bool = false
    /// Liquid finish: clearer body, double inner rim, top sheen, and a slow album-color sweep.
    var liquid: Bool = false
    /// 0...1 sweep position for the liquid finish; `nil` keeps it still.
    var flowPhase: Double? = nil
    var flowTint: Color? = nil
    /// Optional fluid aurora rendered inside the glass (immersive card).
    var aurora: ArtworkPalette? = nil
    var auroraAnimating: Bool = false

    var body: some View {
        VisualEffectBackground(
            material: isLight ? .popover : .hudWindow,
            blendingMode: .behindWindow,
            isLight: isLight
        )
        .overlay {
            if let aurora, !isLight {
                FluidAuroraBackground(palette: aurora, animating: auroraAnimating, intensity: 0.42)
                    .equatable()
            } else if let tint, !isLight || liquid {
                RadialGradient(
                    colors: [tint.opacity(isLight ? 0.09 : 0.22), .clear],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: 320
                )
            }
        }
        .overlay((isLight ? Color.white : Color.black).opacity(shade))
        .overlay {
            if isLight {
                ZStack {
                    LinearGradient(colors: [.white.opacity(0.74), .white.opacity(0.58)],
                                   startPoint: .top, endPoint: .bottom)
                    RadialGradient(colors: [(tint ?? flowTint ?? .white).opacity(0.14), .clear],
                                   center: .bottomTrailing, startRadius: 0, endRadius: 280)
                    LinearGradient(stops: [.init(color: .white.opacity(0.88), location: 0),
                                           .init(color: .clear, location: 0.55)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            } else if liquid {
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(isLight ? 0.30 : 0.13), location: 0),
                        .init(color: .white.opacity(0.0), location: 0.48)
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                LinearGradient(colors: [.clear, (flowTint ?? .white).opacity(isLight ? 0.11 : 0.14)],
                               startPoint: UnitPoint(x: 0.5, y: 0.66), endPoint: .bottom)
                if let flowPhase {
                    let center = -0.25 + 1.5 * flowPhase
                    let color = flowTint ?? .white
                    LinearGradient(
                        stops: [
                            .init(color: color.opacity(0), location: min(max(center - 0.22, 0), 1)),
                            .init(color: color.opacity(isLight ? 0.10 : 0.20), location: min(max(center - 0.06, 0), 1)),
                            .init(color: .white.opacity(isLight ? 0.14 : 0.10), location: min(max(center, 0), 1)),
                            .init(color: color.opacity(isLight ? 0.10 : 0.20), location: min(max(center + 0.06, 0), 1)),
                            .init(color: color.opacity(0), location: min(max(center + 0.22, 0), 1))
                        ],
                        startPoint: UnitPoint(x: 0, y: 0.2), endPoint: UnitPoint(x: 1, y: 0.8)
                    )
                }
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(isLight ? AnyShapeStyle(.white.opacity(0.90)) : AnyShapeStyle(LL.refractionRim),
                                    lineWidth: 0.75))
        .overlay {
            if liquid {
                shape.inset(by: 1.25).strokeBorder(LL.refractionInnerRim, lineWidth: 0.5)
            }
        }
        .shadow(color: .black.opacity(isLight ? 0.08 : 0), radius: 14, y: 6)
    }
}

/// Pure hover dwell/linger state machine shared by FloatingLyricsController and NotchPillController.
/// Guarantees `exitedAt` is cleared immediately once linger elapses so idle polling stops completely.
public struct PointerPollingState: Equatable, Sendable {
    public let dwellDuration: TimeInterval
    public let lingerDuration: TimeInterval
    public private(set) var enteredAt: TimeInterval?
    public private(set) var exitedAt: TimeInterval?
    public private(set) var isActive: Bool

    public init(dwellDuration: TimeInterval, lingerDuration: TimeInterval) {
        self.dwellDuration = max(0, dwellDuration)
        self.lingerDuration = max(0, lingerDuration)
        self.enteredAt = nil
        self.exitedAt = nil
        self.isActive = false
    }

    public var needsPolling: Bool {
        enteredAt != nil || exitedAt != nil || isActive
    }

    public mutating func reset() {
        enteredAt = nil
        exitedAt = nil
        isActive = false
    }

    @discardableResult
    public mutating func step(
        now: TimeInterval,
        eligible: Bool,
        nearTrigger: Bool,
        insideActiveRegion: Bool,
        forceImmediate: Bool = false,
        keepActiveGrace: Bool = false
    ) -> Bool {
        guard eligible else {
            reset()
            return false
        }

        if !isActive {
            exitedAt = nil
            if forceImmediate {
                enteredAt = nil
                isActive = true
                return true
            }
            if nearTrigger {
                let start = enteredAt ?? now
                enteredAt = start
                if now - start >= dwellDuration {
                    enteredAt = nil
                    isActive = true
                    return true
                }
            } else {
                enteredAt = nil
            }
            return false
        } else {
            enteredAt = nil
            if forceImmediate || nearTrigger || insideActiveRegion || keepActiveGrace {
                exitedAt = nil
                return true
            }
            let exitStart = exitedAt ?? now
            exitedAt = exitStart
            if now - exitStart >= lingerDuration {
                exitedAt = nil
                isActive = false
                return false
            }
            return true
        }
    }
}

@MainActor
final class LyricPointerMonitor {
    private var global: Any?
    private var local: Any?
    private var timer: Timer?
    private var handler: (@MainActor () -> Void)?
    private var pendingDispatch = false

    func start(_ update: @escaping @MainActor () -> Void) {
        handler = update
        guard global == nil && local == nil else { return }
        global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .flagsChanged]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleCoalescedUpdate()
            }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .flagsChanged]) { [weak self] event in
            self?.scheduleCoalescedUpdate()
            return event
        }
    }

    private func scheduleCoalescedUpdate() {
        guard !pendingDispatch else { return }
        pendingDispatch = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingDispatch = false
            self.handler?()
        }
    }

    func setPollingActive(_ active: Bool) {
        if active {
            guard timer == nil, handler != nil else { return }
            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handler?()
                }
            }
            timer.tolerance = 0.02
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    func stop() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
        timer?.invalidate()
        timer = nil
        handler = nil
        pendingDispatch = false
    }
}
