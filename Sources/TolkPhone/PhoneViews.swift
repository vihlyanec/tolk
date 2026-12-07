import SwiftUI
import TaktCore

let phoneAccent = Color(uiColor: UIColor { traits in
    if traits.userInterfaceStyle == .dark { return UIColor(red: 1, green: 146 / 255, blue: 48 / 255, alpha: 1) }
    return UIColor(red: 157 / 255, green: 68 / 255, blue: 0, alpha: 1)
})
let phoneRowAnimation = Animation.easeOut(duration: 0.20)

private struct PhoneAddButton: View {
    let title: String
    let identifier: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(colorScheme == .dark ? .black : .white)
                .frame(width: 56, height: 56)
                .background(phoneAccent, in: Circle())
                .contentShape(Rectangle())
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

struct PhoneBottomControls: View {
    let store: PhoneStore
    var addTitle: String? = nil
    var addIdentifier = "addTask"
    var add: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let offer = store.undoOffer
        Group {
            if offer != nil || add != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 8) {
                        addButton
                        undoBanner(offer)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        undoBanner(offer)
                        addButton
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
        }
        .animation(reduceMotion ? nil : phoneRowAnimation, value: offer?.id)
    }

    @ViewBuilder
    private var addButton: some View {
        if let addTitle, let add {
            PhoneAddButton(title: addTitle, identifier: addIdentifier, action: add)
        }
    }

    @ViewBuilder
    private func undoBanner(_ offer: PhoneUndoOffer?) -> some View {
        if let offer {
            PhoneUndoBanner(offer: offer) {
                withAnimation(reduceMotion ? nil : phoneRowAnimation) { store.undo(offer.id) }
            }
            .id(offer.id)
            .transition(.opacity)
        }
    }
}

private struct PhoneUndoBanner: View {
    let offer: PhoneUndoOffer
    let undo: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                message.fixedSize(horizontal: true, vertical: false)
                controls
            }
            VStack(alignment: .leading, spacing: 0) {
                message.padding(.top, 8)
                controls
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(minHeight: 56)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(.primary.opacity(0.10))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("undoBanner")
    }

    private var message: some View {
        Text(offer.message).font(.subheadline)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let seconds = max(1, offer.remainingSeconds)
                Text("\(seconds) с")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 26)
                    .accessibilityLabel("Осталось \(seconds) сек.")
                    .accessibilityIdentifier("undoCountdown")
            }
            Button(action: undo) {
                Text("Отменить")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(phoneAccent)
            .accessibilityIdentifier("undoAction")
        }
    }
}

struct PhoneSettingsToolbar: ToolbarContent {
    let openSettings: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: openSettings) {
                Label("Настройки", systemImage: "gearshape")
            }
            .tint(.primary)
            .accessibilityIdentifier("settings")
        }
    }
}

struct PhoneHomeView: View {
    let store: PhoneStore
    let openSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var quickTask: Item?
    @State private var editor: PhoneEditorPresentation?

    var body: some View {
        TabView {
            NavigationStack { itemList(.today) }
                .tabItem { Label("Сегодня", systemImage: "sun.max") }
            NavigationStack { itemList(.inbox) }
                .tabItem { Label("Входящие", systemImage: "tray") }
            NavigationStack {
                PhoneCalendarView(store: store, calendar: calendar, openSettings: openSettings, addTask: { day in
                    openNewItem(in: .all, on: day)
                }, editTask: openItem)
            }
            .tabItem { Label("Календарь", systemImage: "calendar") }
            NavigationStack { projects }
                .tabItem { Label("Проекты", systemImage: "folder") }
            NavigationStack { itemList(.notes) }
                .tabItem { Label("Заметки", systemImage: "note.text") }
        }
        .allowsHitTesting(quickTask == nil)
        .accessibilityHidden(quickTask != nil)
        .overlay(alignment: .bottom) {
            if let quickTask {
                PhoneQuickTaskComposer(store: store, item: quickTask, calendar: calendar, isActive: editor == nil,
                                       onDismiss: { self.quickTask = nil }, onDetails: showTaskDetails)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : phoneRowAnimation, value: quickTask?.id)
        .sheet(item: $editor) { presentation in
            PhoneItemEditor(store: store, presentation: presentation, calendar: calendar) { quickTask = nil }
        }
        .tint(phoneAccent)
        .environment(\.locale, Locale(identifier: "ru_RU"))
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
    }

    private var calendar: Calendar { Dates.calendar(zone: store.snapshot.preferences.timeZone) }
    private var activeProjects: [Project] { store.snapshot.projects.filter { $0.kind == .task && !$0.archived } }

    private var projects: some View {
        List {
            Section {
                NavigationLink(value: PhoneScope.all) { Label("Все задачи", systemImage: "list.bullet") }
                NavigationLink(value: PhoneScope.completed) { Label("Завершённые", systemImage: "checkmark.circle") }
            }
            Section("Проекты задач") {
                if activeProjects.isEmpty {
                    Text("Здесь появятся проекты с Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(activeProjects) { project in
                    NavigationLink(value: PhoneScope.project(project.id)) {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(projectColor(project.color))
                                .frame(width: 10, height: 10)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(project.name)
                                if !project.folder.isEmpty {
                                    Text(project.folder)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                    }
                }
            }
        }
        .refreshable { await store.synchronize() }
        .navigationTitle("Проекты")
        .navigationDestination(for: PhoneScope.self) { itemList($0, detail: true) }
        .toolbar { PhoneSettingsToolbar(openSettings: openSettings) }
        .safeAreaInset(edge: .bottom, alignment: .leading, spacing: 0) { bottomControls(for: .all) }
    }

    private func itemList(_ scope: PhoneScope, detail: Bool = false) -> some View {
        PhoneItemList(store: store, scope: scope, calendar: calendar, edit: openItem)
            .navigationTitle(scope.title(in: store.snapshot.projects))
            .navigationBarTitleDisplayMode(detail ? .inline : .large)
            .toolbar { if !detail { PhoneSettingsToolbar(openSettings: openSettings) } }
            .safeAreaInset(edge: .bottom, alignment: .leading, spacing: 0) { bottomControls(for: scope) }
    }

    @ViewBuilder
    private func bottomControls(for scope: PhoneScope) -> some View {
        if scope == .completed {
            PhoneBottomControls(store: store)
        } else {
            PhoneBottomControls(store: store,
                                addTitle: scope == .notes ? "Новая заметка" : "Новая задача",
                                addIdentifier: scope == .notes ? "addNote" : "addTask") {
                openNewItem(in: scope)
            }
        }
    }

    private func openItem(_ item: Item) {
        editor = PhoneEditorPresentation(item: item, isNew: false)
    }

    private func openNewItem(in scope: PhoneScope, on day: Date? = nil) {
        let project = activeProjects.first { $0.id == scope.projectID }
        var item = Item(title: "", kind: scope.kind, projectID: project?.id)
        item.section = project?.sections.first ?? item.section
        if let day = day ?? (scope == .today ? .now : nil) {
            item.schedule = .day(calendar.startOfDay(for: day))
        }
        if scope == .notes { editor = PhoneEditorPresentation(item: item, isNew: true) }
        else { quickTask = item }
    }

    private func showTaskDetails(_ item: Item, _ literals: [QuickLiteralToken], _ stagedTags: [Tag]) {
        editor = PhoneEditorPresentation(item: item, isNew: true, literals: literals, stagedTags: stagedTags)
    }
}

private enum PhoneScope: Hashable {
    case today, inbox, all, project(UUID), completed, notes

    var kind: ItemKind { self == .notes ? .note : .task }

    var projectID: UUID? {
        if case .project(let id) = self { return id }
        return nil
    }

    func title(in projects: [Project]) -> String {
        switch self {
        case .today: "Сегодня"
        case .inbox: "Входящие"
        case .all: "Все задачи"
        case .project(let id): projects.first { $0.id == id }?.name ?? "Проект"
        case .completed: "Завершённые"
        case .notes: "Заметки"
        }
    }

    var emptyTitle: String {
        switch self {
        case .today: "На сегодня всё"
        case .inbox: "Во входящих пусто"
        case .all, .project: "Пока нет задач"
        case .completed: "Завершённых задач пока нет"
        case .notes: "Пока нет заметок"
        }
    }

    var emptySymbol: String {
        switch self {
        case .today: "calendar"
        case .inbox: "tray"
        case .all: "list.bullet"
        case .project: "folder"
        case .completed: "checkmark.circle"
        case .notes: "note.text"
        }
    }
}

private struct PhoneItemList: View {
    let store: PhoneStore
    let scope: PhoneScope
    let calendar: Calendar
    let edit: (Item) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingDeletion: Item?

    var body: some View {
        List {
            let groups = groups(for: entries)
            if groups.isEmpty {
                ContentUnavailableView(scope.emptyTitle, systemImage: scope.emptySymbol)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.items) { item in
                            row(for: item)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) { pendingDeletion = item } label: {
                                        Label("Удалить", systemImage: "trash")
                                    }
                                }
                                .contextMenu {
                                    Button(role: .destructive) { pendingDeletion = item } label: {
                                        Label(scope == .notes ? "Удалить заметку" : "Удалить задачу", systemImage: "trash")
                                    }
                                }
                        }
                    } header: {
                        if !group.title.isEmpty {
                            Text(group.title)
                                .font(.subheadline.weight(.semibold))
                                .textCase(nil)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await store.synchronize() }
        .confirmationDialog(scope == .notes ? "Удалить заметку?" : "Удалить задачу?", isPresented: deletionPresented, titleVisibility: .visible, presenting: pendingDeletion) { item in
            Button("Удалить", role: .destructive) {
                withAnimation(reduceMotion ? nil : phoneRowAnimation) { store.delete(item) }
            }
            Button("Отмена", role: .cancel) {}
        } message: { item in
            Text(item.title)
        }
    }

    @ViewBuilder
    private func row(for item: Item) -> some View {
        switch item.kind {
        case .task:
            let project = store.snapshot.projects.first { $0.id == item.projectID }
            PhoneTaskRow(task: item, project: project, showsProjectName: scope.projectID == nil && scope != .inbox,
                         metadata: metadata(for: item)) {
                withAnimation(reduceMotion ? nil : phoneRowAnimation) { store.toggleCompletion(item) }
            } edit: {
                edit(item)
            }
        case .note:
            let projectName = store.snapshot.projects.first(where: { $0.id == item.projectID })?.name
            PhoneNoteRow(note: item, projectName: projectName) { edit(item) }
        }
    }

    private var deletionPresented: Binding<Bool> {
        Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
    }

    private var entries: [Item] {
        let archived = Set(store.snapshot.projects.filter(\.archived).map(\.id))
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
        return store.snapshot.items.filter { task in
            guard task.kind == scope.kind, !task.deleted else { return false }
            if scope == .completed { return task.completed }
            if scope == .notes { return task.projectID.map { !archived.contains($0) } ?? true }
            guard task.isActiveTask, task.projectID.map({ !archived.contains($0) }) ?? true else { return false }
            switch scope {
            case .today: return task.schedule.date.map { $0 < tomorrow } ?? false
            case .inbox: return task.projectID == nil
            case .all: return true
            case .project(let id): return task.projectID == id
            case .completed, .notes: return false
            }
        }
        .sorted { lhs, rhs in
            if scope == .notes, lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
            if scope == .completed, lhs.completedAt != rhs.completedAt {
                return (lhs.completedAt ?? .distantPast) > (rhs.completedAt ?? .distantPast)
            }
            if lhs.schedule.date != rhs.schedule.date {
                return (lhs.schedule.date ?? .distantFuture) < (rhs.schedule.date ?? .distantFuture)
            }
            if lhs.priority != rhs.priority {
                return priorityRank(lhs) < priorityRank(rhs)
            }
            let comparison = lhs.title.localizedStandardCompare(rhs.title)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return lhs.created < rhs.created
        }
    }

    private func priorityRank(_ task: Item) -> Int { task.priority == 0 ? 4 : task.priority }

    private func groups(for tasks: [Item]) -> [PhoneItemGroup] {
        if tasks.isEmpty { return [] }
        if scope == .today {
            let today = calendar.startOfDay(for: Date())
            let byOverdue = Dictionary(grouping: tasks) { ($0.schedule.date ?? today) < today }
            return [true, false].compactMap { overdue in
                byOverdue[overdue].map { PhoneItemGroup(title: overdue ? "Просрочено" : "На сегодня", items: $0) }
            }
        }
        if let project = store.snapshot.projects.first(where: { $0.id == scope.projectID }), project.sections.count > 1 {
            let bySection = Dictionary(grouping: tasks, by: \.section)
            let sections = project.sections + Set(bySection.keys).subtracting(project.sections).sorted()
            return sections.compactMap { section in
                bySection[section].map { PhoneItemGroup(title: section, items: $0) }
            }
        }
        return [PhoneItemGroup(title: "", items: tasks)]
    }

    private func metadata(for task: Item) -> String {
        var details: [String] = []
        if let date = task.schedule.date {
            if calendar.isDate(date, inSameDayAs: Date()) {
                if scope != .today { details.append("Сегодня") }
            } else if calendar.isDateInYesterday(date) {
                details.append("Вчера")
            } else {
                details.append(date.formatted(dateStyle.day().month(.abbreviated)))
            }
            if task.schedule.isTimed {
                details.append(date.formatted(dateStyle.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
            }
        }
        if task.priority != 0 { details.append("\(priorityTitle(task.priority)) приоритет") }
        if !task.checklist.isEmpty {
            details.append("\(task.checklist.filter(\.done).count)/\(task.checklist.count)")
        }
        return details.joined(separator: " · ")
    }

    private var dateStyle: Date.FormatStyle {
        Date.FormatStyle(locale: Locale(identifier: "ru_RU"), calendar: calendar, timeZone: calendar.timeZone)
    }
}

private struct PhoneItemGroup: Identifiable {
    var id: String { title }
    let title: String
    let items: [Item]
}

private struct PhoneTaskRow: View {
    let task: Item
    let project: Project?
    let showsProjectName: Bool
    let metadata: String
    let toggle: () -> Void
    let edit: () -> Void

    private var projectName: String { project?.name ?? "Входящие" }

    var body: some View {
        HStack(spacing: 5) {
            Button(action: toggle) {
                Image(systemName: task.completed ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(completionColor)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.completed ? "Вернуть задачу" : "Завершить задачу")
            .accessibilityValue(task.title)
            Button(action: edit) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.title)
                        .strikethrough(task.completed)
                        .foregroundStyle(task.completed ? .secondary : .primary)
                    let details = [showsProjectName ? projectName : "", metadata]
                        .filter { !$0.isEmpty }.joined(separator: " · ")
                    if !details.isEmpty {
                        Text(details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsProjectName ? "" : projectName)
            .accessibilityHint("Открывает задачу")
        }
        .padding(.leading, 8)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(project.map { projectColor($0.color) } ?? .secondary)
                .overlay { Capsule().strokeBorder(.primary.opacity(0.18), lineWidth: 0.5) }
                .frame(width: 2)
                .padding(.vertical, 3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 20))
    }

    private var completionColor: Color {
        if task.completed { return phoneAccent }
        switch task.priority {
        case 1: return .red
        case 2: return phoneAccent
        case 3: return .blue
        default: return .secondary
        }
    }
}

private struct PhoneNoteRow: View {
    let note: Item
    let projectName: String?
    let edit: () -> Void

    var body: some View {
        let preview = excerpt
        Button(action: edit) {
            VStack(alignment: .leading, spacing: 5) {
                Text(note.title.isEmpty ? "Новая заметка" : note.title)
                    .font(.body.weight(.semibold))
                if !preview.isEmpty {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let projectName {
                    Text(projectName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Открывает заметку")
    }

    private var excerpt: String {
        let source = String(note.body.prefix(320))
        let markdown = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let text = markdown.map { String($0.characters) } ?? source
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

private struct PhoneEditorPresentation: Identifiable {
    var id: UUID { item.id }
    let item: Item
    let isNew: Bool
    var literals: [QuickLiteralToken] = []
    var stagedTags: [Tag] = []
}

private struct PhoneItemEditor: View {
    let store: PhoneStore
    let presentation: PhoneEditorPresentation
    let calendar: Calendar
    let didSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var task: Item
    @State private var literals: [QuickLiteralToken] = []
    @State private var stagedTags: [Tag] = []
    @State private var discardChanges = false
    @State private var saveError: String?
    @State private var smartTitleFocused = false
    @FocusState private var titleFocused: Bool

    private var isNote: Bool { presentation.item.kind == .note }

    init(store: PhoneStore, presentation: PhoneEditorPresentation, calendar: Calendar, didSave: @escaping () -> Void) {
        self.store = store
        self.presentation = presentation
        self.calendar = calendar
        self.didSave = didSave
        _task = State(initialValue: presentation.item)
        _literals = State(initialValue: presentation.literals)
        _stagedTags = State(initialValue: presentation.stagedTags)
    }

    var body: some View {
        let parsed = parseTitle()
        let preview = parsed.map { titleEditing.applying($0, to: task) } ?? task
        NavigationStack {
            Form {
                Section {
                    if let parsed {
                        PhoneSmartTitleField(text: task.title, tokens: parsed.tokens, isFocused: $smartTitleFocused,
                                             placeholder: "Название", maximumLines: 5, accessibilityIdentifier: "taskTitle",
                                             onEdit: editTitle, onBackspace: literalizeTitleToken)
                    } else {
                        TextField("Название", text: $task.title, axis: .vertical)
                            .font(.title3.weight(.semibold))
                            .lineLimit(1...5)
                            .focused($titleFocused)
                            .accessibilityIdentifier(isNote ? "noteTitle" : "taskTitle")
                    }
                    if let parsed, !parsed.tokens.isEmpty || !parsed.warnings.isEmpty || !parsed.unknownTagNames.isEmpty {
                        PhoneSmartInputPreview(parsed: parsed, projects: projects, unknownTags: unknownTags(in: parsed), calendar: calendar,
                                               keepLiteral: { literals.append(QuickLiteralToken($0)) }, stageTag: stageTag)
                    }
                    TextField(isNote ? "Текст заметки" : "Описание", text: $task.body, axis: .vertical)
                        .lineLimit(isNote ? 6...24 : 3...12)
                }
                if !isNote {
                    Section("Планирование") {
                        Toggle("Дата", isOn: hasSchedule(preview.schedule))
                        if preview.schedule.date != nil {
                            Toggle("Указать время", isOn: hasTime(preview.schedule))
                            DatePicker("Срок", selection: scheduledDate(preview.schedule), displayedComponents: preview.schedule.isTimed ? [.date, .hourAndMinute] : [.date])
                            reminderPicker(timed: preview.schedule.isTimed)
                        }
                        Picker("Приоритет", selection: smartBinding(\.priority, preview: preview)) {
                            ForEach(0...3, id: \.self) { Text(priorityTitle($0)).tag($0) }
                        }
                        Picker("Длительность", selection: smartBinding(\.duration, preview: preview)) {
                            ForEach(Set([15, 30, 45, 60, 90, 120, 180, preview.duration]).sorted(), id: \.self) { value in
                                Text("\(value) мин").tag(value)
                            }
                        }
                    }
                }
                Section("Организация") {
                    Picker("Проект", selection: projectSelection(preview.projectID)) {
                        Text(isNote ? "Без проекта" : "Входящие").tag(nil as UUID?)
                        ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
                    }
                    if !isNote, let project = projects.first(where: { $0.id == preview.projectID }), !project.sections.isEmpty {
                        Picker("Этап", selection: smartBinding(\.section, preview: preview)) {
                            if !project.sections.contains(preview.section) { Text(preview.section).tag(preview.section) }
                            ForEach(project.sections, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    if !availableTags.isEmpty {
                        NavigationLink {
                            tagPicker
                        } label: {
                            LabeledContent("Теги", value: tagNames(in: preview))
                        }
                    }
                }
                if !isNote { checklist }
            }
            .scrollDismissesKeyboard(.interactively)
            .task {
                if presentation.isNew {
                    if isNote { titleFocused = true }
                    else { smartTitleFocused = true }
                }
            }
            .onChange(of: smartTitleFocused) { wasFocused, isFocused in
                if wasFocused && !isFocused { updateSmartDraft { _ in } }
            }
            .navigationTitle(editorTitle)
            .navigationBarTitleDisplayMode(.inline)
            .alert(isNote ? "Заметка не сохранена" : "Задача не сохранена", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("ОК", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") {
                        if task == presentation.item { dismiss() }
                        else { discardChanges = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(presentation.isNew ? "Добавить" : "Сохранить", action: save)
                        .fontWeight(.semibold)
                        .disabled(preview.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier(isNote ? "saveNote" : "saveTask")
                }
            }
        }
        .interactiveDismissDisabled(task != presentation.item)
        .alert("Закрыть без сохранения?", isPresented: $discardChanges) {
            Button("Закрыть", role: .destructive) { dismiss() }
            Button("Продолжить", role: .cancel) {}
        }
    }

    private var editorTitle: String {
        if isNote { return presentation.isNew ? "Новая заметка" : "Заметка" }
        return presentation.isNew ? "Новая задача" : "Задача"
    }

    private func reminderPicker(timed: Bool) -> some View {
        let selected = reminderChoice(timed: timed)
        return Group {
            Picker("Напоминание", selection: Binding(get: { reminderChoice(timed: timed) }, set: { setReminder($0, timed: timed) })) {
                ForEach(reminderOptions(timed: timed), id: \.self) { choice in Text(choice.title).tag(choice) }
                if selected == .custom { Text(selected.title).tag(selected) }
            }
            if selected == .custom {
                Text((configuredReminders(timed: timed) ?? []).map(\.title).joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func reminderOptions(timed: Bool) -> [PhoneReminderChoice] {
        [.defaults, .off] + (timed
            ? [0, 5, 15, 30, 60].map(PhoneReminderChoice.timed)
            : [.allDay(daysBefore: 0, minuteOfDay: 540), .allDay(daysBefore: 1, minuteOfDay: 540)])
    }

    private func configuredReminders(timed: Bool) -> [PhoneReminderChoice]? {
        if timed {
            let minutes = task.timedReminderOffsets ?? task.reminderMinutes.map { [$0] }
            return minutes?.map(PhoneReminderChoice.timed)
        }
        return task.allDayReminders?.map { .allDay(daysBefore: $0.daysBefore, minuteOfDay: $0.minuteOfDay) }
    }

    private func reminderChoice(timed: Bool) -> PhoneReminderChoice {
        guard let options = configuredReminders(timed: timed) else { return .defaults }
        if options.isEmpty { return .off }
        if options.count == 1, let choice = options.first, reminderOptions(timed: timed).contains(choice) { return choice }
        return .custom
    }

    private func setReminder(_ choice: PhoneReminderChoice, timed: Bool) {
        guard choice != reminderChoice(timed: timed) else { return }
        switch choice {
        case .defaults, .off:
            if timed {
                task.timedReminderOffsets = choice == .defaults ? nil : []
                task.reminderMinutes = nil
            } else {
                task.allDayReminders = choice == .defaults ? nil : []
            }
        case .timed(let minutes):
            task.timedReminderOffsets = [minutes]
            task.reminderMinutes = nil
        case let .allDay(daysBefore, minuteOfDay):
            task.allDayReminders = [AllDayReminder(daysBefore: daysBefore, minuteOfDay: minuteOfDay)]
        case .custom:
            break
        }
    }

    private var checklist: some View {
        Section("Чек-лист") {
            ForEach($task.checklist) { $entry in
                HStack(spacing: 8) {
                    Button {
                        entry.done.toggle()
                    } label: {
                        Image(systemName: entry.done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(entry.done ? phoneAccent : .secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(entry.done ? "Вернуть пункт" : "Отметить пункт")
                    .accessibilityValue(entry.title)
                    TextField("Пункт", text: $entry.title)
                }
            }
            .onDelete { task.checklist.remove(atOffsets: $0) }
            Button {
                task.checklist.append(CheckItem(title: ""))
            } label: {
                Label("Добавить пункт", systemImage: "plus")
            }
        }
    }

    private var projects: [Project] {
        store.snapshot.projects.filter { $0.kind == task.kind && (!$0.archived || $0.id == task.projectID) }
    }

    private var availableTags: [Tag] { store.snapshot.tags + stagedTags }
    private var titleEditing: PhoneTaskTitleEditing { PhoneTaskTitleEditing(projects: projects, tags: availableTags, calendar: calendar) }

    private func tagNames(in preview: Item) -> String {
        let names = availableTags.filter { preview.tagIDs.contains($0.id) }.map(\.name)
        return names.isEmpty ? "Выбрать" : names.joined(separator: ", ")
    }

    private var tagPicker: some View {
        List(availableTags) { tag in
            Toggle(isOn: Binding(get: { recognizedDraft().tagIDs.contains(tag.id) }, set: { selected in
                updateSmartDraft { draft in
                    draft.tagIDs.removeAll { $0 == tag.id }
                    if selected { draft.tagIDs.append(tag.id) }
                }
            })) {
                Label {
                    Text(tag.name)
                } icon: {
                    Circle()
                        .fill(projectColor(tag.color))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 4)
        }
        .navigationTitle("Теги")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func hasSchedule(_ schedule: Schedule) -> Binding<Bool> {
        Binding(get: { schedule.date != nil }, set: { enabled in
            updateSmartDraft { draft in
                if !enabled { draft.schedule = .unscheduled }
                else if draft.schedule.date == nil { draft.schedule = .day(calendar.startOfDay(for: .now)) }
            }
        })
    }

    private func hasTime(_ schedule: Schedule) -> Binding<Bool> {
        Binding(get: { schedule.isTimed }, set: { timed in
            updateSmartDraft { draft in
                guard let date = draft.schedule.date, draft.schedule.isTimed != timed else { return }
                let day = calendar.startOfDay(for: date)
                draft.schedule = timed ? .timed(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day) : .day(day)
            }
        })
    }

    private func scheduledDate(_ schedule: Schedule) -> Binding<Date> {
        Binding(get: { schedule.date ?? .now }, set: { date in
            updateSmartDraft { draft in
                draft.schedule = draft.schedule.isTimed ? .timed(date) : .day(calendar.startOfDay(for: date))
            }
        })
    }

    private func projectSelection(_ selection: UUID?) -> Binding<UUID?> {
        Binding(get: { selection }, set: { id in
            guard id != selection else { return }
            let firstSection = projects.first(where: { $0.id == id })?.sections.first
            updateSmartDraft { draft in
                draft.projectID = id
                if !isNote { draft.section = firstSection ?? "Без раздела" }
            }
        })
    }

    private func parseTitle() -> ParsedTask? {
        guard presentation.isNew, !isNote else { return nil }
        return titleEditing.parse(task, literals: literals)
    }

    private func unknownTags(in parsed: ParsedTask) -> [String] {
        let names = Hashtags.names(in: task.title)
        return parsed.unknownTagNames.filter { name in
            names.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
        }
    }

    private func stageTag(_ name: String) {
        guard !availableTags.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return }
        stagedTags.append(Tag(name: name))
    }

    private func recognizedDraft() -> Item { parseTitle().map { titleEditing.applying($0, to: task) } ?? task }

    private func editTitle(_ text: String, selection: NSRange, insertedBoundary: Bool) -> (text: String, selection: NSRange) {
        let edited = titleEditing.edit(text, selection: selection, insertedBoundary: insertedBoundary, item: task, literals: literals)
        task = edited.item
        literals = edited.literals
        return (edited.item.title, edited.selection)
    }

    private func literalizeTitleToken(_ text: String, selection: NSRange) -> Bool {
        guard text == task.title, let parsed = parseTitle(),
              let token = QuickLiteralToken.tokenToLiteralize(parsed: parsed, selection: selection, backward: true) else { return false }
        literals.append(QuickLiteralToken(token))
        return true
    }

    private func smartBinding<Value: Equatable>(_ field: WritableKeyPath<Item, Value>, preview: Item) -> Binding<Value> {
        Binding(get: { preview[keyPath: field] }, set: { value in
            guard value != preview[keyPath: field] else { return }
            updateSmartDraft { $0[keyPath: field] = value }
        })
    }

    private func updateSmartDraft(_ change: (inout Item) -> Void) {
        var updated = task
        if let parsed = parseTitle(), !parsed.tokens.isEmpty {
            let remaining = removingPhoneCommands(parsed.tokens, from: task.title, literals: literals)
            literals = remaining.literals
            updated = titleEditing.applying(parsed, to: task)
            updated.title = remaining.title
        }
        change(&updated)
        task = updated
    }

    private func save() {
        var edited = recognizedDraft()
        edited.title = edited.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.title.isEmpty else { return }
        if !isNote {
            let existing = Set(presentation.item.checklist.map(\.id))
            edited.checklist.removeAll { !existing.contains($0.id) && $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        if store.save(edited, previous: presentation.isNew ? nil : presentation.item, stagedTags: stagedTags) {
            didSave()
            dismiss()
        } else {
            saveError = store.errorMessage ?? "Попробуйте сохранить ещё раз."
            store.errorMessage = nil
        }
    }
}

private enum PhoneReminderChoice: Hashable {
    case defaults, off, timed(Int), allDay(daysBefore: Int, minuteOfDay: Int), custom

    var title: String {
        switch self {
        case .defaults: return "По умолчанию"
        case .off: return "Без напоминаний"
        case .timed(0): return "В момент задачи"
        case .timed(60): return "За час"
        case .timed(let minutes): return "За \(minutes) мин"
        case let .allDay(daysBefore, minuteOfDay):
            let time = String(format: "%02d:%02d", minuteOfDay / 60, minuteOfDay % 60)
            switch daysBefore {
            case 0: return "В день задачи, \(time)"
            case 1: return "Накануне, \(time)"
            default: return "За \(daysBefore) дн., \(time)"
            }
        case .custom: return "Свои напоминания"
        }
    }
}

func priorityTitle(_ priority: Int) -> String {
    switch priority {
    case 1: "Высокий"
    case 2: "Средний"
    case 3: "Низкий"
    default: "Без приоритета"
    }
}

func projectColor(_ hex: String) -> Color {
    let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = cleaned.hasPrefix("#") ? cleaned.dropFirst() : cleaned[...]
    guard digits.utf8.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return .secondary }
    return Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
}
