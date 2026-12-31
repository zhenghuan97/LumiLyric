import Foundation
import QuartzCore
import os

/// Music processes AppleEvents serially. Give state samples priority over
/// optional reads and never queue artwork behind another Music request.
actor PlayerScriptRunner {
    enum Kind {
        case state, command, playlist, artwork

        var timeout: TimeInterval {
            switch self {
            case .state, .command: return 2
            case .playlist: return 4
            case .artwork: return 1.8
            }
        }
    }

    final class Request: Sendable {
        let kind: Kind
        let wake = DispatchSemaphore(value: 0)
        private let cancelled = OSAllocatedUnfairLock(initialState: false)

        init(_ kind: Kind) { self.kind = kind }

        var isCancelled: Bool { cancelled.withLock { $0 } }

        func cancel() {
            cancelled.withLock { flag in
                guard !flag else { return }
                flag = true
                wake.signal()
            }
        }
    }

    typealias Output = Result<String, SpotifyBridgeError>
    typealias Execute = @Sendable (String, Request) -> Output
    static let shared = PlayerScriptRunner { script, request in
        SpotifyBridge.executeOSA(arguments: ["-e", script], timeout: request.kind.timeout, request: request)
    }

    private let execute: Execute
    private var active: Request?
    private var pending: [(request: Request, continuation: CheckedContinuation<Void, Never>)] = []

    init(execute: @escaping Execute) { self.execute = execute }

    func run(_ kind: Kind, script: String, source: MusicPlayerSource = .appleMusic) async
        -> (result: Output, sampledAt: Double) {
        let request = Request(kind)
        let reply = await perform(request, script: script, source: source)
        // A calibration can interrupt an open playlist tab. Retry once after
        // the sample, unless the caller has already moved on to another track.
        if kind == .playlist, request.isCancelled, !Task.isCancelled {
            return await perform(Request(kind), script: script, source: source)
        }
        return reply
    }

    private func perform(_ request: Request, script: String, source: MusicPlayerSource) async
        -> (result: Output, sampledAt: Double) {
        guard !Task.isCancelled else { return (.failure(.timeout), CACurrentMediaTime()) }
        let kind = request.kind
        if source == .appleMusic {
            if let active {
                guard kind != .artwork else { return (.success(""), CACurrentMediaTime()) }
                if active.kind == .artwork || (kind == .state && active.kind == .playlist) {
                    active.cancel()
                }
                await withCheckedContinuation { pending.append((request, $0)) }
            } else {
                active = request
            }
        }
        defer {
            if source == .appleMusic {
                active = nil
                if !pending.isEmpty {
                    let next = pending.remove(at: pending.firstIndex { $0.request.kind == .state } ?? 0)
                    active = next.request
                    next.continuation.resume()
                }
            }
        }

        // Start the sample clock and timeout after admission. Waiting for a child
        // process must never occupy the main actor or a cooperative pool thread.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: kind == .artwork ? .utility : .userInitiated).async { [execute] in
                    let time = CACurrentMediaTime()
                    let result = request.isCancelled ? .failure(SpotifyBridgeError.timeout) : execute(script, request)
                    continuation.resume(returning: (result, time))
                }
            }
        } onCancel: {
            request.cancel()
        }
    }
}
