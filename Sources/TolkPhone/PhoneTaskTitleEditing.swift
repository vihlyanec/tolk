import Foundation
import TaktCore

struct PhoneTaskTitleEdit {
    var item: Item
    var literals: [QuickLiteralToken]
    var selection: NSRange
    var committedKinds: Set<QuickTokenKind> = []
}

struct PhoneTaskTitleEditing {
    let projects: [Project]
    let tags: [Tag]
    let calendar: Calendar

    func parse(_ item: Item, literals: [QuickLiteralToken], now: Date = .now) -> ParsedTask {
        parse(item, ignoring: QuickLiteralToken.ranges(literals, in: item.title), now: now)
    }

    func applying(_ parsed: ParsedTask, to item: Item) -> Item {
        var updated = parsed.applyingCommands(to: item)
        // A date entered after an already applied time moves that time to the new day.
        if case .day(let day) = updated.schedule, case .timed(let time) = item.schedule {
            let clock = calendar.dateComponents([.hour, .minute, .second], from: time)
            if let date = calendar.date(bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0,
                                        second: clock.second ?? 0, of: day) {
                updated.schedule = .timed(date)
            }
        }
        return updated
    }

    func edit(_ text: String, selection: NSRange, insertedBoundary: Bool, item: Item,
              literals: [QuickLiteralToken], now: Date = .now) -> PhoneTaskTitleEdit {
        var result = PhoneTaskTitleEdit(item: item, literals: QuickLiteralToken.rebased(literals, from: item.title, to: text),
                                       selection: selection)
        result.item.title = text
        let source = text as NSString
        guard insertedBoundary, selection.length == 0, selection.location > 0,
              selection.location <= source.length else { return result }
        let delimiter = source.rangeOfComposedCharacterSequence(at: selection.location - 1)
        guard source.substring(with: delimiter).allSatisfy(\.isWhitespace) else { return result }
        let literalRanges = QuickLiteralToken.ranges(result.literals, in: text)
        let detected = parse(result.item, ignoring: literalRanges, now: now)
        let pending = detected.tokens.filter { token in
            guard NSMaxRange(token.range) <= delimiter.location,
                  let range = Range(token.range, in: text), range.upperBound < text.endIndex,
                  text[range.upperBound].isWhitespace else { return true }
            return canContinue(token, in: source, before: delimiter.location)
        }
        let parsed = pending.isEmpty ? detected : parse(result.item, ignoring: literalRanges + pending.map(\.range), now: now)
        guard !parsed.tokens.isEmpty else { return result }
        let remaining = removingPhoneCommands(parsed.tokens, from: text, literals: result.literals, selection: selection)
        result.item = applying(parsed, to: result.item)
        result.item.title = remaining.title
        result.literals = remaining.literals
        result.selection = remaining.selection ?? selection
        result.committedKinds = Set(parsed.tokens.map(\.kind))
        return result
    }

    private func parse(_ item: Item, ignoring ranges: [NSRange], now: Date) -> ParsedTask {
        QuickParser.parse(item.title, projects: projects, tags: tags, now: now, calendar: calendar,
                          literalRanges: ranges, consumeRedundantCommands: true,
                          defaultDay: item.schedule.date, warnOnUnknownTags: false)
    }

    private func canContinue(_ token: QuickToken, in text: NSString, before boundary: Int) -> Bool {
        if token.kind == .date {
            let words = token.value.split(whereSeparator: \.isWhitespace)
            // A named month can be followed by a space and an optional four-digit year.
            return NSMaxRange(token.range) == boundary && words.count == 2 && words[0].allSatisfy(\.isNumber)
        }
        guard token.kind == .project, !token.value.hasSuffix("\"") else { return false }
        let prefix = text.substring(with: NSRange(location: token.range.location, length: boundary - token.range.location)) + " "
        let unquotedHead = prefix.replacingOccurrences(of: "\"/", with: "/").replacingOccurrences(of: "/\"", with: "/")
        return QuickProjectPath.completions(for: token.value, projects: projects).contains { completion in
            completion.command.range(of: unquotedHead, options: [.anchored, .caseInsensitive]) != nil
        }
    }
}

func removingPhoneCommands(_ tokens: [QuickToken], from title: String, literals: [QuickLiteralToken],
                           selection: NSRange? = nil) -> (title: String, literals: [QuickLiteralToken], selection: NSRange?) {
    var title = title
    var literals = literals
    var selection = selection
    for token in tokens.reversed() {
        guard let range = Range(token.range, in: title) else { continue }
        var end = range.upperBound
        if end < title.endIndex, title[end].isWhitespace { end = title.index(after: end) }
        let removed = NSRange(range.lowerBound..<end, in: title)
        let updated = title.replacingCharacters(in: range.lowerBound..<end, with: "")
        literals = literals.compactMap { original in
            guard NSIntersectionRange(original.range, removed).length == 0 else { return nil }
            var literal = original
            if literal.location >= NSMaxRange(removed) { literal.location -= removed.length }
            return literal.matches(updated) ? literal : nil
        }
        title = updated
        if let current = selection {
            let start = min(current.location, max(removed.location, current.location - removed.length))
            let end = min(NSMaxRange(current), max(removed.location, NSMaxRange(current) - removed.length))
            selection = NSRange(location: start, length: end - start)
        }
    }
    return (title, literals, selection)
}
