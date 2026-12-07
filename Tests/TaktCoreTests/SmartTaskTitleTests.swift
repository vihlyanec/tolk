import Foundation
import Testing
@testable import TaktCore

@Test func smartTaskTitleAppliesRecognizedFieldsToTheExistingDraft() throws {
    let calendar = Dates.calendar()
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 10)))
    let existing = Tag(name: "свой")
    let matching = Tag(name: "встречи")
    var project = Project(name: "Личный проект")
    project.sections = ["Без раздела", "На этой неделе"]
    var draft = Item(title: "План завтра в 18:30 !1 /Личный проект/На этой неделе #встречи на 45 мин")
    draft.body = "Описание на завтра"
    draft.tagIDs = [existing.id]
    draft.recurrence = .weekly
    draft.timedReminderOffsets = [15]
    let parsed = QuickParser.parse(draft.title, projects: [project], tags: [existing, matching], now: now, calendar: calendar,
                                   consumeRedundantCommands: true)
    let item = parsed.applyingCommands(to: draft)
    let date = try #require(item.schedule.date)
    #expect(item.id == draft.id && item.title == "План" && item.body == draft.body)
    #expect(item.projectID == project.id && item.section == "На этой неделе")
    #expect(item.priority == 1 && item.duration == 45 && item.tagIDs == [existing.id, matching.id])
    #expect(item.schedule.isTimed && calendar.component(.day, from: date) == 5 && calendar.component(.hour, from: date) == 18)
    #expect(calendar.component(.minute, from: date) == 30)
    #expect(item.recurrence == .weekly && item.timedReminderOffsets == [15])
}

@Test func smartTaskTitleUsesContextForClockButRelativeAndExplicitDatesStillWin() throws {
    let calendar = Dates.calendar()
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 16)))
    let selected = try #require(calendar.date(byAdding: .day, value: 3, to: calendar.startOfDay(for: now)))
    func parse(_ title: String, defaultDay: Date? = selected) -> ParsedTask {
        QuickParser.parse(title, projects: [], tags: [], now: now, calendar: calendar, defaultDay: defaultDay)
    }
    let laterClock = try #require(calendar.date(bySettingHour: 10, minute: 0, second: 0, of: selected))
    let actualClock = try #require(calendar.date(bySettingHour: 10, minute: 0, second: 0, of: now))
    #expect(parse("Звонок в 10").schedule == .timed(laterClock))
    #expect(parse("Звонок в 10").warnings.isEmpty)
    #expect(parse("Звонок в 10", defaultDay: nil).schedule == .timed(actualClock))
    #expect(parse("Звонок в 10", defaultDay: nil).warnings.count == 1)
    #expect(parse("Звонок через час").schedule == .timed(now.addingTimeInterval(3600)))
    #expect(parse("Звонок сегодня в 10").schedule == .timed(actualClock))
}

@Test func smartTaskTitleRetainsPlainTextUnknownCommandsAndLiteralTokens() throws {
    let context = Date(timeIntervalSinceReferenceDate: 820_000_000)
    let project = Project(name: "Личное")
    var draft = Item(title: "План  /нет-проекта #нет-тега 31.02.2026 !9")
    draft.schedule = .day(context)
    draft.priority = 2
    draft.projectID = project.id
    let unknown = QuickParser.parse(draft.title, projects: [project], tags: [], warnOnUnknownTags: false)
    #expect(unknown.applyingCommands(to: draft) == draft)
    #expect(unknown.unknownTagNames == ["нет-тега"])
    #expect(unknown.warnings.contains("Проект не найден — текст оставлен в названии"))
    #expect(unknown.warnings.allSatisfy { !$0.hasPrefix("Тег") })

    draft.title = "План завтра /Личное/Неизвестный"
    let detected = QuickParser.parse(draft.title, projects: [project], tags: [])
    let date = try #require(detected.tokens.first { $0.kind == .date })
    let parsed = QuickParser.parse(draft.title, projects: [project], tags: [], literalRanges: [date.range])
    let item = parsed.applyingCommands(to: draft)
    #expect(item.title == "План завтра" && item.projectID == project.id && item.section == "Без раздела")
    #expect(item.schedule == .day(context) && item.priority == 2)
    #expect(parsed.warnings.contains("Раздел не найден — выбран только проект «Личное»"))
}
