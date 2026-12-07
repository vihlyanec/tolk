import Foundation
import Observation
import TaktCore
import UserNotifications

@MainActor @Observable final class PhoneNotifications {
    private(set) var authorizationStatus: UNAuthorizationStatus?
    private(set) var alertSetting: UNNotificationSetting?
    private(set) var pendingCount = 0
    private(set) var nextReminder: Date?
    private(set) var errorMessage: String?
    private(set) var testScheduled = false

    var isAuthorized: Bool {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }

    @ObservationIgnored private let center: UNUserNotificationCenter
    @ObservationIgnored private let delegate = PhoneNotificationDelegate()
    @ObservationIgnored private var latestSnapshot: Snapshot?
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
        center.delegate = delegate
    }

    func synchronize(_ snapshot: Snapshot) async {
        latestSnapshot = snapshot
        if worker == nil {
            worker = Task { [weak self] in
                await self?.reconcileLatest()
            }
        }
        await worker?.value
    }

    func requestAuthorization(for snapshot: @autoclosure () -> Snapshot) async {
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
            await synchronize(snapshot())
        } catch {
            errorMessage = "Не удалось запросить разрешение: \(error.localizedDescription)"
        }
    }

    @discardableResult func sendTest() async -> Bool {
        testScheduled = false
        guard await refreshAuthorization() else {
            errorMessage = "Разрешите уведомления «Толка», чтобы проверить их."
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = "Толк"
        content.body = "Тестовое уведомление"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "tolk-test-notification",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        )
        do {
            try await center.add(request)
            testScheduled = true
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Не удалось запланировать тестовое уведомление: \(error.localizedDescription)"
            return false
        }
    }

    private func reconcileLatest() async {
        defer { worker = nil }
        while let snapshot = latestSnapshot {
            latestSnapshot = nil
            await reconcile(snapshot)
        }
    }

    private func reconcile(_ snapshot: Snapshot) async {
        let allowed = await refreshAuthorization()
        let pending = await center.pendingNotificationRequests()
        let existing = pending.filter { $0.identifier.hasPrefix("task-") }
        guard latestSnapshot == nil else { return }
        guard allowed else {
            center.removePendingNotificationRequests(withIdentifiers: existing.map(\.identifier))
            pendingCount = 0
            nextReminder = nil
            return
        }

        let delivered = await center.deliveredNotifications()
        let deliveredIDs = Set(delivered.map(\.request.identifier))
        let plan = NotificationPlan.events(snapshot: snapshot).filter { !deliveredIDs.contains($0.identifier) }
        let wanted = Set(plan.map(\.identifier))
        guard latestSnapshot == nil else { return }
        center.removePendingNotificationRequests(withIdentifiers: existing.map(\.identifier).filter { !wanted.contains($0) })

        var firstFailure: Error?
        for reminder in plan where reminder.fire > Date() {
            guard latestSnapshot == nil else { return }
            if existing.contains(where: { Self.matches($0, reminder: reminder) }) { continue }
            do { try await center.add(Self.request(for: reminder)) }
            catch { firstFailure = firstFailure ?? error }
        }

        let scheduled = await center.pendingNotificationRequests().filter { wanted.contains($0.identifier) }
        guard latestSnapshot == nil else { return }
        pendingCount = scheduled.count
        nextReminder = scheduled.compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() }.min()
        errorMessage = firstFailure.map { "Не удалось запланировать напоминание: \($0.localizedDescription)" }
    }

    private func refreshAuthorization() async -> Bool {
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        alertSetting = settings.alertSetting
        return isAuthorized
    }

    private static func request(for reminder: PlannedReminder) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = "Напоминание о задаче"
        content.sound = .default
        content.threadIdentifier = "task-\(reminder.itemID.uuidString)"
        content.userInfo = ["itemID": reminder.itemID.uuidString, "formatVersion": 1]

        // A reminder already represents an instant. UTC avoids selecting the other occurrence of a repeated local time.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reminder.fire)
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        return UNNotificationRequest(
            identifier: reminder.identifier,
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
    }

    private static func matches(_ request: UNNotificationRequest, reminder: PlannedReminder) -> Bool {
        request.identifier == reminder.identifier && request.content.title == reminder.title &&
        request.content.userInfo["formatVersion"] as? Int == 1
    }
}

private final class PhoneNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
