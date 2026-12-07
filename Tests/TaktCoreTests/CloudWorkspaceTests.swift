import Foundation
import Testing
@testable import TaktCore

@Test func iCloudSeedsAnEmptyPhoneAndKeepsDeviceDataLocal() throws {
    let mac = UUID(), phone = UUID()
    var original = Snapshot()
    original.preferences.quickDraft = "Локальный черновик"
    original.accountSync = AccountSyncState(accountID: UUID().uuidString, name: "Локальный аккаунт")
    original.tickTick = TickTickSyncState(connectionID: UUID())
    original.appleCalendar = AppleCalendarState()
    let project = Project(name: "Личное")
    let tag = Tag(name: "Дом")
    original.projects = [project]
    original.tags = [tag]
    var task = Item(title: "Счёт", projectID: project.id)
    task.body = "Подробности"
    task.tagIDs = [tag.id]
    task.schedule = .day(try #require(Dates.calendar().date(from: DateComponents(year: 2026, month: 12, day: 4))))
    task.timedReminderOffsets = [5]
    task.checklist = [CheckItem(title: "Сверить")]
    task.checklist[0].tickTickID = "local-checklist-id"
    task.stickyOpen = true
    task.stickyFrame = [10, 20, 300, 400]
    original.items = [task]

    let published = try CloudWorkspace.reconcile(original, replicas: [], deviceID: mac)
    #expect(published.snapshot.items == original.items)
    #expect(published.snapshot.preferences == original.preferences)
    #expect(published.snapshot.accountSync == original.accountSync)
    #expect(published.snapshot.appleCalendar == original.appleCalendar)
    #expect(published.snapshot.tickTick == original.tickTick)

    let data = try JSONEncoder().encode(published.replica)
    let contents = String(decoding: data, as: UTF8.self)
    for localValue in ["quickDraft", "accountSync", "tickTickID", "stickyFrame", "local-checklist-id"] {
        #expect(!contents.contains(localValue))
    }
    let downloaded = try JSONDecoder().decode(CloudWorkspaceReplica.self, from: data)
    var empty = Snapshot()
    empty.preferences.timeZone = "America/Los_Angeles"
    let joined = try CloudWorkspace.reconcile(empty, replicas: [downloaded], deviceID: phone)
    var expected = task
    expected.stickyOpen = false
    expected.stickyFrame = nil
    expected.checklist[0].tickTickID = nil
    let westCoast = Dates.calendar(zone: empty.preferences.timeZone)
    expected.schedule = .day(try #require(westCoast.date(from: DateComponents(year: 2026, month: 12, day: 4))))
    #expect(joined.snapshot.items == [expected])
    #expect(joined.snapshot.projects == [project])
    #expect(joined.snapshot.tags == [tag])
    #expect(joined.snapshot.preferences == empty.preferences)
}

@Test func iCloudConvergesAfterIndependentFieldEditsAndDoesNotEcho() throws {
    let deviceA = UUID(), deviceB = UUID()
    var start = Snapshot()
    var task = Item(title: "Old")
    task.timedReminderOffsets = [5]
    start.items = [task]
    let seed = try CloudWorkspace.reconcile(start, replicas: [], deviceID: deviceA)
    var a = seed.snapshot
    var b = try CloudWorkspace.reconcile(Snapshot(), replicas: [seed.replica], deviceID: deviceB).snapshot
    a.items[0].title = "На Mac"
    b.items[0].body = "На iPhone"
    b.items[0].timedReminderOffsets = nil
    let uploadA = try CloudWorkspace.reconcile(a, replicas: [seed.replica], deviceID: deviceA)
    let uploadB = try CloudWorkspace.reconcile(b, replicas: [seed.replica], deviceID: deviceB)
    let combinedA = try CloudWorkspace.reconcile(uploadA.snapshot, replicas: [uploadB.replica, uploadA.replica], deviceID: deviceA)
    let combinedB = try CloudWorkspace.reconcile(uploadB.snapshot, replicas: [uploadA.replica, uploadB.replica], deviceID: deviceB)
    task.title = "На Mac"
    task.body = "На iPhone"
    task.timedReminderOffsets = nil
    #expect(combinedA.snapshot.items == [task])
    #expect(combinedB.snapshot.items == [task])
    let persisted = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(combinedB.snapshot))
    let retry = try CloudWorkspace.reconcile(persisted, replicas: [seed.replica], deviceID: deviceB)
    #expect(retry.replica == combinedB.replica)
    #expect(retry.snapshot == combinedB.snapshot)
}

@Test func iCloudRemovesProjectsWithoutDroppingConcurrentTasksAndBlocksStaleRestores() throws {
    let deviceA = UUID(), deviceB = UUID()
    var start = Snapshot()
    let project = Project(name: "Старый проект")
    start.projects = [project]
    start.items = [Item(title: "Старая задача", projectID: project.id)]
    let seed = try CloudWorkspace.reconcile(start, replicas: [], deviceID: deviceA)
    var removal = seed.snapshot
    removal.projects.removeAll()
    removal.items[0].projectID = nil
    removal.items[0].deleted = true
    let deleted = try CloudWorkspace.reconcile(removal, replicas: [seed.replica], deviceID: deviceA)

    var phone = try CloudWorkspace.reconcile(Snapshot(), replicas: [seed.replica], deviceID: deviceB).snapshot
    phone.items[0].title = "Название менялось до удаления"
    var newTask = Item(title: "Новая задача", projectID: project.id)
    newTask.section = "Работа"
    phone.items.append(newTask)
    let uploaded = try CloudWorkspace.reconcile(phone, replicas: [seed.replica], deviceID: deviceB)
    let combined = try CloudWorkspace.reconcile(deleted.snapshot, replicas: [uploaded.replica, deleted.replica], deviceID: deviceA)
    #expect(combined.snapshot.projects.isEmpty)
    #expect(combined.snapshot.items.count == 2)
    let old = try #require(combined.snapshot.items.first { $0.id == start.items[0].id })
    #expect(old.deleted)
    #expect(old.title == phone.items[0].title)
    let added = try #require(combined.snapshot.items.first { $0.id == newTask.id })
    #expect(added.projectID == nil && added.section == "Без раздела")

    let stale = try CloudWorkspace.reconcile(start, replicas: [combined.replica], deviceID: UUID())
    #expect(stale.snapshot.projects.isEmpty)
    #expect(stale.snapshot.items == combined.snapshot.items)
    #expect(try CloudWorkspace.reconcile(combined.snapshot, replicas: [uploaded.replica], deviceID: deviceA).replica == combined.replica)
}

@Test func iCloudResolvesConcurrentTagCyclesDeterministically() throws {
    let deviceA = UUID(), deviceB = UUID()
    var start = Snapshot()
    let one = Tag(name: "Первый"), two = Tag(name: "Второй")
    let child = Tag(name: "Дочерний", parentID: one.id)
    start.tags = [child, one, two]
    let seed = try CloudWorkspace.reconcile(start, replicas: [], deviceID: deviceA)
    var a = seed.snapshot
    var b = try CloudWorkspace.reconcile(Snapshot(), replicas: [seed.replica], deviceID: deviceB).snapshot
    a.tags[1].parentID = two.id
    b.tags[2].parentID = one.id
    let uploadA = try CloudWorkspace.reconcile(a, replicas: [seed.replica], deviceID: deviceA)
    let uploadB = try CloudWorkspace.reconcile(b, replicas: [seed.replica], deviceID: deviceB)
    let combinedA = try CloudWorkspace.reconcile(uploadA.snapshot, replicas: [uploadA.replica, uploadB.replica], deviceID: deviceA)
    let combinedB = try CloudWorkspace.reconcile(uploadB.snapshot, replicas: [uploadB.replica, uploadA.replica], deviceID: deviceB)
    #expect(combinedA.snapshot.tags == combinedB.snapshot.tags)
    #expect(combinedA.snapshot.tags.compactMap(\.parentID).count == 2)
    #expect(combinedA.snapshot.tags[0] == child)
    #expect(try CloudWorkspace.reconcile(combinedA.snapshot, replicas: [uploadB.replica], deviceID: deviceA).replica == combinedA.replica)
}

@Test func iCloudCompactsHardDeletedContentAndAllowsAnExplicitUndo() throws {
    let mac = UUID(), phone = UUID()
    var start = Snapshot()
    start.items = [Item(title: "Запись для удаления")]
    start.items[0].body = "Текст этой записи"
    let seed = try CloudWorkspace.reconcile(start, replicas: [], deviceID: mac)
    var cleaned = seed.snapshot
    cleaned.items.removeAll()
    let erased = try CloudWorkspace.reconcile(cleaned, replicas: [seed.replica], deviceID: mac)
    let encoded = try JSONEncoder().encode(erased.replica)
    let payload = String(decoding: encoded, as: UTF8.self)
    #expect(!payload.contains(start.items[0].title))
    #expect(!payload.contains(start.items[0].body))
    let stale = try CloudWorkspace.reconcile(start, replicas: [erased.replica, seed.replica], deviceID: phone)
    #expect(stale.snapshot.items.isEmpty)
    var restored = erased.snapshot
    restored.items = start.items
    let undone = try CloudWorkspace.reconcile(restored, replicas: [seed.replica, stale.replica], deviceID: mac)
    let received = try CloudWorkspace.reconcile(stale.snapshot, replicas: [undone.replica], deviceID: phone)
    #expect(received.snapshot.items == start.items)
}

@Test func iCloudRejectsAnUnknownReplicaFormatWithoutMutatingLocalData() throws {
    var start = Snapshot()
    start.items = [Item(title: "Локальная задача")]
    let seed = try CloudWorkspace.reconcile(start, replicas: [], deviceID: UUID())
    let data = try JSONEncoder().encode(seed.replica)
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json["version"] = 999
    let invalid = try JSONDecoder().decode(CloudWorkspaceReplica.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(throws: TaktError.self) {
        try CloudWorkspace.reconcile(start, replicas: [invalid], deviceID: UUID())
    }
    #expect(start.items.count == 1 && start.cloudWorkspace == nil)
}
