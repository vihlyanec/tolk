import Foundation

extension Snapshot {
    public mutating func toggleTaskCompletion(_ item: Item, calendar: Calendar, at now: Date = .now) {
        guard item.kind == .task, !item.deleted, item.wontDoAt == nil else { return }
        if !items.contains(where: { $0.id == item.id }) { items.append(item) }
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].completed.toggle()
        items[index].modified = now
        items[index].completedAt = item.completed ? nil : now
        if let project = projects.first(where: { $0.id == item.projectID && !$0.archived }) {
            let destination = item.completed
                ? project.moveOnReopen ?? (item.section == project.moveOnCompletion ? item.sectionBeforeCompletion : nil)
                : project.moveOnCompletion
            if let destination, project.sections.contains(destination), item.section != destination {
                if !item.completed { items[index].sectionBeforeCompletion = item.section }
                items[index].section = destination
            }
        }
        if item.completed { items[index].sectionBeforeCompletion = nil }
        if !item.completed { appendNextTaskOccurrence(of: item, calendar: calendar, at: now) }
    }

    public mutating func appendNextTaskOccurrence(of item: Item, calendar: Calendar, at now: Date) {
        guard var next = RecurringCalendar.next(item, in: items, calendar: calendar),
              !items.contains(where: {
                  $0.id == next.id || $0.repeatParentID == item.id ||
                  ($0.recurrenceSourceID == next.recurrenceSourceID && ($0.recurrenceOriginalDate ?? $0.schedule.date) == next.recurrenceOriginalDate)
              }) else { return }
        next.created = now
        next.modified = now
        items.append(next)
    }
}
