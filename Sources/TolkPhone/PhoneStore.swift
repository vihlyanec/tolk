import Foundation
import Observation
import TaktCore
import UIKit

struct PhoneUndoOffer: Identifiable {
    let id = UUID()
    let message: String
    let expiresAt: ContinuousClock.Instant

    var remainingSeconds: Int {
        let remaining = ContinuousClock.now.duration(to: expiresAt).components
        return max(0, Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0))
    }
}

@MainActor @Observable final class PhoneStore {
    private(set) var snapshot = Snapshot()
    private(set) var undoOffer: PhoneUndoOffer?
    var errorMessage: String?
    let notifications = PhoneNotifications()
    private var database: Database?
    private let directory: URL
    @ObservationIgnored private var recentActions: [PendingUndo] = []
    @ObservationIgnored private var undoExpiration: Task<Void, Never>?

    private struct PendingUndo {
        let offer: PhoneUndoOffer
        let edit: SnapshotEdit
    }

    @ObservationIgnored private(set) lazy var cloud = CloudDriveSync(
        storageURL: directory.appendingPathComponent("icloud-drive.json"),
        snapshot: { [weak self] in
            guard let self, self.database != nil else { throw TaktError.storage("Хранилище задач недоступно") }
            return self.snapshot
        },
        save: { [weak self] incoming in
            guard let self else { throw TaktError.storage("Хранилище задач недоступно") }
            try self.persist(incoming)
        }
    )

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("Tolk", isDirectory: true)) {
        self.directory = directory
        do {
            let database = try Database(url: directory.appendingPathComponent("tolk.sqlite"))
            snapshot = try database.load()
            self.database = database
        } catch {
            errorMessage = "Не удалось открыть задачи. \(error.localizedDescription)"
        }
    }

    @discardableResult func save(_ draft: Item, previous: Item? = nil, stagedTags: [Tag] = []) -> Bool {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        var next = snapshot
        if let previous {
            guard let index = next.items.firstIndex(where: { $0.id == previous.id && !$0.deleted }) else {
                errorMessage = previous.kind == .note ? "Заметка удалена на другом устройстве." : "Задача удалена на другом устройстве."
                return false
            }
            var item = next.items[index]
            if draft.title != previous.title { item.title = title }
            if draft.body != previous.body { item.body = draft.body }
            let moved = draft.projectID != previous.projectID || draft.section != previous.section
            if moved {
                item.projectID = draft.projectID
                item.section = draft.section
            }
            if draft.tagIDs != previous.tagIDs { item.tagIDs = draft.tagIDs }
            if draft.priority != previous.priority { item.priority = draft.priority }
            if draft.schedule != previous.schedule { item.schedule = draft.schedule }
            if draft.duration != previous.duration { item.duration = draft.duration }
            if draft.checklist != previous.checklist { item.checklist = draft.checklist }
            if draft.reminderMinutes != previous.reminderMinutes { item.reminderMinutes = draft.reminderMinutes }
            if draft.timedReminderOffsets != previous.timedReminderOffsets { item.timedReminderOffsets = draft.timedReminderOffsets }
            if draft.allDayReminders != previous.allDayReminders { item.allDayReminders = draft.allDayReminders }
            repairPlacement(of: &item, in: next, checkSection: moved)
            guard item != next.items[index] else { return true }
            item.modified = .now
            next.items[index] = item
        } else {
            var item = draft
            item.title = title
            item.created = .now
            item.modified = item.created
            if item.kind == .task { resolveCaptureTags(for: &item, staged: stagedTags, snapshot: &next) }
            repairPlacement(of: &item, in: next, checkSection: true)
            next.items.append(item)
        }
        return commit(next)
    }

    private func resolveCaptureTags(for item: inout Item, staged: [Tag], snapshot: inout Snapshot) {
        func resolve(_ name: String, preferred: Tag? = nil) -> UUID {
            if let existing = snapshot.tags.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                return existing.id
            }
            let tag = preferred ?? Tag(name: name)
            snapshot.tags.append(tag)
            return tag.id
        }

        item.tagIDs = item.tagIDs.map { id in
            guard let tag = staged.first(where: { $0.id == id }) else { return id }
            return resolve(tag.name, preferred: tag)
        }
        item.tagIDs.append(contentsOf: Hashtags.names(in: item.body).map { resolve($0) })
        var seen = Set<UUID>()
        item.tagIDs.removeAll { !seen.insert($0).inserted }
    }

    func toggleCompletion(_ selected: Item) {
        guard let current = snapshot.items.first(where: { $0.id == selected.id }),
              current.kind == .task, !current.deleted, current.wontDoAt == nil else { return }
        let before = snapshot
        var next = snapshot
        next.toggleTaskCompletion(current, calendar: Dates.calendar(zone: snapshot.preferences.timeZone))
        guard commit(next) else { return }
        offerUndo(before: before, message: current.completed ? "Задача возвращена" : "Задача выполнена")
        if hapticsEnabled {
            if current.completed { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            else { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    func delete(_ selected: Item) {
        guard let index = snapshot.items.firstIndex(where: { $0.id == selected.id && !$0.deleted }) else { return }
        let before = snapshot
        var next = snapshot
        next.items[index].deleted = true
        next.items[index].stickyOpen = false
        next.items[index].modified = .now
        let item = snapshot.items[index]
        if item.isActiveTask {
            next.appendNextTaskOccurrence(of: item, calendar: Dates.calendar(zone: snapshot.preferences.timeZone), at: .now)
        }
        guard commit(next) else { return }
        offerUndo(before: before, message: item.kind == .note ? "Заметка удалена" : "Задача удалена")
        if hapticsEnabled { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
    }

    func undo(_ id: UUID) {
        guard let action = recentActions.last, action.offer.id == id, action.offer.expiresAt > ContinuousClock.now else {
            updateUndoOffer()
            return
        }
        do {
            let restored = try action.edit.restoring(in: snapshot)
            guard commit(restored) else { return }
            recentActions.removeLast()
            updateUndoOffer()
            if hapticsEnabled { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        } catch {
            errorMessage = "Не удалось отменить действие. \(error.localizedDescription)"
        }
    }

    private func offerUndo(before: Snapshot, message: String) {
        let offer = PhoneUndoOffer(message: message, expiresAt: ContinuousClock.now.advanced(by: .seconds(10)))
        recentActions.append(PendingUndo(offer: offer, edit: SnapshotEdit(before: before, after: snapshot)))
        updateUndoOffer()
    }

    private func updateUndoOffer() {
        let now = ContinuousClock.now
        recentActions.removeAll { $0.offer.expiresAt <= now }
        undoOffer = recentActions.last?.offer
        undoExpiration?.cancel()
        guard let deadline = undoOffer?.expiresAt else { return }
        undoExpiration = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            self?.updateUndoOffer()
        }
    }

    var hapticsEnabled: Bool { snapshot.preferences.completionHapticsEnabled ?? true }

    @discardableResult func updatePreferences(_ update: (inout Preferences) -> Void) -> Bool {
        var next = snapshot
        update(&next.preferences)
        guard next != snapshot else { return true }
        do {
            try persist(next)
            return true
        } catch {
            errorMessage = "Настройки не сохранены. \(error.localizedDescription)"
            return false
        }
    }

    func synchronize() async {
        await cloud.synchronize()
        await refreshNotifications()
    }

    func refreshNotifications() async { await notifications.synchronize(snapshot) }

    private func repairPlacement(of item: inout Item, in snapshot: Snapshot, checkSection: Bool) {
        let project = snapshot.projects.first { $0.id == item.projectID && $0.kind == item.kind }
        item.projectID = project?.id
        if project == nil || (checkSection && project?.sections.contains(item.section) != true) { item.section = "Без раздела" }
        let tagIDs = Set(snapshot.tags.map(\.id))
        item.tagIDs.removeAll { !tagIDs.contains($0) }
    }

    private func commit(_ changed: Snapshot) -> Bool {
        guard changed != snapshot else { return true }
        var next = changed
        next.recordTaskChanges(since: snapshot)
        do {
            try persist(next)
            cloud.requestSync()
            return true
        } catch {
            errorMessage = "Изменение не сохранено. \(error.localizedDescription)"
            return false
        }
    }

    private func persist(_ next: Snapshot) throws {
        guard let database else { throw TaktError.storage("Хранилище задач недоступно") }
        let refreshReminders = snapshot.items != next.items ||
            snapshot.preferences.defaultTimedReminderOffsets != next.preferences.defaultTimedReminderOffsets ||
            snapshot.preferences.defaultAllDayReminders != next.preferences.defaultAllDayReminders
        try database.save(next)
        snapshot = next
        if refreshReminders { Task { [weak self] in await self?.refreshNotifications() } }
    }
}
