import SwiftUI
import TaktCore

struct PhoneQuickTaskComposer: View {
    let store: PhoneStore
    let item: Item
    let calendar: Calendar
    let isActive: Bool
    let onDismiss: () -> Void
    let onDetails: (Item, [QuickLiteralToken], [Tag]) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var pillHeight = 28.0
    @State private var titleFocused = false
    @State private var draft: Item
    @State private var literals: [QuickLiteralToken] = []
    @State private var stagedTags: [Tag] = []
    @State private var committedKinds: Set<QuickTokenKind> = []
    @State private var options: OptionSession?
    @State private var contentHeight: CGFloat = 100
    @State private var footerHeight: CGFloat = 52
    @State private var discard = false
    @State private var saveError: String?

    init(store: PhoneStore, item: Item, calendar: Calendar, isActive: Bool,
         onDismiss: @escaping () -> Void, onDetails: @escaping (Item, [QuickLiteralToken], [Tag]) -> Void) {
        self.store = store
        self.item = item
        self.calendar = calendar
        self.isActive = isActive
        self.onDismiss = onDismiss
        self.onDetails = onDetails
        _draft = State(initialValue: item)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.27)
                    .ignoresSafeArea(.container)
                    .onTapGesture {
                        if options != nil { options = nil }
                        else { requestDismiss() }
                    }
                    .accessibilityHidden(true)

                panel(availableHeight: max(44, geometry.size.height - 12))
                    .frame(maxWidth: 560)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22)
                            .strokeBorder(.primary.opacity(0.09))
                            .allowsHitTesting(false)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
        }
        .task(id: shouldFocusTitle) {
            if shouldFocusTitle {
                await Task.yield()
                guard !Task.isCancelled else { return }
                titleFocused = true
            } else {
                titleFocused = false
            }
        }
        .accessibilityHidden(!isActive)
        .alert("Закрыть без сохранения?", isPresented: $discard) {
            Button("Закрыть", role: .destructive, action: dismiss)
            Button("Продолжить", role: .cancel) {}
        }
        .alert("Задача не сохранена", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private var projects: [Project] { store.snapshot.projects.filter { $0.kind == .task && !$0.archived } }
    private var tags: [Tag] { store.snapshot.tags + stagedTags }
    private var shouldFocusTitle: Bool { isActive && options == nil && !discard && saveError == nil }
    private var titleEditing: PhoneTaskTitleEditing { PhoneTaskTitleEditing(projects: projects, tags: tags, calendar: calendar) }

    @ViewBuilder
    private func panel(availableHeight: CGFloat) -> some View {
        if let options {
            PhoneQuickTaskOptions(option: options.kind, item: options.item, projects: projects, tags: tags, calendar: calendar,
                                  apply: { apply($0, from: options) }, close: { self.options = nil })
                .id(options.kind)
                .frame(maxHeight: min(460, availableHeight))
        } else {
            let parsed = parseTitle()
            let preview = titleEditing.applying(parsed, to: draft)
            let committedDuration = committedKinds.contains(.duration) ? draft.duration : nil
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        titleRow(parsed.tokens)
                        if !parsed.tokens.isEmpty || !parsed.warnings.isEmpty || !parsed.unknownTagNames.isEmpty || committedDuration != nil {
                            PhoneSmartInputPreview(parsed: parsed, projects: projects, unknownTags: unknownTags(in: parsed), calendar: calendar,
                                                   keepLiteral: keepLiteral, stageTag: stageTag, includesOptionChips: false,
                                                   committedDuration: committedDuration)
                        }
                        optionButtons(preview, tokens: parsed.tokens)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 5)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.never)
                .frame(height: min(contentHeight, max(44, availableHeight - footerHeight - 1)))
                Divider()
                footer(canAdd: !preview.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
            }
            .accessibilityIdentifier("quickTaskComposer")
        }
    }

    private func titleRow(_ tokens: [QuickToken]) -> some View {
        HStack(alignment: .top, spacing: 6) {
            PhoneSmartTitleField(text: draft.title, tokens: tokens, isFocused: $titleFocused,
                                 placeholder: "Что нужно сделать?", maximumLines: 3, accessibilityIdentifier: "quickTaskTitle",
                                 onEdit: editTitle, onBackspace: literalizeTitleToken)
            Button(action: requestDismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Закрыть ввод задачи")
            .accessibilityIdentifier("closeQuickTask")
        }
    }

    @ViewBuilder
    private func optionButtons(_ item: Item, tokens: [QuickToken]) -> some View {
        let tagNames = tags.filter { item.tagIDs.contains($0.id) }.map(\.name)
        let tagValue = tagNames.first.map { tagNames.count > 1 ? "\($0) +\(tagNames.count - 1)" : $0 }
        let project = projects.first { $0.id == item.projectID }
        let projectValue = project.map { project in
            item.section.isEmpty || item.section == "Без раздела" ? project.name : "\(project.name) / \(item.section)"
        }
        let date = item.schedule.date.map { dateLabel($0, timed: item.schedule.isTimed) }
        let showsPriority = item.priority != 0 || committedKinds.contains(.priority) || tokens.contains { $0.kind == .priority }
        let dateButton = optionButton(.date, value: date, image: "calendar", item: item, tokens: tokens)
        let tagsButton = optionButton(.tags, value: tagValue, image: "number", item: item, tokens: tokens)
        let projectButton = optionButton(.project, value: projectValue, image: "folder", item: item, tokens: tokens)
        let priorityButton = optionButton(.priority, value: showsPriority ? priorityTitle(item.priority) : nil,
                                          image: "flag", item: item, tokens: tokens)
        if dynamicTypeSize.isAccessibilitySize {
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 4) {
                GridRow {
                    dateButton
                    tagsButton
                }
                GridRow {
                    projectButton
                    priorityButton
                }
            }
        } else {
            HStack(spacing: 6) {
                dateButton.layoutPriority(1)
                tagsButton
                projectButton
                priorityButton
            }
        }
    }

    private func optionButton(_ option: PhoneQuickTaskOption, value: String?, image: String, item: Item, tokens: [QuickToken]) -> some View {
        let selected = value != nil
        let optionTokens = tokens.filter { option.tokenKinds.contains($0.kind) }
        return Button {
            titleFocused = false
            options = OptionSession(kind: option, item: item)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: image)
                Text(value ?? option.title)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.88)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(selected ? phoneAccent : Color.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(minWidth: 44, minHeight: pillHeight)
            .background(selected ? phoneAccent.opacity(0.11) : Color(uiColor: .tertiarySystemFill), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
        .accessibilityValue(value ?? "")
        .contextMenu {
            ForEach(optionTokens, id: \.range.location) { token in
                Button("Оставить «\(token.value)» в названии") { keepLiteral(token) }
            }
        }
    }

    private func footer(canAdd: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                detailsButton.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                addButton(enabled: canAdd).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .trailing, spacing: 4) {
                detailsButton.frame(maxWidth: .infinity, alignment: .leading)
                addButton(enabled: canAdd)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private var detailsButton: some View {
        Button {
            titleFocused = false
            onDetails(draft, literals, stagedTags)
        } label: {
            Label("Подробнее", systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(phoneAccent)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("quickTaskDetails")
    }

    private func addButton(enabled: Bool) -> some View {
        Button(action: save) {
            Label("Добавить", systemImage: "arrow.up")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(enabled ? (colorScheme == .dark ? .black : .white) : .secondary)
                .padding(.horizontal, 14)
                .frame(minWidth: 44, minHeight: 44)
                .background(enabled ? phoneAccent : Color(uiColor: .tertiarySystemFill), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier("saveQuickTask")
    }

    private func parseTitle() -> ParsedTask {
        titleEditing.parse(draft, literals: literals)
    }

    private func unknownTags(in parsed: ParsedTask) -> [String] {
        let names = Hashtags.names(in: draft.title)
        return parsed.unknownTagNames.filter { name in
            names.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
        }
    }

    private func stageTag(_ name: String) {
        guard !tags.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return }
        stagedTags.append(Tag(name: name))
    }

    private func editTitle(_ text: String, selection: NSRange, insertedBoundary: Bool) -> (text: String, selection: NSRange) {
        let edited = titleEditing.edit(text, selection: selection, insertedBoundary: insertedBoundary, item: draft, literals: literals)
        draft = edited.item
        literals = edited.literals
        committedKinds.formUnion(edited.committedKinds)
        return (edited.item.title, edited.selection)
    }

    private func literalizeTitleToken(_ text: String, selection: NSRange) -> Bool {
        guard text == draft.title,
              let token = QuickLiteralToken.tokenToLiteralize(parsed: parseTitle(), selection: selection, backward: true) else { return false }
        keepLiteral(token)
        return true
    }

    private func keepLiteral(_ token: QuickToken) {
        literals.append(QuickLiteralToken(token))
    }

    private func apply(_ selection: Item, from session: OptionSession) {
        defer { options = nil }
        let detected = parseTitle().tokens
        switch session.kind {
        case .date:
            guard selection.schedule != session.item.schedule else { return }
            draft.schedule = selection.schedule
        case .tags:
            guard Set(selection.tagIDs) != Set(session.item.tagIDs) else { return }
            draft.tagIDs = selection.tagIDs
        case .project:
            guard selection.projectID != session.item.projectID || selection.section != session.item.section else { return }
            draft.projectID = selection.projectID
            draft.section = selection.section
        case .priority:
            guard selection.priority != session.item.priority else { return }
            draft.priority = selection.priority
        }
        let commands = detected.filter { session.kind.tokenKinds.contains($0.kind) }
        let updated = removingPhoneCommands(commands, from: draft.title, literals: literals)
        draft.title = updated.title
        literals = updated.literals
    }

    private func dateLabel(_ date: Date, timed: Bool) -> String {
        let style = Date.FormatStyle(locale: Locale(identifier: "ru_RU"), calendar: calendar, timeZone: calendar.timeZone)
        let day: String
        if calendar.isDateInToday(date) { day = "Сегодня" }
        else if calendar.isDateInTomorrow(date) { day = "Завтра" }
        else { day = date.formatted(style.day().month(.abbreviated)) }
        return timed ? day + ", " + date.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) : day
    }

    private func requestDismiss() {
        if draft == item && stagedTags.isEmpty { dismiss() }
        else { discard = true }
    }

    private func dismiss() {
        titleFocused = false
        onDismiss()
    }

    private func save() {
        var task = titleEditing.applying(parseTitle(), to: draft)
        task.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if store.save(task, stagedTags: stagedTags) {
            dismiss()
        } else {
            saveError = store.errorMessage ?? "Попробуйте сохранить ещё раз."
            store.errorMessage = nil
        }
    }

    private struct OptionSession {
        let kind: PhoneQuickTaskOption
        let item: Item
    }
}
