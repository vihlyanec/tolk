import SwiftUI
import TaktCore

struct PhoneSmartInputPreview: View {
    let parsed: ParsedTask
    let projects: [Project]
    let unknownTags: [String]
    let calendar: Calendar
    let keepLiteral: (QuickToken) -> Void
    let stageTag: (String) -> Void
    var includesOptionChips = true
    var committedDuration: Int? = nil

    var body: some View {
        let chips = chips
        if !chips.isEmpty {
            PhoneRecognitionFlow {
                ForEach(chips) { chip in
                    Menu {
                        ForEach(chip.tokens, id: \.range.location) { token in
                            Button("Оставить «\(token.value)» в названии") { keepLiteral(token) }
                        }
                    } label: {
                        Label(chip.title, systemImage: chip.symbol)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(phoneAccent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(phoneAccent.opacity(0.10), in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Можно оставить команду в названии")
                }
            }
            .accessibilityIdentifier("recognizedTaskFields")
        }
        if let committedDuration, !parsed.hasExplicitDuration {
            Label("\(committedDuration) мин", systemImage: "clock")
                .font(.footnote.weight(.medium))
                .foregroundStyle(phoneAccent)
        }
        ForEach(unknownTags, id: \.self) { name in
            Button {
                stageTag(name)
            } label: {
                Label("Создать тег «\(name)»", systemImage: "plus.circle")
                    .font(.subheadline)
                    .frame(minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.borderless)
        }
        if let warning = parsed.warnings.first {
            Text(warning)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var chips: [RecognitionChip] {
        var result: [RecognitionChip] = []
        func add(_ title: String, symbol: String, kinds: Set<QuickTokenKind>) {
            let tokens = parsed.tokens.filter { kinds.contains($0.kind) }
            if !tokens.isEmpty { result.append(RecognitionChip(title: title, symbol: symbol, tokens: tokens)) }
        }
        if includesOptionChips, let date = parsed.schedule.date {
            add(dateTitle(date), symbol: "calendar", kinds: [.date, .time])
        }
        if includesOptionChips, let project = projects.first(where: { $0.id == parsed.projectID }) {
            let label = project.name + (parsed.section.map { " / " + $0 } ?? "")
            add(label, symbol: "folder", kinds: [.project])
        }
        if includesOptionChips {
            add(parsed.priority == 0 ? "Без приоритета" : "\(priorityTitle(parsed.priority)) приоритет", symbol: "flag", kinds: [.priority])
            for token in parsed.tokens where token.kind == .tag {
                result.append(RecognitionChip(title: token.value, symbol: "number", tokens: [token]))
            }
        }
        add("\(parsed.duration) мин", symbol: "clock", kinds: [.duration])
        return result
    }

    private func dateTitle(_ date: Date) -> String {
        let style = Date.FormatStyle(locale: Locale(identifier: "ru_RU"), calendar: calendar, timeZone: calendar.timeZone)
        let day: String
        if calendar.isDateInToday(date) { day = "Сегодня" }
        else if calendar.isDateInTomorrow(date) { day = "Завтра" }
        else if calendar.isDate(date, equalTo: .now, toGranularity: .year) { day = date.formatted(style.day().month(.abbreviated)) }
        else { day = date.formatted(style.day().month(.abbreviated).year()) }
        return parsed.schedule.isTimed ? day + ", " + date.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) : day
    }
}

private struct RecognitionChip: Identifiable {
    var id: Int { tokens[0].range.location }
    let title: String
    let symbol: String
    let tokens: [QuickToken]
}

private struct PhoneRecognitionFlow: Layout {
    private let spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placements = arrangement(width: bounds.width, subviews: subviews).placements
        for (subview, placement) in zip(subviews, placements) {
            subview.place(at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                          anchor: .topLeading, proposal: ProposedViewSize(placement.size))
        }
    }

    private func arrangement(width: CGFloat, subviews: Subviews) -> (size: CGSize, placements: [CGRect]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, contentWidth: CGFloat = 0
        var placements: [CGRect] = []
        for subview in subviews {
            let natural = subview.sizeThatFits(.unspecified)
            let size = subview.sizeThatFits(ProposedViewSize(width: min(natural.width, width), height: nil))
            if x > 0 && x + size.width > width { x = 0; y += rowHeight; rowHeight = 0 }
            placements.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            contentWidth = max(contentWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: contentWidth, height: y + rowHeight), placements)
    }
}
