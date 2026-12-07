import Foundation

/// The shared replica is a document written by one installation into the selected folder.
public struct CloudWorkspaceReplica: Codable, Equatable, Sendable {
    public let deviceID: UUID
    fileprivate var version = 1
    fileprivate var clock = 0
    fileprivate var records: [String: [String: CloudField]] = [:]
}

/// Kept in the same SQLite transaction as the workspace. The baseline is what
/// the user last saw, including any relationship repairs made when displaying it.
public struct CloudWorkspaceState: Codable, Equatable, Sendable {
    fileprivate var baseline: [String: SyncFields]
    fileprivate var replica: CloudWorkspaceReplica
}

fileprivate struct CloudStamp: Codable, Equatable, Comparable, Sendable {
    let clock: Int
    let device: UUID

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.clock != rhs.clock { return lhs.clock < rhs.clock }
        return lhs.device.uuidString < rhs.device.uuidString
    }
}

fileprivate struct CloudField: Codable, Equatable, Sendable {
    let stamp: CloudStamp
    let value: SyncJSON
}

public enum CloudWorkspace {
    /// Pass every readable replica from the folder, including this device's.
    /// Commit the returned snapshot before writing or retrying its replica.
    public static func reconcile(
        _ current: Snapshot, replicas: [CloudWorkspaceReplica], deviceID: UUID
    ) throws -> (snapshot: Snapshot, replica: CloudWorkspaceReplica) {
        // A new connection can have no matching state, including after an older build deleted its bookmark on disconnect.
        // Keep visible local records, while letting the new folder supply the baseline for records it already knows.
        let state = current.cloudWorkspace.flatMap { $0.replica.deviceID == deviceID ? $0 : nil }
        guard state?.replica.version ?? 1 == 1 else {
            throw TaktError.invalid("Неподдерживаемая версия локальных данных iCloud")
        }
        let local = try project(current.validated())
        var result = CloudWorkspaceReplica(
            deviceID: deviceID, clock: state?.replica.clock ?? 0, records: state?.replica.records ?? [:]
        )
        for replica in replicas + [result] {
            guard replica.version == 1, replica.clock >= 0, replica.clock < Int.max else {
                throw TaktError.invalid("Неподдерживаемая версия данных iCloud")
            }
            result.clock = max(result.clock, replica.clock)
            for (key, fields) in replica.records {
                guard RecordKey(key) != nil, fields[removed]?.value.bool != nil else {
                    throw TaktError.invalid("Некорректная запись iCloud")
                }
                for (field, candidate) in fields {
                    guard candidate.stamp.clock > 0, candidate.stamp.clock <= replica.clock else {
                        throw TaktError.invalid("Некорректная версия записи iCloud")
                    }
                    if let installed = result.records[key]?[field] {
                        if installed.stamp == candidate.stamp, installed.value != candidate.value {
                            throw TaktError.invalid("Обнаружены разные копии одной версии записи iCloud")
                        }
                        guard installed.stamp < candidate.stamp else { continue }
                    }
                    result.records[key, default: [:]][field] = candidate
                }
            }
        }

        let stamp = CloudStamp(clock: result.clock + 1, device: deviceID)
        let baseline = state?.baseline ?? [:]
        let reordered = RecordKind.allCases.filter { kind in
            orderedKeys(kind, in: baseline) != orderedKeys(kind, in: local)
        }
        for (key, fields) in local {
            let previous = baseline[key]
            // Joining a folder imports known records first. Local IDs new to that
            // folder seed it, while retained tombstones block stale resurrection.
            if state == nil, result.records[key] != nil { continue }
            let keys = Set(fields.keys).union(previous.map { Set($0.keys) } ?? [])
            for field in keys {
                let value = fields[field] ?? .null
                let forcedOrder = field == order && reordered.contains { key.hasPrefix($0.rawValue + ":") }
                guard previous?[field] != fields[field] || forcedOrder else { continue }
                if result.records[key]?[field]?.value != value {
                    result.records[key, default: [:]][field] = CloudField(stamp: stamp, value: value)
                    result.clock = stamp.clock
                }
            }
        }
        for key in baseline.keys where local[key] == nil {
            result.records[key, default: [:]][removed] = CloudField(stamp: stamp, value: .bool(true))
            result.clock = stamp.clock
        }
        for key in Array(result.records.keys) {
            if let marker = result.records[key]?[removed], marker.value.bool == true {
                result.records[key] = [removed: marker]
            }
        }

        var next = try materialize(result.records, preserving: current)
        next.cloudWorkspace = CloudWorkspaceState(baseline: try project(next), replica: result)
        return (try next.validated(), result)
    }

    private enum RecordKind: String, CaseIterable {
        case project, tag, item
    }

    private struct RecordKey {
        let kind: RecordKind
        let id: UUID

        init?(_ value: String) {
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let kind = RecordKind(rawValue: String(parts[0])),
                  let id = UUID(uuidString: String(parts[1])), value == Self.string(kind, id) else { return nil }
            self.kind = kind
            self.id = id
        }

        static func string(_ kind: RecordKind, _ id: UUID) -> String {
            kind.rawValue + ":" + id.uuidString
        }
    }

    private static let order = "$order"
    private static let removed = "$removed"
    private static let localItemFields = ["stickyOpen", "stickyPinned", "stickyFrame", "stickyCollapsed", "stickyExpandedHeight"]
    private static let itemGroups: [String: [String]] = [
        "$placement": ["projectID", "section"],
        "$status": ["completed", "completedAt", "wontDoAt", "sectionBeforeCompletion"],
        "$recurrence": ["recurrence", "repeatEveryDays", "recurrenceSourceID", "recurrenceEndDate", "recurrenceOriginalDate", "repeatParentID", "externalRecurrence"]
    ]

    private static func fields<T: Encodable>(_ value: T) throws -> SyncFields {
        try JSONDecoder().decode(SyncFields.self, from: JSONEncoder().encode(value))
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ fields: SyncFields) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(fields))
    }

    private static func project(_ snapshot: Snapshot) throws -> [String: SyncFields] {
        var result: [String: SyncFields] = [:]
        let calendar = Dates.calendar(zone: snapshot.preferences.timeZone)

        func store(_ fields: SyncFields, _ kind: RecordKind, _ id: UUID, _ index: Int) {
            var fields = fields
            fields["id"] = nil
            fields[order] = .number(Double(index))
            fields[removed] = .bool(false)
            result[RecordKey.string(kind, id)] = fields
        }

        for (index, value) in snapshot.projects.enumerated() {
            store(try fields(value), .project, value.id, index)
        }
        for (index, value) in snapshot.tags.enumerated() {
            store(try fields(value), .tag, value.id, index)
        }
        for (index, value) in snapshot.items.enumerated() {
            var data = try fields(value)
            for field in localItemFields { data[field] = nil }
            if case .day(let date) = value.schedule {
                let day = calendar.dateComponents([.year, .month, .day], from: date)
                data["schedule"] = .array([day.year, day.month, day.day].map { .number(Double($0 ?? 0)) })
            }
            // Link IDs are meaningful only to the local TickTick integration.
            if let checklist = data["checklist"]?.array {
                data["checklist"] = .array(checklist.map { check in
                    var fields = check.object ?? [:]
                    fields["tickTickID"] = nil
                    return .object(fields)
                })
            }
            for (group, keys) in itemGroups {
                var grouped: SyncFields = [:]
                for key in keys { grouped[key] = data.removeValue(forKey: key) ?? .null }
                data[group] = .object(grouped)
            }
            store(data, .item, value.id, index)
        }
        return result
    }

    private static func orderedKeys(_ kind: RecordKind, in records: [String: SyncFields]) -> [String] {
        records.keys.filter { $0.hasPrefix(kind.rawValue + ":") }.sorted {
            let left = records[$0]?[order]?.int ?? Int.max
            let right = records[$1]?[order]?.int ?? Int.max
            return left == right ? $0 < $1 : left < right
        }
    }

    private static func materialize(
        _ records: [String: [String: CloudField]], preserving current: Snapshot
    ) throws -> Snapshot {
        let live = records.compactMapValues { fields -> SyncFields? in
            guard fields[removed]?.value.bool == false else { return nil }
            return fields.mapValues(\.value)
        }
        let calendar = Dates.calendar(zone: current.preferences.timeZone)
        let originals = Dictionary(uniqueKeysWithValues: current.items.map { ($0.id, $0) })
        var next = current
        next.projects = []
        next.tags = []
        next.items = []

        func models(_ kind: RecordKind) -> [(UUID, SyncFields)] {
            orderedKeys(kind, in: live).compactMap { key in
                guard let id = RecordKey(key)?.id, var values = live[key] else { return nil }
                values["id"] = .string(id.uuidString)
                return (id, values)
            }
        }
        next.projects = try models(.project).map { try decode(Project.self, $0.1) }
        next.tags = try models(.tag).map { try decode(Tag.self, $0.1) }
        repairTagParents(in: &next.tags)
        let projects = Set(next.projects.map(\.id))
        let tags = Set(next.tags.map(\.id))
        next.items = try models(.item).map { id, fields in
            var data = fields
            for (group, keys) in itemGroups {
                guard let values = data[group]?.object else { throw TaktError.invalid("Повреждены свойства задачи iCloud") }
                for key in keys { data[key] = values[key] }
            }
            let dayParts = data["schedule"]?.array
            if dayParts != nil { data["schedule"] = .object(["unscheduled": .object([:])]) }
            for key in localItemFields { data[key] = nil }
            let original = originals[id]
            data["stickyOpen"] = .bool(original?.stickyOpen ?? false)
            data["stickyPinned"] = .bool(original?.stickyPinned ?? true)
            var item = try decode(Item.self, data)
            item.stickyFrame = original?.stickyFrame
            item.stickyCollapsed = original?.stickyCollapsed
            item.stickyExpandedHeight = original?.stickyExpandedHeight
            if let dayParts {
                let parts = dayParts.compactMap(\.int)
                guard dayParts.count == 3, parts.count == 3,
                      dayParts == parts.map({ .number(Double($0)) }),
                      (1...9999).contains(parts[0]),
                      let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
                    throw TaktError.invalid("Некорректная дата задачи iCloud")
                }
                let components = calendar.dateComponents([.year, .month, .day], from: day)
                guard components.year == parts[0], components.month == parts[1], components.day == parts[2] else {
                    throw TaktError.invalid("Некорректная дата задачи iCloud")
                }
                item.schedule = .day(day)
            }
            if let id = item.projectID, !projects.contains(id) {
                item.projectID = nil
                item.section = "Без раздела"
            }
            item.tagIDs.removeAll { !tags.contains($0) }
            let localCheckIDs = Dictionary((original?.checklist ?? []).compactMap { check in
                check.tickTickID.map { (check.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            for index in item.checklist.indices {
                item.checklist[index].tickTickID = localCheckIDs[item.checklist[index].id]
            }
            if item.deleted { item.stickyOpen = false }
            return item
        }
        return next
    }

    private static func repairTagParents(in tags: inout [Tag]) {
        let indices = Dictionary(uniqueKeysWithValues: tags.indices.map { (tags[$0].id, $0) })
        for index in tags.indices {
            var seen: Set<UUID> = [tags[index].id]
            var edge = index
            while let id = tags[edge].parentID {
                guard seen.insert(id).inserted, let parent = indices[id] else {
                    tags[edge].parentID = nil
                    break
                }
                edge = parent
            }
        }
    }
}
