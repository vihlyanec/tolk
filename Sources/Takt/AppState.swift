import Foundation
import Observation
import TaktCore

enum Area: String, CaseIterable { case tasks, calendar, notes, focus, analytics }
enum Scope: Hashable { case all, inbox, today, week, completed, wontDo, trash, project(UUID), tag(UUID) }
enum Grouping: String, CaseIterable { case date = "Дата", project = "Проект", section = "Раздел", priority = "Приоритет", tag = "Тег", none = "Без группировки" }
enum Sorting: String, CaseIterable { case manual = "Вручную", date = "Время", priority = "Приоритет", title = "Название", duration = "Длительность" }
struct TaskGroup: Identifiable { let id: String; var items: [Item] }

@Observable final class AppState {
    let pomodoro: PomodoroController
    var pendingFocusTask: Item?
    var data: Snapshot {
        didSet {
            widgetDataChanged?(oldValue)
            if let cloudDriveSync, !applyingCloudSnapshot,
               oldValue.items != data.items || oldValue.projects != data.projects || oldValue.tags != data.tags {
                cloudDriveSync.requestSync()
            }
        }
    }
    @ObservationIgnored var widgetDataChanged: ((Snapshot) -> Void)?
    var area: Area = .tasks
    var scope: Scope = .all
    var selectedID: UUID?
    var calendarEditingID: UUID?
    var projectDeletionInSettings = false
    var pendingProjectDeletion: Project?
    var calendarPasteTarget: Schedule?
    var pendingRecurringDeletion: Item?
    var draggingID: UUID?
    var dragOffsetMinutes = 0
    var dragSessionID = UUID()
    var search = ""
    var anchor = Date()
    var calendarMode = "Неделя"
    var queueInboxOnly = false
    var queueSorting: Sorting = .manual
    var queueProjectID: UUID?
    var queueTagID: UUID?
    var queuePriority: Int?
    var queueDateFilter = "Без времени"
    var queueSearch = ""
    var appUpdater: AppUpdater?
    var phoneUpdater: PhoneUpdater?
    var accountService: AccountService?
    var syncCoordinator: SyncCoordinator?
    var cloudDriveSync: CloudDriveSync?
    var externalEventID: UUID?
    var errorMessage: String?
    var notice: String?
    var inspectorVisible = true
    var sidebarVisible = true
    var sheet: CreationKind?
    var taskCreationPresented = false
    var taskActionsID: UUID?
    var tableCopyReceipt: UUID?
    @ObservationIgnored var showQuick: (Date?) -> Void = { _ in }
    @ObservationIgnored var showRangeQuick: (Date, Int) -> Void = { _, _ in }
    @ObservationIgnored var showSticky: (UUID?) -> Void = { _ in }
    @ObservationIgnored var showSettings: () -> Void = {}
    @ObservationIgnored var showFocusTimer: () -> Void = {}
    @ObservationIgnored var showMainForTaskLink: () -> Void = {}
    @ObservationIgnored var didSave: () -> Void = {}
    @ObservationIgnored var onTaskCompleted: (Preferences) -> Void = { _ in }
    @ObservationIgnored private let database: Database?
    @ObservationIgnored private let memoryOnly: Bool
    @ObservationIgnored private var appliedAccountFocus: String?
    @ObservationIgnored private var applyingCloudSnapshot = false
    @ObservationIgnored private var past: [SnapshotEdit] = []
    @ObservationIgnored private var future: [SnapshotEdit] = []
    @ObservationIgnored private var backupDay = ""
    @ObservationIgnored private var pendingQuickDraft: QuickCaptureDraft?
    @ObservationIgnored private var quickDraftSaveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingDocumentBodies: [UUID: String] = [:]
    @ObservationIgnored private var documentSaveTask: Task<Void, Never>?
    let dataURL: URL

    init(demo: Bool = false, storageURL: URL? = nil) {
        memoryOnly = demo
        let syncTest = Bundle.main.bundleIdentifier == "local.takt.synctest" || ProcessInfo.processInfo.arguments.contains("--sync-test")
        let supportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Takt", isDirectory: true).appendingPathComponent("takt.sqlite")
        dataURL = storageURL ?? (syncTest ? URL(fileURLWithPath: ProcessInfo.processInfo.environment["TOLK_SYNC_TEST_DATA"] ?? "/private/tmp/tolk-sync-isolated/takt.sqlite") : supportURL)
        pomodoro = PomodoroController(url: demo ? nil : dataURL.deletingLastPathComponent().appendingPathComponent("pomodoro.json"))
        if demo && storageURL == nil { database = nil; data = Self.demo(); return }
        do {
            let db = try Database(url: dataURL); var snapshot = try db.load()
            if demo && snapshot == Snapshot() {
                snapshot = Self.demo()
                var inboxTask = Item(title: "Сверить смету с подрядчиком")
                inboxTask.schedule = .day(Dates.calendar().startOfDay(for: .now))
                inboxTask.priority = 1
                snapshot.items += [inboxTask, Item(title: "Разобрать черновики")]
                try db.save(snapshot)
            }
            if snapshot.preferences.calendarUXVersion != 2 {
                if snapshot.preferences.hourHeight == 64 { snapshot.preferences.hourHeight = 96 }
                snapshot.preferences.calendarUXVersion = 2
            }
            data = snapshot; database = db
        }
        catch { data = Snapshot(); database = nil; errorMessage = "Данные не открыты: \(error.localizedDescription). Запись заблокирована. База: \(dataURL.path)" }
    }
    func configureAccountFocus() {
        pomodoro.didFinishFocus = { [weak self] completion in
            self?.recordFocusCompletion(completion)
        }
        if data.preferences.focusSession == nil, pomodoro.session != nil {
            let existing = pomodoro.sharedSession
            change(undo:false) { $0.preferences.focusSession = existing }
        }
        pomodoro.didChange = { [weak self] value in
            guard let self else { return }
            self.appliedAccountFocus = value
            self.change { $0.preferences.focusSession = value }
        }
        acceptAccountFocus()
        pomodoro.observeFocusDeadline()
    }
    func acceptAccountFocus() {
        guard let value = data.preferences.focusSession, value != appliedAccountFocus else { return }
        do { try pomodoro.acceptSharedSession(value); appliedAccountFocus = value }
        catch { errorMessage = error.localizedDescription }
    }
    func startFocus(_ item: Item) {
        guard item.isActiveTask else { return }
        if let current = pomodoro.session {
            if current.taskID == item.id { area = .focus }
            else { pendingFocusTask = item }
        } else { pomodoro.start(item); area = .focus }
    }
    /// Resolve the current record rather than trusting a potentially stale banner.
    @discardableResult func focusFromNotification(_ id: UUID) -> Bool {
        guard let item = item(id), item.isActiveTask else { return false }
        if let current = pomodoro.session {
            if current.taskID == id, current.phase == .focus, current.seconds(at: Date()) > 0 {
                if current.deadline == nil { pomodoro.resume() }
            } else { pendingFocusTask = item }
        } else { pomodoro.start(item) }
        return true
    }
    var calendar: Calendar { Dates.calendar(zone: data.preferences.timeZone) }
    var isDemo: Bool { memoryOnly }
    var widgetDataAvailable: Bool { database != nil }
    var isSyncTest: Bool { Bundle.main.bundleIdentifier == "local.takt.synctest" || ProcessInfo.processInfo.arguments.contains("--sync-test") }
    var canSyncViaCloudDrive: Bool { database != nil && !isDemo && !isSyncTest }
    var selected: Item? { data.items.first { $0.id == selectedID } }
    var draggingItem: Item? { draggingID.flatMap(item) }
    func beginDrag(_ item: Item, offset: Int = 0) -> NSItemProvider {
        draggingID = item.id; dragOffsetMinutes = offset; dragSessionID = UUID()
        return NSItemProvider(object: item.id.uuidString as NSString)
    }
    func endDrag() { draggingID = nil; dragOffsetMinutes = 0; dragSessionID = UUID() }
    func select(_ id: UUID) {
        selectedID = id; inspectorVisible = true
        if item(id)?.kind == .note { area = .notes }
    }
    func filterByTag(_ id: UUID) { if area == .calendar { area = .tasks }; scope = .tag(id); search = ""; selectedID = nil }
    func commitHashtags(_ id: UUID) {
        guard let item = item(id), !item.deleted else { return }
        let names = Hashtags.names(in: item.title + "\n" + item.body)
        change { snapshot in
            guard let index = snapshot.items.firstIndex(where: { $0.id == id }) else { return }
            for name in names {
                let tag: Tag
                if let existing = snapshot.tags.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) { tag = existing }
                else { tag = Tag(name: name, color: ProjectTagPalette.nextColor(in: snapshot)); snapshot.tags.append(tag) }
                if !snapshot.items[index].tagIDs.contains(tag.id) { snapshot.items[index].tagIDs.append(tag.id) }
            }
        }
    }
    func selectCalendar(_ id: UUID) { selectedID = id; calendarEditingID = id }
    var activeProjects: [Project] { data.projects.filter { !$0.archived } }
    var scopeKey: String { "\(area.rawValue)-\(String(describing: scope))" }
    var grouping: Grouping {
        get { Grouping(rawValue: data.preferences.grouping[scopeKey] ?? "") ?? (project == nil ? .date : .section) }
        set { change { $0.preferences.grouping[scopeKey] = newValue.rawValue } }
    }
    var sorting: Sorting {
        get { Sorting(rawValue: data.preferences.sorting[scopeKey] ?? "") ?? .manual }
        set { change { $0.preferences.sorting[scopeKey] = newValue.rawValue } }
    }
    var project: Project? { if case .project(let id) = scope { data.projects.first { $0.id == id } } else { nil } }
    var title: String {
        switch scope {
        case .all: area == .notes ? "Заметки" : "Все задачи"
        case .inbox: "Входящие"; case .today: "Сегодня"; case .week: "Следующие 7 дней"
        case .completed: "Завершённые"; case .wontDo: "Не буду выполнять"; case .trash: "Корзина"
        case .project(let id): data.projects.first { $0.id == id }?.name ?? "Проект"
        case .tag(let id): "#" + (data.tags.first { $0.id == id }?.name ?? "Тег")
        }
    }
    func change(undo: Bool = true, notifyServices: Bool = true, _ mutate: (inout Snapshot) -> Void) {
        guard database != nil || memoryOnly else { return }
        let previous = data
        var next = previous; mutate(&next)
        if undo {
            next.recordTaskChanges(since: previous)
            SyncEngine.enqueueChanges(in: &next)
        }
        do { try AccountEngine.enqueue(in: &next) }
        catch { errorMessage = "Не сохранено: " + error.localizedDescription; return }
        guard next != previous else { return }
        do {
            try persist(next)
            if undo { past.append(SnapshotEdit(before: previous, after: next)); if past.count > 80 { past.removeFirst() }; future.removeAll() }
            data = next
            if notifyServices { didSave() }
        } catch { errorMessage = "Не сохранено: \(error.localizedDescription). Изменение не применено." }
    }
    private func persist(_ snapshot: Snapshot) throws {
        _ = try snapshot.validated()
        guard let database else { return }
        let day = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
        if backupDay != day {
            let folder = dataURL.deletingLastPathComponent().appendingPathComponent("Backups")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent("\(day).sqlite")
            if !FileManager.default.fileExists(atPath: target.path) { try database.backup(to: target) }
            backupDay = day
        }
        try database.save(snapshot)
    }
    func snapshotForCloudDrive() throws -> Snapshot {
        guard canSyncViaCloudDrive, flushDocumentBodies() else {
            throw TaktError.storage("Сначала сохраните локальные изменения, чтобы продолжить синхронизацию.")
        }
        return data
    }
    func saveCloudSnapshot(_ snapshot: Snapshot) throws {
        guard canSyncViaCloudDrive else { throw TaktError.storage("База на этом Mac недоступна.") }
        var next = data
        next.items = snapshot.items
        next.projects = snapshot.projects
        next.tags = snapshot.tags
        next.cloudWorkspace = snapshot.cloudWorkspace
        let contentChanged = data.items != next.items || data.projects != next.projects || data.tags != next.tags
        if contentChanged {
            SyncEngine.enqueueChanges(in: &next)
            try AccountEngine.enqueue(in: &next)
        }
        guard next != data else { return }
        try persist(next)
        applyingCloudSnapshot = true
        data = next
        applyingCloudSnapshot = false
        if contentChanged { didSave() }
    }
    func queueQuickDraft(_ draft: QuickCaptureDraft) {
        // Keystrokes stay in the editor's local state. Do not invalidate the main
        // calendar/list or encode, validate and fsync the entire snapshot here.
        pendingQuickDraft = draft
        quickDraftSaveTask?.cancel()
        quickDraftSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.flushQuickDraft()
        }
    }
    func flushQuickDraft() {
        quickDraftSaveTask?.cancel(); quickDraftSaveTask = nil
        guard let draft = pendingQuickDraft else { return }
        pendingQuickDraft = nil
        // A draft does not change tasks, reminders, shortcuts or the sync outbox.
        change(undo: false, notifyServices: false) { draft.apply(to: &$0.preferences) }
    }
    func clearQuickDraft() {
        quickDraftSaveTask?.cancel(); quickDraftSaveTask = nil; pendingQuickDraft = nil
        change(undo: false, notifyServices: false) { QuickCaptureDraft().apply(to: &$0.preferences) }
    }
    func documentBody(_ id: UUID) -> String {
        pendingDocumentBodies[id] ?? item(id)?.body ?? ""
    }
    func queueDocumentBody(_ text: String, for id: UUID) {
        pendingDocumentBodies[id] = text
        documentSaveTask?.cancel()
        documentSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.flushDocumentBodies()
        }
    }
    @discardableResult
    func flushDocumentBody(_ id: UUID, finalizeTags: Bool = false) -> Bool {
        guard let text = pendingDocumentBodies.removeValue(forKey: id) else {
            if finalizeTags { commitHashtags(id) }
            return true
        }
        guard let current = item(id), !current.deleted else {
            pendingDocumentBodies[id] = text
            errorMessage = "Не удалось сохранить текст. Восстановите запись перед сохранением."
            return false
        }
        if current.body != text {
            update(id, finalizeTags: finalizeTags) { $0.body = text }
            if item(id)?.body != text {
                pendingDocumentBodies[id] = text
                return false
            }
        } else if finalizeTags { commitHashtags(id) }
        return true
    }
    @discardableResult
    func flushDocumentBodies() -> Bool {
        documentSaveTask?.cancel()
        documentSaveTask = nil
        for id in Array(pendingDocumentBodies.keys) { flushDocumentBody(id) }
        return pendingDocumentBodies.isEmpty
    }
    func update(_ id: UUID, finalizeTags: Bool = false, _ action: (inout Item) -> Void) {
        let projected = item(id)
        change { snapshot in
            if !snapshot.items.contains(where: { $0.id == id }), let projected { snapshot.items.append(projected) }
            guard let index = snapshot.items.firstIndex(where: { $0.id == id }) else { return }
            let previous = snapshot.items[index]
            action(&snapshot.items[index]); snapshot.items[index].modified = Date()
            if previous.title != snapshot.items[index].title || previous.body != snapshot.items[index].body {
                let text = snapshot.items[index].title + "\n" + snapshot.items[index].body
                let names = Hashtags.names(in: text)
                let finished = finalizeTags ? names : Hashtags.names(in: snapshot.items[index].title, terminatedOnly: true) + Hashtags.names(in: snapshot.items[index].body, terminatedOnly: true)
                for name in names {
                    var tag = snapshot.tags.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
                    if tag == nil && finished.contains(name) {
                        let created = Tag(name: name, color: ProjectTagPalette.nextColor(in: snapshot)); snapshot.tags.append(created); tag = created
                    }
                    if let tag, !snapshot.items[index].tagIDs.contains(tag.id) { snapshot.items[index].tagIDs.append(tag.id) }
                }
            }
        }
    }
    func add(_ item: Item) { change { $0.items.append(item) }; selectedID = item.id }
    func createSection(_ name: String, in projectID: UUID) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Введите название этапа" }
        guard let project = data.projects.first(where: { $0.id == projectID && !$0.archived }) else { return "Проект недоступен" }
        guard !project.sections.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return "Этап с таким названием уже есть" }
        change { snapshot in
            if let index = snapshot.projects.firstIndex(where: { $0.id == projectID }) { snapshot.projects[index].sections.append(name) }
        }
        return data.projects.first(where: { $0.id == projectID })?.sections.contains(name) == true ? nil : "Не удалось сохранить этап"
    }
    @discardableResult
    func moveSection(_ source: String, to target: String, in projectID: UUID) -> Bool {
        guard source != target,
              let project = data.projects.firstIndex(where: { $0.id == projectID && $0.kind == .task && !$0.archived }) else { return false }
        var ordered = data.projects[project].sections
        guard let from = ordered.firstIndex(of: source), let to = ordered.firstIndex(of: target) else { return false }
        ordered.remove(at: from)
        ordered.insert(source, at: to)
        change { $0.projects[project].sections = ordered }
        return data.projects[project].sections == ordered
    }
    @discardableResult func capture(_ parsed: ParsedTask, body: String = "", initialDate: Date? = nil, defaultSection: String? = nil) -> UUID? {
        guard !parsed.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var item = parsed.item(); item.body = body
        if item.projectID == nil, let project, project.kind == .task { item.projectID = project.id }
        if parsed.section == nil, let defaultSection, let project, item.projectID == project.id,
           project.sections.contains(defaultSection) { item.section = defaultSection }
        if case .tag(let id) = scope, !item.tagIDs.contains(id) { item.tagIDs.append(id) }
        if item.schedule == .unscheduled {
            if let initialDate { item.schedule = .timed(initialDate) }
            else if area == .tasks && (scope == .today || scope == .week) { item.schedule = .day(calendar.startOfDay(for: Date())) }
        }
        return capture(item)
    }
    /// Complete form submission uses only its draft, without list context defaults.
    @discardableResult func capture(_ draft: Item) -> UUID? {
        guard draft.kind == .task, !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !data.items.contains(where: { $0.id == draft.id }) else { return nil }
        if let id = draft.projectID, !activeProjects.contains(where: { $0.id == id && $0.kind == .task }) {
            errorMessage = "Проект больше недоступен. Выберите другой проект или Входящие."; return nil
        }
        guard draft.tagIDs.allSatisfy({ id in data.tags.contains { $0.id == id } }) else {
            errorMessage = "Один из тегов удалён. Обновите выбор тегов."; return nil
        }
        var item = draft
        item.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        change { snapshot in
            for name in Hashtags.names(in: item.body) {
                var tag = snapshot.tags.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
                if tag == nil { let created = Tag(name: name, color: ProjectTagPalette.nextColor(in: snapshot)); snapshot.tags.append(created); tag = created }
                if let tag, !item.tagIDs.contains(tag.id) { item.tagIDs.append(tag.id) }
            }
            snapshot.items.append(item)
        }
        selectedID = item.id
        guard data.items.contains(where: { $0.id == item.id }) else { return nil }
        if scope == .completed || scope == .wontDo || scope == .trash { scope = .inbox }
        return item.id
    }
    func complete(_ id: UUID) {
        guard let item = item(id), item.kind == .task, !item.deleted, item.wontDoAt == nil else { return }
        change { snapshot in
            snapshot.toggleTaskCompletion(item, calendar: calendar)
        }
        if !item.completed, data.items.first(where: { $0.id == id })?.completed == true {
            onTaskCompleted(data.preferences)
        }
    }
    func toggleWontDo(_ id: UUID) {
        guard let item = item(id), item.kind == .task, !item.deleted, !item.completed else { return }
        change { snapshot in
            if !snapshot.items.contains(where: { $0.id == id }) { snapshot.items.append(item) }
            guard let index = snapshot.items.firstIndex(where: { $0.id == id }) else { return }
            let now = Date()
            snapshot.items[index].wontDoAt = item.wontDoAt == nil ? now : nil
            snapshot.items[index].modified = now
            if item.wontDoAt == nil { snapshot.appendNextTaskOccurrence(of: item, calendar: calendar, at: now) }
        }
    }
    func schedule(_ id: UUID, at date: Date) { update(id) { $0.schedule = .timed(date) } }
    func unschedule(_ id: UUID, clearDay: Bool = false) {
        update(id) { item in item.schedule = clearDay ? .unscheduled : item.schedule.date.map { .day(calendar.startOfDay(for: $0)) } ?? .unscheduled }
    }
    @discardableResult func returnToQueue(_ id: UUID, intoInbox: Bool? = nil, clearDate: Bool? = nil) -> Bool {
        guard let value = item(id), value.isActiveTask else { endDrag(); return false }
        let inbox = intoInbox ?? queueInboxOnly
        if inbox {
            // Inbox is a destination, not just a visibility filter. Move and clear
            // the schedule atomically so one Undo restores both project and time.
            update(id) { item in
                item.projectID = nil; item.section = "Без раздела"; item.schedule = .unscheduled
            }
        } else {
            unschedule(id, clearDay: clearDate ?? (queueDateFilter == "Без даты"))
        }
        endDrag(); if calendarEditingID == id { calendarEditingID = nil }
        guard let saved = data.items.first(where: { $0.id == id }), !saved.schedule.isTimed,
              !inbox || (saved.projectID == nil && saved.schedule == .unscheduled) else { return false }
        if queueInboxOnly == inbox && !queue.contains(where: { $0.id == id }) {
            resetQueueFilters()
        }
        return true
    }
    func delete(_ id: UUID) {
        guard flushDocumentBody(id) else { return }
        guard let value = item(id), !value.deleted else { return }
        if value.kind == .task && value.recurrence != .none {
            calendarEditingID = nil
            pendingRecurringDeletion = value
        } else { deleteConfirmed(value, following: false) }
    }
    func confirmRecurringDeletion(following: Bool) {
        guard let value = pendingRecurringDeletion else { return }
        pendingRecurringDeletion = nil
        deleteConfirmed(value, following: following)
    }
    private func deleteConfirmed(_ value: Item, following: Bool) {
        let source = RecurringCalendar.sourceID(for: value, in: data.items)
        let cutoff = value.recurrenceOriginalDate ?? value.schedule.date
        change { snapshot in
            if !snapshot.items.contains(where: { $0.id == value.id }) { snapshot.items.append(value) }
            let family = Set(snapshot.items.filter { RecurringCalendar.sourceID(for: $0, in: snapshot.items) == source }.map(\.id))
            for i in snapshot.items.indices {
                if following && family.contains(snapshot.items[i].id) {
                    if let cutoff {
                        snapshot.items[i].recurrenceEndDate = min(snapshot.items[i].recurrenceEndDate ?? cutoff, cutoff)
                    } else { snapshot.items[i].recurrence = .none }
                }
                let date = snapshot.items[i].recurrenceOriginalDate ?? snapshot.items[i].schedule.date
                if snapshot.items[i].id == value.id || (following && family.contains(snapshot.items[i].id) && (cutoff.map { boundary in date.map { $0 >= boundary } ?? false } ?? true)) {
                    snapshot.items[i].deleted = true; snapshot.items[i].stickyOpen = false
                }
                if (following && family.contains(snapshot.items[i].id)) || snapshot.items[i].id == value.id { snapshot.items[i].modified = Date() }
            }
            // Keep the next actionable task in lists when deleting the series' current record.
            if !following, let next = RecurringCalendar.next(value, in: snapshot.items, calendar: calendar),
               !snapshot.items.contains(where: { $0.id == next.id || (family.contains($0.id) && ($0.recurrenceOriginalDate ?? $0.schedule.date) == next.recurrenceOriginalDate) }) {
                snapshot.items.append(next)
            }
        }
        if selectedID == value.id || data.items.contains(where: { $0.id == selectedID && $0.deleted }) { selectedID = nil }
        calendarEditingID = nil
    }
    func setTimeZone(_ identifier: String) {
        guard TimeZone(identifier: identifier) != nil else { return }
        let old = calendar, updated = Dates.calendar(zone: identifier)
        change { snapshot in
            for i in snapshot.items.indices {
                if case .day(let date) = snapshot.items[i].schedule,
                   let preserved = updated.date(from: old.dateComponents([.year,.month,.day], from: date)) { snapshot.items[i].schedule = .day(preserved) }
            }
            snapshot.preferences.timeZone = identifier
        }
    }
    func deleteProject(_ id: UUID) {
        guard data.projects.contains(where: { $0.id == id }) else { return }
        change { snapshot in
            snapshot.projects.removeAll { $0.id == id }
            for i in snapshot.items.indices where snapshot.items[i].projectID == id {
                snapshot.items[i].projectID = nil
                snapshot.items[i].section = "Без раздела"
                snapshot.items[i].modified = Date()
            }
        }
        if !data.projects.contains(where: { $0.id == id }), scope == .project(id) { scope = .inbox }
    }
    func deleteTag(_ id: UUID) {
        guard let tag = data.tags.first(where: { $0.id == id }) else { return }
        change { snapshot in
            snapshot.tags.removeAll { $0.id == id }
            for i in snapshot.tags.indices where snapshot.tags[i].parentID == id { snapshot.tags[i].parentID = tag.parentID }
            for i in snapshot.items.indices { snapshot.items[i].tagIDs.removeAll { $0 == id } }
        }
        if scope == .tag(id) { scope = .all }
    }
    @discardableResult func acceptProjectDrop(_ payload: String, on projectID: UUID, after: Bool = false) -> Bool {
        guard let destination = activeProjects.first(where: { $0.id == projectID }) else { return false }
        if payload.hasPrefix("takt-project:") {
            guard let id = UUID(uuidString: String(payload.dropFirst(13))), id != projectID,
                  activeProjects.contains(where: { $0.id == id }) else { return false }
            moveProject(id, before: projectID, after: after); return true
        }
        guard let id = UUID(uuidString: payload), let source = item(id), !source.deleted,
              source.kind == destination.kind else { return false }
        if source.projectID != destination.id {
            update(id) { value in
                value.projectID = destination.id
                value.section = destination.sections.first ?? "Без раздела"
            }
        }
        endDrag()
        return data.items.first(where: { $0.id == id })?.projectID == destination.id
    }
    func moveProject(_ id: UUID, before target: UUID, after: Bool = false) {
        guard id != target else { return }
        change { snapshot in
            guard let from = snapshot.projects.firstIndex(where: { $0.id == id }),
                  let destination = snapshot.projects.first(where: { $0.id == target }) else { return }
            var project = snapshot.projects.remove(at: from)
            project.folder = destination.folder
            let to = snapshot.projects.firstIndex(where: { $0.id == target }) ?? snapshot.projects.count
            snapshot.projects.insert(project, at: min(snapshot.projects.count, to + (after ? 1 : 0)))
        }
    }
    @discardableResult func createNote() -> UUID {
        var item = Item(title: "", kind: .note)
        if case .tag(let id) = scope { item.tagIDs = [id] }
        if let project, project.kind == .note { item.projectID = project.id }
        add(item); return item.id
    }
    func move(_ id: UUID, before target: UUID) {
        guard id != target else { return }
        change { s in
            guard let from = s.items.firstIndex(where: { $0.id == id }),
                  let destination = s.items.first(where: { $0.id == target }) else { return }
            var value = s.items.remove(at: from)
            value.projectID = destination.projectID; value.section = destination.section
            let index = s.items.firstIndex(where: { $0.id == target }) ?? s.items.count
            s.items.insert(value, at: index)
        }
    }
    func undo() {
        guard flushDocumentBodies() else { return }
        guard let edit = past.last else { return }
        do {
            var previous = preservingStickyLayout(in: try edit.restoring(in: data))
            previous.recordTaskChanges(since: data)
            SyncEngine.enqueueChanges(in: &previous)
            try AccountEngine.enqueue(in: &previous)
            let inverse = SnapshotEdit(before: data, after: previous)
            try database?.save(previous); future.append(inverse); data = previous; past.removeLast(); didSave()
        } catch { errorMessage = error.localizedDescription }
    }
    func redo() {
        guard flushDocumentBodies() else { return }
        guard let edit = future.last else { return }
        do {
            var next = preservingStickyLayout(in: try edit.restoring(in: data))
            next.recordTaskChanges(since: data)
            SyncEngine.enqueueChanges(in: &next)
            try AccountEngine.enqueue(in: &next)
            let inverse = SnapshotEdit(before: data, after: next)
            try database?.save(next); past.append(inverse); data = next; future.removeLast(); didSave()
        } catch { errorMessage = error.localizedDescription }
    }
    func restore(_ snapshot: Snapshot) {
        quickDraftSaveTask?.cancel(); quickDraftSaveTask = nil; pendingQuickDraft = nil
        syncCoordinator?.disconnectApple(); syncCoordinator?.disconnectTickTick()
        let cloudWorkspace = data.cloudWorkspace
        change(undo: false) { next in
            next = snapshot
            next.cloudWorkspace = cloudWorkspace
        }
        past.removeAll(); future.removeAll()
    }
    // Content undo must not change the size or position of floating windows.
    private func preservingStickyLayout(in snapshot: Snapshot) -> Snapshot {
        var restored = snapshot
        let current = Dictionary(uniqueKeysWithValues: data.items.map { ($0.id, $0) })
        for index in restored.items.indices {
            guard let item = current[restored.items[index].id] else { continue }
            restored.items[index].stickyFrame = item.stickyFrame
            restored.items[index].stickyCollapsed = item.stickyCollapsed
            restored.items[index].stickyExpandedHeight = item.stickyExpandedHeight
        }
        return restored
    }
    func tagFamily(_ id: UUID) -> Set<UUID> {
        var result: Set<UUID> = [id]
        for tag in data.tags where tag.parentID == id { result.formUnion(tagFamily(tag.id)) }
        return result
    }
    func item(_ id: UUID) -> Item? { data.items.first { $0.id == id } ?? calendarItems.first { $0.id == id } }
    var externalEvents: [ExternalEvent] {
        guard isDemo || syncCoordinator?.appleVisible == true else { return [] }
        let available = Set(data.appleCalendar?.calendars.map(\.id) ?? [])
        return (data.appleCalendar?.events ?? []).filter { available.contains($0.calendarID) }.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.notes.localizedCaseInsensitiveContains(search) }
    }
    var calendarItems: [Item] {
        let start = calendar.dateInterval(of: calendarMode == "Месяц" ? .month : .weekOfYear, for: anchor)?.start ?? calendar.startOfDay(for: anchor)
        let lower = calendar.date(byAdding: .day, value: -7, to: start) ?? start
        let upper = calendar.date(byAdding: .day, value: calendarMode == "Месяц" ? 42 : 8, to: start) ?? start
        return RecurringCalendar.occurrences(items: data.items, from: lower, to: upper, calendar: calendar).filter {
            $0.kind == .task && !$0.deleted && matchesQuery($0, search)
        }.filter { item in !data.projects.contains { $0.id == item.projectID && $0.archived } }
    }
    /// The menu-bar list is independent of the main window's area, search and filters.
    var menuTodayTasks: [Item] {
        items(in: .today, searchText: "", activeOnly: true, kind: .task).sorted { a, b in
            let left = a.schedule.date ?? .distantFuture, right = b.schedule.date ?? .distantFuture
            if left != right { return left < right }
            if a.priority != b.priority { return a.priority > b.priority }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }
    @discardableResult func captureMenuToday(_ title: String) -> UUID? {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var task = Item(title: text)
        task.schedule = .day(calendar.startOfDay(for: Date()))
        change { $0.items.append(task) }
        return data.items.contains(where: { $0.id == task.id }) ? task.id : nil
    }
    var visibleItems: [Item] { items(in: scope, searchText: search) }
    func notes(deleted: Bool = false) -> [Item] {
        data.items.filter { item in
            guard item.kind == .note, item.deleted == deleted, matchesQuery(item, search) else { return false }
            if case .tag(let id) = scope { return !tagIDs(for: item).isDisjoint(with: tagFamily(id)) }
            if case .project(let id) = scope { return item.projectID == id }
            return true
        }.sorted { $0.modified > $1.modified }
    }
    func taskCount(in scope: Scope) -> Int { items(in: scope, searchText: "", activeOnly: true).count }
    func folderTaskCount(_ folder: String) -> Int { activeProjects.filter { $0.folder == folder && $0.kind == .task }.reduce(0) { $0 + taskCount(in: .project($1.id)) } }
    func isOverdue(_ item: Item) -> Bool { item.isActiveTask && (item.schedule.date.map { $0 < calendar.startOfDay(for: Date()) } ?? false) }
    var overdueTasks: [Item] { items(in: .all, searchText: "", activeOnly: true).filter(isOverdue) }
    func postponeOverdueToToday() {
        let ids = Set(overdueTasks.map(\.id)), today = calendar.startOfDay(for: Date())
        change { snapshot in
            for i in snapshot.items.indices where ids.contains(snapshot.items[i].id) {
                let item = snapshot.items[i]
                if item.schedule.isTimed, let date = item.schedule.date {
                    let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
                    snapshot.items[i].schedule = .timed(calendar.date(bySettingHour: parts.hour ?? 9, minute: parts.minute ?? 0, second: parts.second ?? 0, of: today) ?? today)
                } else { snapshot.items[i].schedule = .day(today) }
                snapshot.items[i].modified = Date()
            }
        }
    }
    private func items(in scope: Scope, searchText: String, activeOnly: Bool = false, kind: ItemKind? = nil) -> [Item] {
        func matchesSearch(_ item: Item) -> Bool { matchesQuery(item, searchText) }
        return data.items.filter { item in
            if scope == .trash { return item.deleted && matchesSearch(item) }
            guard !item.deleted else { return false }
            switch scope {
            case .tag: break // A tag belongs to notes as well as tasks.
            case .project(let id):
                guard item.kind == (data.projects.first { $0.id == id }?.kind ?? .task) else { return false }
            default: guard item.kind == (kind ?? (area == .notes ? .note : .task)) else { return false }
            }
            if scope == .completed { return item.completed && matchesSearch(item) }
            if scope == .wontDo { return item.wontDoAt != nil && matchesSearch(item) }
            if item.wontDoAt != nil { return false }
            if item.completed {
                if activeOnly { return false }
                if !data.preferences.showCompleted {
                    guard case .project(let id) = scope,
                          data.projects.first(where: { $0.id == id })?.moveOnCompletion == item.section else { return false }
                }
            }
            if let id = item.projectID, data.projects.first(where: { $0.id == id })?.archived == true { return false }
            let matches: Bool
            switch scope {
            case .all, .completed, .wontDo, .trash: matches = true
            case .inbox: matches = item.projectID == nil
            case .project(let id): matches = item.projectID == id
            case .tag(let id): matches = !tagIDs(for: item).isDisjoint(with: tagFamily(id))
            case .today: matches = isOverdue(item) || (item.schedule.date.map { calendar.isDateInToday($0) } ?? false)
            case .week:
                let start = calendar.startOfDay(for: Date())
                let end = calendar.date(byAdding: .day, value: 7, to: start) ?? start
                matches = item.schedule.date.map { $0 >= start && $0 < end } ?? false
            }
            return matches && matchesSearch(item)
        }
    }
    /// Older notes can contain a valid hashtag without a stored tagID. Resolve it
    /// without rewriting the user's database or requiring an edit to the note.
    func tagIDs(for item: Item) -> Set<UUID> {
        let names = Set(Hashtags.names(in: item.title + "\n" + item.body).map { $0.lowercased() })
        return Set(item.tagIDs).union(data.tags.filter { names.contains($0.name.lowercased()) }.map(\.id))
    }
    func matchesQuery(_ item: Item, _ query: String) -> Bool {
        if query.isEmpty { return true }
        if query.trimmingCharacters(in: .whitespacesAndNewlines) == "#" { return !tagIDs(for: item).isEmpty }
        let terms = Hashtags.searchTerms(in: query)
        for name in terms.tags {
            let exact = data.tags.filter { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            let matches = exact.isEmpty ? data.tags.filter { $0.name.localizedCaseInsensitiveContains(name) } : exact
            let ids = matches.reduce(into: Set<UUID>()) { $0.formUnion(tagFamily($1.id)) }
            if tagIDs(for: item).isDisjoint(with: ids) { return false }
        }
        return terms.text.isEmpty || (item.title + " " + item.body + " " + item.tagIDs.compactMap { id in data.tags.first { $0.id == id }?.name }.joined(separator: " ")).localizedCaseInsensitiveContains(terms.text)
    }
    var queue: [Item] {
        queueItems(inboxOnly: queueInboxOnly, projectID: queueProjectID, tagID: queueTagID,
                   priority: queuePriority, dateFilter: queueDateFilter, searchText: queueSearch, order: queueSorting)
    }
    private func queueItems(inboxOnly: Bool, projectID: UUID?, tagID: UUID?, priority: Int?,
                            dateFilter: String, searchText: String, order: Sorting, kind: ItemKind? = nil) -> [Item] {
        let tagIDsForFilter = tagID.map(tagFamily)
        let values = items(in: .all, searchText: searchText, activeOnly: true, kind: kind).filter { item in
            guard !item.schedule.isTimed, !inboxOnly || item.projectID == nil,
                  projectID == nil || item.projectID == projectID,
                  tagIDsForFilter.map({ !tagIDs(for: item).isDisjoint(with: $0) }) ?? true,
                  priority == nil || item.priority == priority else { return false }
            switch dateFilter {
            case "Без даты": return item.schedule.date == nil
            case "С датой": return item.schedule.date != nil
            case "Просрочено": return isOverdue(item)
            default: return true
            }
        }
        return sorted(values, by: order)
    }

    func widgetTaskLists() -> [WidgetTaskList] {
        func list(_ id: String, _ title: String, _ tasks: [Item]) -> WidgetTaskList {
            WidgetTaskList(id: id, title: title, tasks: tasks.map {
                WidgetTask(id: $0.id, title: $0.title, date: $0.schedule.date, timed: $0.schedule.isTimed,
                           priority: $0.priority, revision: $0.modified)
            })
        }
        func active(_ scope: Scope) -> [Item] {
            items(in: scope, searchText: "", activeOnly: true, kind: .task).filter(\.isActiveTask).sorted {
                let first = $0.schedule.date ?? .distantFuture, second = $1.schedule.date ?? .distantFuture
                if first != second { return first < second }
                let firstPriority = $0.priority == 0 ? 4 : $0.priority
                let secondPriority = $1.priority == 0 ? 4 : $1.priority
                if firstPriority != secondPriority { return firstPriority < secondPriority }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
        let standard = [list("today", "Сегодня", active(.today)), list("inbox", "Входящие", active(.inbox)),
                        list("week", "Следующие 7 дней", active(.week))]
        let tasks = active(.all)
        let tasksByProject = Dictionary(grouping: tasks, by: \.projectID)
        let projects = activeProjects.filter { $0.kind == .task }.map {
            list("project:\($0.id)", $0.name, tasksByProject[$0.id] ?? [])
        }
        let taggedTasks = data.tags.isEmpty ? [] : tasks.map { (task: $0, tags: tagIDs(for: $0)) }
        let tags = data.tags.map { tag in
            let family = tagFamily(tag.id)
            return list("tag:\(tag.id)", "#" + tag.name,
                        taggedTasks.filter { !$0.tags.isDisjoint(with: family) }.map(\.task))
        }
        let filters = savedQueueFilters.filter(isQueueFilterAvailable).map { filter in
            list("filter:\(filter.id)", filter.name, queueItems(inboxOnly: filter.inboxOnly, projectID: filter.projectID,
                 tagID: filter.tagID, priority: filter.priority, dateFilter: filter.dateFilter,
                 searchText: filter.search, order: Sorting(rawValue: filter.sorting) ?? .manual, kind: .task))
        }
        return standard + projects + tags + filters
    }
    var queueHasFilters: Bool { queueProjectID != nil || queueTagID != nil || queuePriority != nil || queueDateFilter != "Без времени" || !queueSearch.isEmpty }
    func resetQueueFilters() { queueProjectID = nil; queueTagID = nil; queuePriority = nil; queueDateFilter = "Без времени"; queueSearch = "" }
    func projectName(_ id: UUID?) -> String { data.projects.first { $0.id == id }?.name ?? "Входящие" }
    func color(_ item: Item) -> String { data.projects.first { $0.id == item.projectID }?.color ?? "598BFF" }
    func sorted(_ items: [Item], by order: Sorting? = nil) -> [Item] {
        items.sorted { a, b in
            switch order ?? sorting {
            case .manual: return data.items.firstIndex(where: { $0.id == a.id })! < data.items.firstIndex(where: { $0.id == b.id })!
            case .date: return (a.schedule.date ?? .distantFuture) < (b.schedule.date ?? .distantFuture)
            case .priority: return (a.priority == 0 ? 4 : a.priority) < (b.priority == 0 ? 4 : b.priority)
            case .title: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .duration: return a.duration < b.duration
            }
        }
    }
    var groups: [TaskGroup] {
        let items = sorted(visibleItems)
        guard scope == .today else { return grouped(items) }
        let overdue = items.filter(isOverdue)
        return (overdue.isEmpty ? [] : [TaskGroup(id: "Просрочено", items: overdue)]) + grouped(items.filter { !isOverdue($0) })
    }
    private func grouped(_ items: [Item]) -> [TaskGroup] {
        if grouping == .none { return [TaskGroup(id: "Все", items: items)] }
        if grouping == .date {
            let today = calendar.startOfDay(for: Date()), tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
            return ["Просрочено", "Сегодня", "Завтра", "Позже", "Без даты"].compactMap { name in
                let values = items.filter { item in
                    guard let d = item.schedule.date else { return name == "Без даты" }
                    if d < today { return name == "Просрочено" }
                    if calendar.isDate(d, inSameDayAs: today) { return name == "Сегодня" }
                    if calendar.isDate(d, inSameDayAs: tomorrow) { return name == "Завтра" }
                    return name == "Позже"
                }
                return values.isEmpty ? nil : TaskGroup(id: name, items: values)
            }
        }
        let keys: [String]
        switch grouping {
        case .project: keys = ["Входящие"] + activeProjects.filter { project in items.contains { $0.projectID == project.id } }.map(\.name)
        case .section: keys = project?.sections ?? Array(Set(items.map(\.section))).sorted()
        case .priority: keys = ["Высокий", "Средний", "Низкий", "Без приоритета"]
        case .tag: keys = data.tags.map { "#" + $0.name } + ["Без тегов"]
        default: keys = []
        }
        return keys.compactMap { key in
            let group = items.filter { item in
                switch grouping {
                case .project: return projectName(item.projectID) == key
                case .section: return item.section == key
                case .priority: return Self.priorityTitle(item.priority) == key
                case .tag: return tagIDs(for: item).isEmpty ? key == "Без тегов" : tagIDs(for: item).contains { id in data.tags.first { $0.id == id }.map { "#" + $0.name == key } ?? false }
                default: return true
                }
            }
            return group.isEmpty ? nil : TaskGroup(id: key, items: group)
        }
    }
    static func priorityTitle(_ priority: Int) -> String { [0:"Без приоритета",1:"Высокий",2:"Средний",3:"Низкий"][priority] ?? "Без приоритета" }
    func time(_ date: Date) -> String { let f = DateFormatter(); f.timeZone = calendar.timeZone; f.dateFormat = "HH:mm"; return f.string(from: date) }
    func dayLabel(_ date: Date) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.timeZone = calendar.timeZone; f.dateFormat = "d MMM"; return f.string(from: date) }
    func durationLabel(_ minutes: Int) -> String { minutes > 0 && minutes % 60 == 0 ? "\(minutes / 60) ч" : "\(minutes) мин" }

    private static func demo() -> Snapshot {
        var s = Snapshot()
        var work = Project(name: "Работа", color: "598BFF")
        work.sections = ["Без раздела", "В работе", "Согласование"]
        let personal = Project(name: "Личное", color: "5BC9A2")
        s.projects = [work, personal, Project(name: "Заметки", color: "AD94E8", kind: .note)]
        s.tags = [Tag(name: "документы"), Tag(name: "идеи", color: "E6A467")]
        let c = Dates.calendar(), day = c.startOfDay(for: Date())
        for (title, offset, hour, duration, project) in [
            ("План недели", -2, 9, 60, work.id), ("Подготовить отчёт", 0, 14, 60, work.id),
            ("Созвон по проекту", 0, 14, 60, personal.id), ("Прогулка", 0, 18, 45, personal.id)
        ] {
            var item = Item(title: title, projectID: project); item.duration = duration
            item.schedule = .timed(c.date(bySettingHour: hour, minute: 0, second: 0, of: c.date(byAdding: .day, value: offset, to: day)!)!)
            if title == "Подготовить отчёт" {
                item.section = "В работе"
                item.body = "Сверить показатели и отправить черновик."
                item.tagIDs = [s.tags[0].id]
                s.workspaceOptions = LocalWorkspaceOptions()
                s.workspaceOptions?.completedFocus = [
                    FocusCompletion(taskID: item.id, finishedAt: day.addingTimeInterval(-3600)),
                    FocusCompletion(taskID: item.id, finishedAt: day.addingTimeInterval(-1500))
                ]
                s.workspaceOptions?.queueFilters = [
                    SavedQueueFilter(name: "Работа без времени", inboxOnly: false, projectID: work.id,
                        tagID: nil, priority: nil, dateFilter: "Без времени", search: "", sorting: Sorting.manual.rawValue)
                ]
            }
            s.items.append(item)
        }
        for (title, minutes) in [("Набросать идеи",30), ("Обновить портфолио",90), ("Записаться к врачу",15)] {
            var item = Item(title: title, projectID: work.id); item.duration = minutes; item.tagIDs = [s.tags[1].id]; s.items.append(item)
        }
        var repeatTask = Item(title: "Вечернее чтение", projectID: personal.id)
        repeatTask.recurrence = .daily
        if let start = c.date(bySettingHour: 20, minute: 0, second: 0, of: day) {
            repeatTask.schedule = .timed(start)
            s.items.append(repeatTask)
        }
        var note = Item(title: "Идеи для проекта", kind: .note, projectID: s.projects[2].id)
        note.body = "## Следующий шаг\nСобрать первые наброски.\n\n- [ ] Обсудить структуру\n- Выбрать главное"; s.items.append(note)
        return s
    }
}

enum CreationKind: Identifiable {
    case project(UUID?), tag(UUID?), section(UUID)
    var id: String { String(describing: self) }
}
