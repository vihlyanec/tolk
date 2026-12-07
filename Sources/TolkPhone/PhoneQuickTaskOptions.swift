import SwiftUI
import TaktCore

enum PhoneQuickTaskOption: Hashable {
    case date, tags, project, priority

    var title: String {
        switch self {
        case .date: "Дата"
        case .tags: "Теги"
        case .project: "Проект"
        case .priority: "Приоритет"
        }
    }

    var tokenKinds: Set<QuickTokenKind> {
        switch self {
        case .date: [.date, .time]
        case .tags: [.tag]
        case .project: [.project]
        case .priority: [.priority]
        }
    }
}

struct PhoneQuickTaskOptions: View {
    let option: PhoneQuickTaskOption
    let projects: [Project]
    let tags: [Tag]
    let calendar: Calendar
    let apply: (Item) -> Void
    let close: () -> Void

    @State private var draft: Item

    init(
        option: PhoneQuickTaskOption, item: Item, projects: [Project], tags: [Tag],
        calendar: Calendar, apply: @escaping (Item) -> Void, close: @escaping () -> Void
    ) {
        self.option = option
        self.projects = projects
        self.tags = tags
        self.calendar = calendar
        self.apply = apply
        self.close = close

        _draft = State(initialValue: item)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ViewThatFits(in: .vertical) {
                options.fixedSize(horizontal: false, vertical: true)
                ScrollView { options }
            }
            .frame(maxHeight: 398)
        }
        .tint(phoneAccent)
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
        .environment(\.locale, calendar.locale ?? Locale(identifier: "ru_RU"))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: close) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("К задаче")
            .accessibilityIdentifier("quickTaskOptionBack")

            Text(option.title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)

            if option != .priority {
                Button { apply(draft) } label: {
                    Text("Готово")
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("quickTaskOptionDone")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }

    private var options: some View {
        Group {
            switch option {
            case .date: dateOptions
            case .tags: tagOptions
            case .project: projectOptions
            case .priority: priorityOptions
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var dateOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { datePresets }
                VStack(alignment: .leading, spacing: 0) { datePresets }
            }

            DatePicker("Дата задачи", selection: selectedDay, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .accessibilityIdentifier("quickTaskDateCalendar")

            Divider()

            Toggle("Указать время", isOn: includesTime)
                .frame(minHeight: 44)
            if draft.schedule.isTimed {
                DatePicker("Время", selection: selectedTime, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.compact)
                    .frame(minHeight: 44)
            }
        }
    }

    @ViewBuilder
    private var datePresets: some View {
        let today = calendar.startOfDay(for: .now)
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) {
            datePreset("Сегодня", date: today)
            datePreset("Завтра", date: tomorrow)
        }
        Button {
            var value = draft
            value.schedule = .unscheduled
            apply(value)
        } label: {
            Text("Без даты")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 7)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func datePreset(_ title: String, date: Date) -> some View {
        let selected = draft.schedule.date.map { calendar.isDate($0, inSameDayAs: date) } ?? false
        return Button { chooseDay(date) } label: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(phoneAccent.opacity(selected ? 0.18 : 0.07), in: Capsule())
                .foregroundStyle(phoneAccent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var selectedDay: Binding<Date> {
        Binding(get: { draft.schedule.date ?? .now }, set: { chooseDay($0) })
    }

    private var selectedTime: Binding<Date> {
        Binding(get: { draft.schedule.date ?? .now }, set: { draft.schedule = .timed($0) })
    }

    private var includesTime: Binding<Bool> {
        Binding(get: { draft.schedule.isTimed }, set: { enabled in
            let date = draft.schedule.date ?? .now
            if enabled {
                let hour = calendar.isDateInToday(date)
                    ? min(23, calendar.component(.hour, from: .now) + 1)
                    : 9
                draft.schedule = .timed(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date)
            } else {
                draft.schedule = .day(calendar.startOfDay(for: date))
            }
        })
    }

    private func chooseDay(_ date: Date) {
        let day = calendar.startOfDay(for: date)
        if case .timed(let previous) = draft.schedule,
           let updated = calendar.date(
               bySettingHour: calendar.component(.hour, from: previous),
               minute: calendar.component(.minute, from: previous),
               second: 0,
               of: day
           ) {
            draft.schedule = .timed(updated)
        } else {
            draft.schedule = .day(day)
        }
    }

    private var tagOptions: some View {
        VStack(alignment: .leading, spacing: 0) {
            if tags.isEmpty {
                Text("Тегов пока нет")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            ForEach(tags) { tag in
                optionRow(tag.name, symbol: "number", selected: draft.tagIDs.contains(tag.id)) {
                    if draft.tagIDs.contains(tag.id) { draft.tagIDs.removeAll { $0 == tag.id } }
                    else { draft.tagIDs.append(tag.id) }
                }
            }
        }
    }

    private var projectOptions: some View {
        VStack(alignment: .leading, spacing: 0) {
            optionRow("Входящие", symbol: "tray", selected: draft.projectID == nil) { chooseProject(nil) }
            let available = projects.filter { $0.kind == draft.kind && (!$0.archived || $0.id == draft.projectID) }
            ForEach(available) { project in
                optionRow(project.name, symbol: "folder", selected: draft.projectID == project.id) { chooseProject(project) }
                if project.id == draft.projectID, !project.sections.isEmpty {
                    stagePicker(project)
                }
            }
        }
    }

    private func stagePicker(_ project: Project) -> some View {
        Picker("Этап", selection: $draft.section) {
            if !project.sections.contains(draft.section) {
                Text(draft.section).tag(draft.section)
            }
            ForEach(project.sections, id: \.self) { section in
                Text(section).tag(section)
            }
        }
        .pickerStyle(.menu)
        .padding(.leading, 32)
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityIdentifier("quickTaskStage")
    }

    private func chooseProject(_ project: Project?) {
        guard draft.projectID != project?.id else { return }
        draft.projectID = project?.id
        draft.section = project?.sections.first ?? "Без раздела"
    }

    private var priorityOptions: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach([1, 2, 3, 0], id: \.self) { priority in
                optionRow(priorityTitle(priority), symbol: "flag", selected: draft.priority == priority) {
                    var value = draft
                    value.priority = priority
                    apply(value)
                }
            }
        }
    }

    private func optionRow(
        _ title: String, symbol: String, selected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(phoneAccent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
