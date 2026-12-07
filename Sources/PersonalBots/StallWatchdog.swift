#if os(macOS) && DEBUG
import AppKit
import os

/// The Mac transcript's scroll and conversation state, recorded on the main
/// thread so a stall report can say what the conversation looked like.
/// Holds geometry, flags and counts only, never message text.
struct ConversationStallSnapshot: Sendable {
    var botID: String
    var contentMinY: Double?
    var contentMaxY: Double?
    var contentWidth: Double?
    var viewportHeight: Double?
    var followsLatest: Bool
    var isAwayFromLatest: Bool
    var jumpRequested: Bool
    var userScrolling: Bool
    var scrollAnimating: Bool
    var initialPositioned: Bool
    var working: Bool
    var sending: Bool
    var loadingChat: Bool
    var messages: Int
    var visibleMessages: Int
    var decisions: Int

    var summary: String {
        func number(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "nil" }
        return "bot=\(botID) content.minY=\(number(contentMinY)) content.maxY=\(number(contentMaxY)) "
            + "content.width=\(number(contentWidth)) viewport=\(number(viewportHeight)) "
            + "follows=\(followsLatest) away=\(isAwayFromLatest) jump=\(jumpRequested) "
            + "userScrolling=\(userScrolling) scrollAnimating=\(scrollAnimating) positioned=\(initialPositioned) "
            + "working=\(working) sending=\(sending) loading=\(loadingChat) "
            + "messages=\(messages) visible=\(visibleMessages) decisions=\(decisions)"
    }
}

/// Debug Mac builds only: logs when the main thread stops servicing its queue.
/// A background queue pings the main queue; an unanswered ping past the
/// threshold is a stall. Reports include the last recorded transcript state
/// and how often the transcript's scroll handler ran during the stall, which
/// shows whether the app's own layout callback is part of a layout loop.
///
/// Read reports with:
/// `log show --last 2h --predicate 'subsystem == "com.personalbots.client.mac" AND category == "stall-watchdog"'`
final class MainThreadStallWatchdog: Sendable {
    static let shared = MainThreadStallWatchdog()

    private struct State: Sendable {
        var started = false
        var pingSentAt: UInt64?
        var stallReportedAt: UInt64?
        var lastProgressReportAt: UInt64 = 0
        var scrollHandlerCalls = 0
        var callsAtStallStart = 0
        var snapshot: ConversationStallSnapshot?
        var snapshotAt: UInt64?
        /// macOS can throttle an inactive app, so a stall then may not be a hang.
        var appActive = false
    }

    private enum Check {
        case none
        case ping
        case stalled(waited: Double, calls: Int, snapshot: ConversationStallSnapshot?, snapshotAge: Double?, first: Bool, appActive: Bool)
    }

    private static let checkInterval = 0.5
    private static let stallThreshold: UInt64 = 2_000_000_000
    private static let progressInterval: UInt64 = 5_000_000_000

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "com.personalbots.client.mac.stall-watchdog", qos: .utility)
    private let logger = Logger(subsystem: "com.personalbots.client.mac", category: "stall-watchdog")

    private init() { }

    func start() {
        let shouldStart = state.withLock { state in
            defer { state.started = true }
            return !state.started
        }
        guard shouldStart else { return }
        let center = NotificationCenter.default
        for (name, active) in [(NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false)] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { [self] _ in
                state.withLock { $0.appActive = active }
            }
        }
        logger.notice("Main-thread stall watchdog started")
        scheduleCheck()
    }

    /// Called from the Mac transcript's scroll handler on the main thread.
    func recordScroll(_ snapshot: ConversationStallSnapshot) {
        state.withLock { state in
            state.scrollHandlerCalls &+= 1
            state.snapshot = snapshot
            state.snapshotAt = Self.now()
        }
    }

    private func scheduleCheck() {
        queue.asyncAfter(deadline: .now() + Self.checkInterval) { [self] in
            check()
            scheduleCheck()
        }
    }

    private func check() {
        let result: Check = state.withLock { state in
            // Read the clock under the lock: every stored time is then no later than `now`.
            let now = Self.now()
            guard let sent = state.pingSentAt else {
                state.pingSentAt = now
                return .ping
            }
            guard Self.elapsed(now, since: sent) >= Self.stallThreshold else { return .none }
            let first = state.stallReportedAt == nil
            if first {
                state.stallReportedAt = now
                state.callsAtStallStart = state.scrollHandlerCalls
            } else if Self.elapsed(now, since: state.lastProgressReportAt) < Self.progressInterval {
                return .none
            }
            state.lastProgressReportAt = now
            return .stalled(waited: Self.seconds(Self.elapsed(now, since: sent)), calls: state.scrollHandlerCalls - state.callsAtStallStart,
                            snapshot: state.snapshot, snapshotAge: state.snapshotAt.map { Self.seconds(Self.elapsed(now, since: $0)) }, first: first,
                            appActive: state.appActive)
        }
        switch result {
        case .none:
            break
        case .ping:
            DispatchQueue.main.async { [self] in answerPing() }
        case let .stalled(waited, calls, snapshot, snapshotAge, first, appActive):
            let age = snapshotAge.map { String(format: "%.1fs", $0) } ?? "never"
            let state = snapshot?.summary ?? "no conversation recorded"
            let phase = (first ? "Main thread stalled" : "Main thread still stalled")
                + (appActive ? "" : " while Troupe was inactive (macOS may be throttling it)")
            logger.error("\(phase, privacy: .public) for \(String(format: "%.1f", waited), privacy: .public)s; scroll handler ran \(calls, privacy: .public) times since the stall began; last scroll state (\(age, privacy: .public) old): \(state, privacy: .public)")
        }
    }

    private func answerPing() {
        let recovered: (waited: Double, calls: Int)? = state.withLock { state in
            defer { state.pingSentAt = nil; state.stallReportedAt = nil }
            guard let sent = state.pingSentAt, state.stallReportedAt != nil else { return nil }
            return (Self.seconds(Self.elapsed(Self.now(), since: sent)), state.scrollHandlerCalls - state.callsAtStallStart)
        }
        guard let recovered else { return }
        logger.error("Main thread recovered after \(String(format: "%.1f", recovered.waited), privacy: .public)s; scroll handler ran \(recovered.calls, privacy: .public) times during the stall")
    }

    private static func seconds(_ nanoseconds: UInt64) -> Double { Double(nanoseconds) / 1_000_000_000 }
    /// Monotonic time that excludes system sleep, so sleeping is not a stall.
    private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    /// Saturates instead of trapping if a stored time is ever later than `now`.
    private static func elapsed(_ now: UInt64, since start: UInt64) -> UInt64 { now >= start ? now - start : 0 }
}
#endif
