import SwiftUI
import TaktCore

struct PhoneDayTimeline: View {
    let day: Date
    let items: [Item]
    let projects: [Project]
    let persisted: Set<UUID>
    let calendar: Calendar
    let preferredStartHour: Int
    let preferredEndHour: Int
    let toggleCompletion: (Item) -> Void
    let editTask: (Item) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var axisWidth = 52.0
    @ScaledMetric(relativeTo: .body) private var hourHeight = 96.0
    @ScaledMetric(relativeTo: .body) private var minimumCardHeight = 44.0

    var body: some View {
        let placements = CalendarLayout.placements(items: items, day: day, calendar: calendar)
        let plan = PhoneDayTimelinePlan(
            placements: placements, preferredStartHour: preferredStartHour, preferredEndHour: preferredEndHour,
            hourHeight: hourHeight, cardHeight: max(44, minimumCardHeight)
        )
        let records = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = plan.blocks.compactMap { records[$0.id] }

        VStack(alignment: .leading, spacing: 10) {
            Text("По времени")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            if !entries.isEmpty && (dynamicTypeSize.isAccessibilitySize || !plan.hasRoomForCards) {
                hourlyAgenda(entries, plan: plan)
            } else {
                ViewThatFits(in: .horizontal) {
                    timeGrid(plan: plan, records: records)
                        .frame(minWidth: axisWidth + plan.minimumLaneWidth)
                    hourlyAgenda(entries, plan: plan)
                }
            }
        }
    }

    private func timeGrid(plan: PhoneDayTimelinePlan, records: [UUID: Item]) -> some View {
        GeometryReader { geometry in
            let gridWidth = max(0, geometry.size.width - axisWidth)
            ZStack(alignment: .topLeading) {
                hourLines(plan: plan, gridWidth: gridWidth)
                    .accessibilityHidden(true)
                ForEach(plan.blocks) { block in
                    if let item = records[block.id] {
                        let width = block.width * gridWidth
                        taskCard(item, compact: true)
                            .frame(width: width - 4, height: block.height)
                            .offset(x: axisWidth + block.left * gridWidth + 2, y: block.top)
                    }
                }
            }
        }
        .frame(height: plan.height + 22)
        .accessibilityIdentifier("calendarDayTimeline")
    }

    private func hourLines(plan: PhoneDayTimelinePlan, gridWidth: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.quaternary)
                .frame(width: 1, height: plan.height)
                .offset(x: axisWidth)
            ForEach(plan.firstHour...plan.lastHour, id: \.self) { hour in
                let top = CGFloat(hour - plan.firstHour) * hourHeight
                hourLabel(hour)
                    .offset(y: top)
                Rectangle()
                    .fill(.quaternary)
                    .frame(width: gridWidth, height: 1)
                    .offset(x: axisWidth, y: top)
            }
        }
    }

    private func hourlyAgenda(_ entries: [Item], plan: PhoneDayTimelinePlan) -> some View {
        let byHour = Dictionary(grouping: entries) { item in
            calendar.component(.hour, from: max(day, item.schedule.date ?? day))
        }
        return LazyVStack(spacing: 0) {
            ForEach(plan.firstHour...plan.lastHour, id: \.self) { hour in
                HStack(alignment: .top, spacing: 8) {
                    hourLabel(hour)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 6) {
                        Rectangle()
                            .fill(.quaternary)
                            .frame(height: 1)
                            .accessibilityHidden(true)
                        ForEach(byHour[hour, default: []]) { taskCard($0, compact: false) }
                    }
                    .padding(.bottom, hour == plan.lastHour ? 0 : 6)
                }
                .frame(minHeight: hour == plan.lastHour ? 22 : 38, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("calendarTimedAgenda")
    }

    private func hourLabel(_ hour: Int) -> some View {
        Text(String(format: "%02d:00", hour))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(width: min(axisWidth - 8, 92), alignment: .trailing)
    }

    private func taskCard(_ item: Item, compact: Bool) -> some View {
        let recorded = persisted.contains(item.id)
        let times = timeRange(item)
        let tint = projects.first(where: { $0.id == item.projectID }).map { projectColor($0.color) } ?? .secondary
        let shape = RoundedRectangle(cornerRadius: 8)

        return HStack(alignment: compact ? .top : .center, spacing: 0) {
            if recorded {
                Button { toggleCompletion(item) } label: {
                    Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(item.completed ? tint : .secondary)
                        .frame(width: 44, height: 44)
                        .frame(maxHeight: compact ? .infinity : nil, alignment: .top)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.completed ? "Вернуть задачу" : "Завершить задачу")
                .accessibilityValue(item.title)
            } else {
                Image(systemName: "repeat")
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }

            if recorded {
                Button { editTask(item) } label: { cardDetails(item, times: times, compact: compact) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                    .accessibilityValue(item.completed ? "\(times.full), завершена" : times.full)
                    .accessibilityHint("Открывает задачу")
            } else {
                cardDetails(item, times: times, compact: compact)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(item.title)
                    .accessibilityValue("\(times.full), будущий повтор")
            }
        }
        .background(tint.opacity(item.completed ? 0.08 : 0.17), in: shape)
        .background(Color(uiColor: .systemBackground), in: shape)
        .overlay {
            shape.strokeBorder(tint.opacity(item.completed ? 0.17 : 0.42))
                .allowsHitTesting(false)
        }
    }

    private func cardDetails(_ item: Item, times: (start: String, full: String), compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(item.completed ? .secondary : .primary)
                .strikethrough(item.completed)
                .lineLimit(compact ? 1 : nil)
            ViewThatFits(in: .horizontal) {
                Text(times.full).fixedSize()
                Text(times.start)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.trailing, 5)
        .padding(.vertical, 3)
        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, maxHeight: compact ? .infinity : nil,
               alignment: compact ? .topLeading : .leading)
        .contentShape(Rectangle())
    }

    private func timeRange(_ item: Item) -> (start: String, full: String) {
        guard let start = item.schedule.date, let end = item.end,
              let upper = calendar.date(byAdding: .day, value: 1, to: day) else { return ("", "") }
        let style = Date.FormatStyle(locale: calendar.locale ?? Locale(identifier: "ru_RU"),
                                     calendar: calendar, timeZone: calendar.timeZone)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        let beginning = max(day, start).formatted(style)
        let finish = end >= upper ? "24:00" : end.formatted(style)
        return (beginning, "\(beginning)–\(finish)")
    }
}

struct PhoneDayTimelinePlan {
    struct Block: Identifiable {
        let id: UUID
        let top: CGFloat
        let height: CGFloat
        let left: CGFloat
        let width: CGFloat
    }

    let blocks: [Block]
    let firstHour: Int
    let lastHour: Int
    let height: CGFloat
    let minimumLaneWidth: CGFloat
    let hasRoomForCards: Bool

    init(placements: [EventPlacement], preferredStartHour: Int, preferredEndHour: Int,
         hourHeight: CGFloat, cardHeight: CGFloat) {
        let pointsPerMinute = hourHeight / 60
        let earliest = placements.map(\.startMinute).min()
        firstHour = earliest.map { max(0, Int($0 / 60) - 1) } ?? min(23, max(0, preferredStartHour))
        let latest = placements.map { placement in
            max(placement.endMinute, placement.startMinute + (cardHeight + 1) / pointsPerMinute)
        }.max() ?? 0
        lastHour = max(firstHour + 1, min(24, max(preferredEndHour, Int(ceil(latest / 60)))))
        height = CGFloat(lastHour - firstHour) * hourHeight
        let visualPlacements = Self.reservingTouchSpace(
            placements, minimumMinutes: Double((cardHeight + 2) / pointsPerMinute)
        )
        let visualLanes = Dictionary(visualPlacements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Each lane needs a completion target, an edit target, and two 2pt gutters.
        minimumLaneWidth = CGFloat(visualPlacements.map(\.laneCount).max() ?? 0) * 92

        let firstMinute = CGFloat(firstHour * 60)
        blocks = placements.map { placement in
            let lane = visualLanes[placement.id] ?? placement
            return Block(
                id: placement.id,
                top: (placement.startMinute - firstMinute) * pointsPerMinute + 1,
                height: max(cardHeight, (placement.endMinute - placement.startMinute) * pointsPerMinute - 2),
                left: CGFloat(lane.lane) / CGFloat(lane.laneCount),
                width: 1 / CGFloat(lane.laneCount)
            )
        }

        // A 44pt target that would run past midnight goes in the hourly agenda.
        var frames: [CGRect] = []
        var fits = true
        for block in blocks {
            let frame = CGRect(x: block.left, y: block.top, width: block.width, height: block.height)
            if frame.maxY > height + 0.01 || frames.contains(where: {
                let intersection = $0.intersection(frame)
                return !intersection.isNull && intersection.width > 0.0001 && intersection.height > 0.01
            }) {
                fits = false
                break
            }
            frames.append(frame)
        }
        hasRoomForCards = fits
    }

    private static func reservingTouchSpace(_ placements: [EventPlacement], minimumMinutes: Double) -> [EventPlacement] {
        guard placements.contains(where: { $0.endMinute - $0.startMinute < minimumMinutes }) else { return placements }
        // Reuse the lane solver for hit areas on a day without a clock change.
        // The real placements still supply the on-screen start and end.
        let day = Date(timeIntervalSince1970: 0)
        let reservations = placements.map { placement in
            var reservation = Item(title: "")
            reservation.id = placement.id
            reservation.schedule = .timed(day.addingTimeInterval(placement.startMinute * 60))
            reservation.duration = Int(ceil(max(minimumMinutes, placement.endMinute - placement.startMinute)))
            return reservation
        }
        return CalendarLayout.placements(items: reservations, day: day, calendar: Dates.calendar(zone: "UTC"))
    }
}
