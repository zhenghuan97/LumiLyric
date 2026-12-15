import AppKit
import Combine
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Pure hysteresis state machine deciding whether the desktop behind the lyrics is light or dark.
/// Enters light mode strictly above `highThreshold` (0.64) and exits strictly below `lowThreshold` (0.52).
public struct BackdropLuminanceHysteresis: Equatable, Sendable {
    public let highThreshold: Double
    public let lowThreshold: Double
    public private(set) var isLightBackdrop: Bool

    public init(
        highThreshold: Double = 0.64,
        lowThreshold: Double = 0.52,
        initiallyLight: Bool = false
    ) {
        self.highThreshold = highThreshold
        self.lowThreshold = min(lowThreshold, highThreshold)
        self.isLightBackdrop = initiallyLight
    }

    @discardableResult
    public mutating func update(luminance: Double) -> Bool {
        let clamped = min(max(luminance, 0), 1)
        if isLightBackdrop {
            if clamped < lowThreshold {
                isLightBackdrop = false
            }
        } else {
            if clamped > highThreshold {
                isLightBackdrop = true
            }
        }
        return isLightBackdrop
    }

    public mutating func reset(toLight: Bool = false) {
        isLightBackdrop = toLight
    }
}

/// Downsamples a captured region to 16x8 sRGB pixels and computes perceived luminance (Rec. 709).
public enum LuminanceAnalyzer {
    public static let sampleWidth = 16
    public static let sampleHeight = 8

    public static func perceivedLuminance(from cgImage: CGImage) -> Double? {
        let width = sampleWidth
        let height = sampleHeight
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var buffer = [UInt8](repeating: 0, count: width * height * bytesPerPixel)

        let drewOK = buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drewOK else { return nil }

        var sum = 0.0
        var count = 0.0
        for idx in stride(from: 0, to: buffer.count, by: 4) {
            let r = Double(buffer[idx]) / 255.0
            let g = Double(buffer[idx + 1]) / 255.0
            let b = Double(buffer[idx + 2]) / 255.0
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
            count += 1.0
        }
        guard count > 0 else { return nil }
        return min(max(sum / count, 0), 1)
    }

    /// Converts an AppKit screen-space rect (origin at bottom-left of primary display)
    /// into CoreGraphics global display coordinates (origin at top-left of primary display).
    public static func cgRect(fromAppKitScreenRect rect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryScreenMaxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}

/// Low-frequency (1.5 Hz) backdrop luminance sampler backed by ScreenCaptureKit.
/// Never triggers the macOS screen recording prompt automatically; users must opt in via `requestPermission()`.
/// Strictly stops its timer (0 CPU) whenever paused, hidden, or disabled.
@MainActor
public final class DesktopLuminanceSampler: ObservableObject {
    public static let sampleInterval: TimeInterval = 1.0 / 1.5

    @Published public private(set) var isLightBackdrop: Bool = false
    @Published public private(set) var hasPermission: Bool = CGPreflightScreenCaptureAccess()
    @Published public private(set) var isSampling: Bool = false

    private var hysteresis = BackdropLuminanceHysteresis()
    private var timer: Timer?
    private var inFlightTask: Task<Void, Never>?
    private var windowNumberProvider: (() -> Int)?
    private var screenRectProvider: (() -> CGRect?)?
    private let captureWorker = CaptureWorker()
    private var displayGeneration = 0
    private var screenChanges: AnyCancellable?

    public init() {
        screenChanges = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.displayGeneration &+= 1
                self.inFlightTask?.cancel()
                self.inFlightTask = nil
                self.triggerSample()
            }
    }

    /// Non-prompting check of current Screen Recording permission.
    public func refreshPermissionStatus() {
        let granted = CGPreflightScreenCaptureAccess()
        if hasPermission != granted {
            hasPermission = granted
        }
        if !granted && isSampling {
            stop()
        }
    }

    /// Explicitly requests Screen Recording access. Must only be called from an interactive user action.
    @discardableResult
    public func requestPermission() -> Bool {
        let granted = CGRequestScreenCaptureAccess()
        hasPermission = granted
        return granted
    }

    public func start(
        windowNumberProvider: @escaping () -> Int,
        screenRectProvider: @escaping () -> CGRect?
    ) {
        self.windowNumberProvider = windowNumberProvider
        self.screenRectProvider = screenRectProvider

        let granted = CGPreflightScreenCaptureAccess()
        if hasPermission != granted {
            hasPermission = granted
        }
        guard granted else {
            stop()
            return
        }

        isSampling = true
        if timer == nil {
            let newTimer = Timer(timeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.triggerSample()
                }
            }
            newTimer.tolerance = 0.12
            RunLoop.main.add(newTimer, forMode: .common)
            timer = newTimer
            triggerSample()
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        inFlightTask?.cancel()
        inFlightTask = nil
        windowNumberProvider = nil
        screenRectProvider = nil
        isSampling = false
        hysteresis.reset(toLight: false)
        if isLightBackdrop {
            isLightBackdrop = false
        }
    }

    private func triggerSample() {
        guard isSampling, inFlightTask == nil else { return }
        guard CGPreflightScreenCaptureAccess() else {
            hasPermission = false
            displayGeneration &+= 1
            stop()
            return
        }
        guard let screenRect = screenRectProvider?(),
              screenRect.width >= 8,
              screenRect.height >= 8,
              let windowNumber = windowNumberProvider?(),
              windowNumber > 0 else {
            return
        }

        // Primary display defines AppKit's y=0 origin.
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? CGDisplayBounds(CGMainDisplayID()).height
        let width = CGFloat(LuminanceAnalyzer.sampleWidth)
        let height = CGFloat(LuminanceAnalyzer.sampleHeight)
        let sampleRect = CGRect(x: screenRect.midX - width / 2, y: screenRect.midY - height / 2,
                                width: width, height: height).intersection(screenRect)
        let targetCGRect = LuminanceAnalyzer.cgRect(fromAppKitScreenRect: sampleRect, primaryScreenMaxY: primaryHeight)
        let excludedWindowID = CGWindowID(windowNumber)
        let worker = captureWorker
        let generation = displayGeneration

        inFlightTask = Task.detached(priority: .utility) { [weak self] in
            let luminance = await worker.capture(behind: excludedWindowID, globalCGRect: targetCGRect,
                                                  displayGeneration: generation)
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.inFlightTask = nil
                guard self.isSampling, let luminance else { return }
                let updated = self.hysteresis.update(luminance: luminance)
                if self.isLightBackdrop != updated {
                    self.isLightBackdrop = updated
                }
            }
        }
    }

}

private actor CaptureWorker {
    private var displayGeneration: Int?
    private var displays: [SCDisplay] = []
    private var cachedExcludedIDs: Set<CGWindowID> = []
    private var excludedWindows: [SCWindow] = []

    func capture(
        behind excludedWindowID: CGWindowID, globalCGRect: CGRect, displayGeneration: Int
    ) async -> Double? {
        guard !Task.isCancelled else { return nil }
        if self.displayGeneration != displayGeneration {
            self.displayGeneration = displayGeneration
            displays = []
        }
        do {
            // Exclude the lyrics window and everything above it in WindowServer order.
            // ScreenCaptureKit still composites the desktop and the windows underneath.
            guard let foreground = CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, excludedWindowID)
                    as? [[String: Any]] else { return nil }
            var excludedIDs = Set(foreground.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
            excludedIDs.insert(excludedWindowID)
            if displays.isEmpty || cachedExcludedIDs != excludedIDs {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !Task.isCancelled, self.displayGeneration == displayGeneration else { return nil }
                if displays.isEmpty { displays = content.displays }
                cachedExcludedIDs = excludedIDs
                excludedWindows = content.windows.filter { excludedIDs.contains($0.windowID) }
            }

            let center = CGPoint(x: globalCGRect.midX, y: globalCGRect.midY)
            guard let display = displays.first(where: { $0.frame.contains(center) }) else {
                return nil
            }

            let clipped = globalCGRect.intersection(display.frame)
            guard !clipped.isNull, clipped.width >= 4, clipped.height >= 4 else { return nil }

            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(
                x: clipped.minX - display.frame.minX,
                y: clipped.minY - display.frame.minY,
                width: clipped.width,
                height: clipped.height
            )
            config.width = LuminanceAnalyzer.sampleWidth
            config.height = LuminanceAnalyzer.sampleHeight
            config.scalesToFit = true
            config.showsCursor = false

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard !Task.isCancelled else { return nil }
            return LuminanceAnalyzer.perceivedLuminance(from: image)
        } catch {
            if !Task.isCancelled, self.displayGeneration == displayGeneration { displays = [] }
            return nil
        }
    }
}
