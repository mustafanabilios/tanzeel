import ActivityKit
import Foundation
import UIKit

/// Starts, updates and ends the download Live Activity (Lock Screen + Dynamic Island).
@MainActor
final class LiveActivityController {
    static let shared = LiveActivityController()

    private var activity: Activity<DownloadActivityAttributes>?
    private var lastPush = Date.distantPast
    private var lastState: DownloadActivityAttributes.ContentState?

    private init() {
        // Re-attach to an activity that survived an app relaunch; close duplicates.
        let existing = Activity<DownloadActivityAttributes>.activities
        activity = existing.first { $0.activityState == .active || $0.activityState == .stale }
        for other in existing where other.id != activity?.id {
            Task { await other.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private var isRunning: Bool {
        guard let activity else { return false }
        return activity.activityState == .active || activity.activityState == .stale
    }

    func sync(_ snapshot: DownloadSnapshot, force: Bool) {
        guard AppSettings.liveActivityEnabled else {
            endNow()
            return
        }

        if snapshot.isBusy {
            let state = Self.contentState(for: snapshot)
            if isRunning, let activity {
                let phaseChanged = state.phase != lastState?.phase
                guard force || phaseChanged || Date().timeIntervalSince(lastPush) >= 1 else { return }
                guard state != lastState else { return }
                push(state, to: activity)
            } else {
                start(with: state)
            }
        } else if let activity, isRunning {
            let final = Self.finalState(for: snapshot)
            self.activity = nil
            lastState = nil
            Task {
                await activity.end(ActivityContent(state: final, staleDate: nil),
                                   dismissalPolicy: .after(Date().addingTimeInterval(15 * 60)))
            }
        }
    }

    /// Used right before handing control back to iOS after background session events.
    func syncAndWait(_ snapshot: DownloadSnapshot) async {
        guard AppSettings.liveActivityEnabled, let activity, isRunning else { return }
        if snapshot.isBusy {
            let state = Self.contentState(for: snapshot)
            lastState = state
            lastPush = Date()
            await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)))
        } else {
            self.activity = nil
            lastState = nil
            await activity.end(ActivityContent(state: Self.finalState(for: snapshot), staleDate: nil),
                               dismissalPolicy: .after(Date().addingTimeInterval(15 * 60)))
        }
    }

    func endNow() {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    // MARK: - Private

    private func start(with state: DownloadActivityAttributes.ContentState) {
        // ActivityKit only allows starting an activity while the app is in the foreground.
        guard UIApplication.shared.applicationState != .background else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activity = try Activity.request(
                attributes: DownloadActivityAttributes(title: tr("تنزيل", "Download")),
                content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)),
                pushType: nil
            )
            lastPush = Date()
            lastState = state
        } catch {
            print("Live Activity request failed:", error)
        }
    }

    private func push(_ state: DownloadActivityAttributes.ContentState,
                      to activity: Activity<DownloadActivityAttributes>) {
        lastPush = Date()
        lastState = state
        // If the app stops pushing (process suspended), the activity turns "stale"
        // and the widget shows that the download continues in the background.
        let content = ActivityContent(state: state,
                                      staleDate: Date().addingTimeInterval(45),
                                      relevanceScore: 100)
        Task { await activity.update(content) }
    }

    private static func contentState(for s: DownloadSnapshot) -> DownloadActivityAttributes.ContentState {
        let phase: DownloadActivityAttributes.ContentState.Phase
        if s.activeCount == 0 {
            phase = .paused
        } else if s.speed > 0 {
            phase = .downloading
        } else {
            phase = .waiting
        }
        return .init(
            phase: phase,
            currentFileName: s.currentName,
            fractionCompleted: s.fraction,
            bytesWritten: s.writtenBytes,
            totalBytes: s.expectedBytes > 0 ? s.expectedBytes : -1,
            bytesPerSecond: phase == .downloading ? s.speed : 0,
            secondsRemaining: phase == .downloading ? s.eta : nil,
            activeCount: s.activeCount,
            completedCount: s.completedInBatch,
            totalCount: max(s.batchTotal, 1),
            updatedAt: Date(),
            language: L10n.current
        )
    }

    private static func finalState(for s: DownloadSnapshot) -> DownloadActivityAttributes.ContentState {
        let failedOnly = s.completedInBatch == 0 && s.failedCount > 0
        return .init(
            phase: failedOnly ? .failed : .finished,
            currentFileName: s.lastFinishedName.isEmpty ? s.currentName : s.lastFinishedName,
            fractionCompleted: failedOnly ? s.fraction : 1,
            bytesWritten: s.writtenBytes,
            totalBytes: s.expectedBytes > 0 ? s.expectedBytes : -1,
            bytesPerSecond: 0,
            secondsRemaining: nil,
            activeCount: 0,
            completedCount: s.completedInBatch,
            totalCount: max(s.batchTotal, 1),
            updatedAt: Date(),
            language: L10n.current
        )
    }
}
