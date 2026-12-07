import SwiftUI
import TaktCore

struct PhoneCalendarView: View {
    let store: PhoneStore
    let calendar: Calendar
    let openSettings: () -> Void
    let addTask: (Date) -> Void
    let editTask: (Item) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedDate = Date()
    @State private var monthExpanded = true

    var body: some View {
        let day = calendar.startOfDay(for: selectedDate)
        let days = visibleDays
        let tasks = tasksByDay(visibleDays: days)
        let items = tasks[day, default: []]
        let persisted = Set(store.snapshot.items.map(\.id))

        VStack(spacing: 0) {
            monthHeading
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if monthExpanded {
                            monthGrid(days, tasks: tasks)
                                .padding(.horizontal, 6)
                            Divider()
                                .padding(.horizontal, 20)
                        }
                        agenda(items, day: day, persisted: persisted)
                            .padding(.horizontal, 20)
                    }
                    .padding(.vertical, 12)
                    .id("calendarStart")
                }
                .refreshable { await store.synchronize() }
                .onChange(of: selectedDate) { _, _ in scroll.scrollTo("calendarStart", anchor: .top) }
                .onChange(of: monthExpanded) { _, _ in scroll.scrollTo("calendarStart", anchor: .top) }
            }
        }
        .navigationTitle("Календарь")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { PhoneSettingsToolbar(openSettings: openSettings) }
        .safeAreaInset(edge: .bottom, alignment: .leading, spacing: 0) {
            PhoneBottomControls(store: store, addTitle: "Новая задача") { addTask(day) }
        }
    }

    private var monthHeading: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                monthTitle.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                monthControls.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                monthTitle
                monthControls
            }
        }
    }

    private var monthTitle: some View {
        Button { monthExpanded.toggle() } label: {
            HStack(spacing: 8) {
                Text(capitalizingFirst(selectedDate.formatted(dateStyle.month(.wide).year())))
                    .font(.title2.weight(.semibold))
                Image(systemName: monthExpanded ? "chevron.up" : "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(monthExpanded ? "Скрывает сетку месяца" : "Показывает сетку месяца для выбора дня")
    }

    private var monthControls: some View {
        HStack(spacing: 0) {
            Button { movePeriod(by: -1) } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(monthExpanded ? "Предыдущий месяц" : "Предыдущий день")
            Button { selectDay(.now) } label: {
                Text("Сегодня")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 6)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(!monthExpanded && calendar.isDateInToday(selectedDate))
            Button { movePeriod(by: 1) } label: {
                Image(systemName: "chevron.right")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(monthExpanded ? "Следующий месяц" : "Следующий день")
        }
        .buttonStyle(.borderless)
    }

    private func monthGrid(_ days: [Date], tasks: [Date: [Item]]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 4) {
            ForEach(0..<7, id: \.self) { offset in
                let weekday = (calendar.firstWeekday + offset - 1) % 7
                Text(calendar.shortStandaloneWeekdaySymbols[weekday])
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityHidden(true)
            }
            ForEach(days, id: \.self) { day in
                let entries = tasks[day, default: []]
                dayButton(day, count: entries.count, completed: entries.count(where: \.completed))
            }
        }
    }

    private func dayButton(_ day: Date, count: Int, completed: Int) -> some View {
        let selected = calendar.isDate(day, inSameDayAs: selectedDate)
        let today = calendar.isDateInToday(day)
        let inMonth = calendar.isDate(day, equalTo: selectedDate, toGranularity: .month)
        let selectedText: Color = colorScheme == .dark ? .black : .white

        return Button { selectDay(day) } label: {
            VStack(spacing: 2) {
                Text(day, format: dateStyle.day())
                    .font(.callout.weight(selected || today ? .semibold : .regular).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(selected ? selectedText : inMonth ? .primary : .secondary)
                    .padding(4)
                    .frame(minWidth: 32, minHeight: 32)
                    .background(selected ? phoneAccent : .clear, in: Circle())
                    .overlay { Circle().strokeBorder(today && !selected ? phoneAccent : .clear) }
                Circle()
                    .fill(count > completed ? phoneAccent : count > 0 ? .secondary : .clear)
                    .frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(dateStyle.weekday(.wide).day().month(.wide).year()))
        .accessibilityValue(count == 0 ? "Нет задач" : "Задач \(count), завершено \(completed)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func agenda(_ items: [Item], day: Date, persisted: Set<UUID>) -> some View {
        let allDay = items.filter { !$0.schedule.isTimed }
        let timed = items.filter(\.schedule.isTimed)
        let preferences = store.snapshot.preferences

        return VStack(alignment: .leading, spacing: 12) {
            Text(capitalizingFirst(day.formatted(dateStyle.weekday(.wide).day().month(.wide))))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if items.isEmpty {
                Text("На этот день задач нет")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            if !allDay.isEmpty {
                agendaSection(allDay, persisted: persisted)
            }
            PhoneDayTimeline(
                day: day, items: timed, projects: store.snapshot.projects, persisted: persisted,
                calendar: calendar, preferredStartHour: preferences.startHour, preferredEndHour: preferences.endHour,
                toggleCompletion: toggleCompletion, editTask: editTask
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func agendaSection(_ items: [Item], persisted: Set<UUID>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Весь день")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)
            ForEach(items) { item in
                agendaRow(item, isPersisted: persisted.contains(item.id))
            }
        }
    }

    private func toggleCompletion(_ item: Item) {
        withAnimation(reduceMotion ? nil : phoneRowAnimation) {
            store.toggleCompletion(item)
        }
    }

    private func agendaRow(_ item: Item, isPersisted: Bool) -> some View {
        let details = agendaDetails(item, isPersisted: isPersisted)
        let tint = store.snapshot.projects.first(where: { $0.id == item.projectID }).map { projectColor($0.color) } ?? .secondary

        return HStack(spacing: 4) {
            if isPersisted {
                Button { toggleCompletion(item) } label: {
                    Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(item.completed ? tint : .secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.completed ? "Вернуть задачу" : "Завершить задачу")
                .accessibilityValue(item.title)
                Button { editTask(item) } label: { details }
                    .buttonStyle(.plain)
                    .accessibilityHint("Открывает задачу")
            } else {
                Image(systemName: "repeat")
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                details
            }
        }
        .background(tint.opacity(item.completed ? 0.08 : 0.17), in: RoundedRectangle(cornerRadius: 8))
    }

    private func agendaDetails(_ item: Item, isPersisted: Bool) -> some View {
        var metadata: [String] = []
        if let project = store.snapshot.projects.first(where: { $0.id == item.projectID }) {
            metadata.append(project.name)
        }
        if !isPersisted { metadata.append("Будущий повтор") }

        return VStack(alignment: .leading, spacing: 4) {
            Text(item.title)
                .foregroundStyle(item.completed ? .secondary : .primary)
                .strikethrough(item.completed)
            if !metadata.isEmpty {
                Text(metadata.joined(separator: " · "))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var visibleDays: [Date] {
        guard let month = calendar.dateInterval(of: .month, for: selectedDate),
              let last = calendar.date(byAdding: .day, value: -1, to: month.end),
              let start = calendar.dateInterval(of: .weekOfYear, for: month.start)?.start,
              let end = calendar.dateInterval(of: .weekOfYear, for: last)?.end,
              let count = calendar.dateComponents([.day], from: start, to: end).day,
              count > 0 else { return [] }
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private func tasksByDay(visibleDays: [Date]) -> [Date: [Item]] {
        guard let lower = visibleDays.first, let last = visibleDays.last,
              let upper = calendar.date(byAdding: .day, value: 1, to: last) else { return [:] }
        let archived = Set(store.snapshot.projects.filter(\.archived).map(\.id))
        let occurrences = RecurringCalendar.occurrences(
            items: store.snapshot.items,
            from: lower,
            to: upper,
            calendar: calendar
        ).filter { item in item.projectID.map { !archived.contains($0) } ?? true }

        var result: [Date: [Item]] = [:]
        for item in occurrences {
            guard let start = item.schedule.date else { continue }
            let firstDay = calendar.startOfDay(for: start)
            guard let end = item.end ?? calendar.date(byAdding: .day, value: 1, to: firstDay) else { continue }
            var day = max(firstDay, lower)
            while day < end, day < upper {
                result[day, default: []].append(item)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        for day in result.keys {
            result[day]?.sort { lhs, rhs in
                if lhs.schedule.date != rhs.schedule.date {
                    return (lhs.schedule.date ?? day) < (rhs.schedule.date ?? day)
                }
                let order = lhs.title.localizedStandardCompare(rhs.title)
                return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
            }
        }
        return result
    }

    private func selectDay(_ date: Date) {
        selectedDate = date
        monthExpanded = false
    }

    private func movePeriod(by amount: Int) {
        let unit: Calendar.Component = monthExpanded ? .month : .day
        let start = calendar.dateInterval(of: unit, for: selectedDate)?.start ?? selectedDate
        guard let moved = calendar.date(byAdding: unit, value: amount, to: start) else { return }
        selectedDate = moved
    }

    private var dateStyle: Date.FormatStyle {
        Date.FormatStyle(locale: Locale(identifier: "ru_RU"), calendar: calendar, timeZone: calendar.timeZone)
    }

    private func capitalizingFirst(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}
