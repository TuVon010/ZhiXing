#if os(iOS)
import EventKit
import SwiftUI
#if SWIFT_PACKAGE
import SyncCore
#endif

private extension AppleAgendaKind {
    var entity: EKEntityType { self == .calendar ? .event : .reminder }
}

extension AppleAgendaKind {
    var title: String { self == .calendar ? "苹果日历" : "苹果提醒事项" }
    var containerTitle: String { self == .calendar ? "日历" : "清单" }
}

struct AppleAgendaSource: Identifiable {
    let id: String
    let title: String
    let isDeviceOnly: Bool
}

private struct AppleAgendaLink: Codable {
    // nil means a create may have been interrupted; it must never be retried blindly.
    var identifier: String?
    var externalID: String?
    var applied: AppleAgendaItem?
    var reminderStart: Date?
}

private struct AppleAgendaTarget: Codable {
    var enabled: Bool
    let calendarID: String
    let sourceID: String
    let label: String
    var skipped: Set<String>
    var links: [String: AppleAgendaLink] = [:]
    /// Re-enabling after a pause only applies pending changes to records we own.
    /// Items made while disabled can still be added explicitly.
}

private enum AppleAgendaError: LocalizedError {
    case permission, sourceUnavailable, targetExists, targetUnavailable, fileRead, alreadyLinked
    var errorDescription: String? {
        switch self {
        case .permission: "请在系统设置中允许完整访问，知行才能更新已关联的项目。"
        case .sourceUnavailable: "找不到可写入的系统账户。打开苹果系统应用设置账户后再试。"
        case .targetExists: "这个账户已有名为「知行」的项目容器。请先在苹果系统应用里核对，避免换机后产生重复。"
        case .targetUnavailable: "原来的「知行」容器不可用，已暂停写入。请在苹果系统应用里核对。"
        case .fileRead: "无法读取本机的系统联动记录，已暂停写入。"
        case .alreadyLinked: "此事项已经有关联记录，请先在苹果系统应用里核对。"
        }
    }
}

@MainActor final class AppleAgendaBridge: ObservableObject {
    @Published private var targets: [AppleAgendaKind: AppleAgendaTarget] = [:]
    @Published private(set) var problems: [AppleAgendaKind: String] = [:]
    @Published private(set) var itemProblems: [String: String] = [:]
    @Published private(set) var authorizationRevision = 0
    private let store = EKEventStore()
    private let file: URL
    private let writable: Bool
    private let containerName: String

    init(directory: URL, containerName: String = "知行") {
        self.containerName = containerName
        let path = directory.appendingPathComponent("apple-agenda.json")
        file = path
        do {
            targets = try PrivateDeviceFile.read([AppleAgendaKind: AppleAgendaTarget].self, at: path) ?? [:]
            writable = true
        } catch {
            writable = false
            problems = Dictionary(uniqueKeysWithValues: AppleAgendaKind.allCases.map { ($0, AppleAgendaError.fileRead.localizedDescription) })
        }
    }

    func hasAccess(_ kind: AppleAgendaKind) -> Bool { EKEventStore.authorizationStatus(for: kind.entity) == .fullAccess }
    func canAsk(_ kind: AppleAgendaKind) -> Bool {
        let status = EKEventStore.authorizationStatus(for: kind.entity)
        return status == .notDetermined || (kind == .calendar && status == .writeOnly)
    }
    func authorize(_ kind: AppleAgendaKind) async throws {
        defer { authorizationRevision &+= 1 }
        if hasAccess(kind) { return }
        guard canAsk(kind) else { throw AppleAgendaError.permission }
        let granted: Bool
        switch kind {
        case .calendar: granted = try await store.requestFullAccessToEvents()
        case .reminders: granted = try await store.requestFullAccessToReminders()
        }
        guard granted else { throw AppleAgendaError.permission }
    }
    func sources(_ kind: AppleAgendaKind) -> [AppleAgendaSource] {
        guard hasAccess(kind) else { return [] }
        let writableSources = Set(store.calendars(for: kind.entity).filter(\.allowsContentModifications).map { $0.source.sourceIdentifier })
        return store.sources.compactMap { source in
            let local = source.sourceType == .local
            guard local || (source.sourceType == .calDAV && writableSources.contains(source.sourceIdentifier)) else { return nil }
            return AppleAgendaSource(id: source.sourceIdentifier,
                                     title: local ? "本机（仅此设备）" : source.title, isDeviceOnly: local)
        }.sorted { ($0.isDeviceOnly ? 0 : 1, $0.title, $0.id) < ($1.isDeviceOnly ? 0 : 1, $1.title, $1.id) }
    }
    func isEnabled(_ kind: AppleAgendaKind) -> Bool { targets[kind]?.enabled == true }
    func destination(_ kind: AppleAgendaKind) -> String? { targets[kind]?.label }
    func wasAdded(_ item: Item) -> Bool { targets[item.kind == .event ? .calendar : .reminders]?.links[item.id]?.identifier != nil }
    func needsExplicitAdd(_ item: Item) -> Bool {
        let kind: AppleAgendaKind = item.kind == .event ? .calendar : .reminders
        return isEnabled(kind) && targets[kind]?.skipped.contains(item.id) == true && AppleAgendaItem.eligibleForFirstExport(item, now: .now)
    }

    func enable(_ kind: AppleAgendaKind, sourceID: String?, items: [Item], selected: Set<String>) throws {
        guard writable else { throw AppleAgendaError.fileRead }
        guard hasAccess(kind) else { throw AppleAgendaError.permission }
        let existingIDs = Set(items.filter { ($0.kind == .event) == (kind == .calendar) }.map(\.id))
        if var target = targets[kind] {
            guard calendar(for: target) != nil else { throw AppleAgendaError.targetUnavailable }
            target.enabled = true
            target.skipped.formUnion(existingIDs.subtracting(target.links.keys))
            target.skipped.subtract(selected)
            try write(target, for: kind)
        } else {
            guard let choice = sources(kind).first(where: { $0.id == sourceID }),
                  let source = store.sources.first(where: { $0.sourceIdentifier == choice.id }) else { throw AppleAgendaError.sourceUnavailable }
            // Never adopt a preexisting calendar by name. It may belong to another writer.
            guard !store.calendars(for: kind.entity).contains(where: { $0.source.sourceIdentifier == source.sourceIdentifier && $0.title == containerName }) else {
                throw AppleAgendaError.targetExists
            }
            let calendar = EKCalendar(for: kind.entity, eventStore: store)
            calendar.source = source
            calendar.title = containerName
            try store.saveCalendar(calendar, commit: true)
            try write(.init(enabled: true, calendarID: calendar.calendarIdentifier, sourceID: source.sourceIdentifier,
                            label: choice.title, skipped: existingIDs.subtracting(selected)), for: kind)
        }
        reconcile(items)
    }

    func disable(_ kind: AppleAgendaKind) throws {
        guard var target = targets[kind] else { return }
        target.enabled = false
        try write(target, for: kind)
        problems.removeValue(forKey: kind)
    }

    func include(_ item: Item, items: [Item]) throws {
        let kind: AppleAgendaKind = item.kind == .event ? .calendar : .reminders
        guard var target = targets[kind], target.enabled, hasAccess(kind), calendar(for: target) != nil else { throw AppleAgendaError.targetUnavailable }
        guard target.links[item.id] == nil else { throw AppleAgendaError.alreadyLinked }
        target.skipped.remove(item.id)
        try write(target, for: kind)
        reconcile(items)
    }

    func reconcile(_ items: [Item]) {
        guard writable else { return }
        if targets.values.contains(where: \.enabled) { store.reset() }
        authorizationRevision &+= 1
        var issues: [AppleAgendaKind: String] = [:]
        var flags: [String: String] = [:]
        for kind in AppleAgendaKind.allCases {
            guard var target = targets[kind], target.enabled else { continue }
            guard hasAccess(kind) else { issues[kind] = AppleAgendaError.permission.localizedDescription; continue }
            guard let calendar = calendar(for: target) else { issues[kind] = AppleAgendaError.targetUnavailable.localizedDescription; continue }
            for item in items where (item.kind == .event) == (kind == .calendar) {
                guard !target.skipped.contains(item.id) else { continue }
                do {
                    if let problem = try reconcile(item, kind: kind, target: &target, calendar: calendar) { flags[item.id] = problem }
                } catch { flags[item.id] = "未能完成系统写入。请在「\(kind.title)」里核对。" }
            }
            let count = items.filter { ($0.kind == .event) == (kind == .calendar) && flags[$0.id] != nil }.count
            if count > 0 { issues[kind] = "有 \(count) 条事项的系统记录需要核对。" }
        }
        problems = issues
        itemProblems = flags
    }

    private func reconcile(_ item: Item, kind: AppleAgendaKind, target: inout AppleAgendaTarget, calendar: EKCalendar) throws -> String? {
        let link = target.links[item.id]
        if link == nil && !AppleAgendaItem.eligibleForFirstExport(item, now: .now) { return nil }
        let projection = AppleAgendaItem.project(item)
        let marker = URL(string: "zhixing-item://phone/\(item.id)")
        let existing = link.flatMap { find($0, calendar: calendar, marker: marker) }
        let actual = existing.flatMap { value($0, kind: kind) }
        let extrasUnchanged = existing.map { unchanged($0, calendar: calendar, marker: marker, link: link) } ?? false
        switch AgendaDecision.next(wasTracked: link != nil, expected: link?.applied, actual: actual, desired: projection, extrasUnchanged: extrasUnchanged) {
        case .leave: return nil
        case .review:
            if link?.identifier == nil { return "系统写入结果未确认。请到「\(kind.title)」核对，知行不会重复创建。" }
            return "系统记录已被修改或找不到，知行暂停更新这条记录。"
        case .remove:
            guard let existing else { return nil }
            if let event = existing as? EKEvent { try store.remove(event, span: .thisEvent, commit: true) }
            else if let reminder = existing as? EKReminder { try store.remove(reminder, commit: true) }
            target.links.removeValue(forKey: item.id)
            try write(target, for: kind)
        case .create, .update:
            guard let projection, let marker else { return nil }
            let record: EKCalendarItem
            if let existing { record = existing }
            else {
                target.links[item.id] = .init()
                try write(target, for: kind)
                let newRecord: EKCalendarItem = kind == .calendar ? EKEvent(eventStore: store) : EKReminder(eventStore: store)
                newRecord.calendar = calendar
                newRecord.url = marker
                record = newRecord
            }
            record.title = projection.title
            if let event = record as? EKEvent {
                event.startDate = projection.start; event.endDate = projection.end
                event.location = projection.location
                try store.save(event, span: .thisEvent, commit: true)
            } else if let reminder = record as? EKReminder {
                reminder.dueDateComponents = projection.due.map { utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .timeZone, .calendar], from: $0) }
                if reminder.isCompleted != projection.completed { reminder.isCompleted = projection.completed }
                try store.save(reminder, commit: true)
            }
            let identifier = record.calendarItemIdentifier
            let persisted = store.calendarItem(withIdentifier: identifier) ?? record
            target.links[item.id] = .init(identifier: identifier,
                                         externalID: persisted.calendarItemExternalIdentifier,
                                         applied: value(persisted, kind: kind),
                                         reminderStart: date((persisted as? EKReminder)?.startDateComponents))
            try write(target, for: kind)
        }
        return nil
    }

    private func calendar(for target: AppleAgendaTarget) -> EKCalendar? {
        guard let calendar = store.calendar(withIdentifier: target.calendarID), calendar.allowsContentModifications,
              calendar.source.sourceIdentifier == target.sourceID else { return nil }
        return calendar
    }
    private func find(_ link: AppleAgendaLink, calendar: EKCalendar, marker: URL?) -> EKCalendarItem? {
        guard let id = link.identifier, let marker else { return nil }
        if let item = store.calendarItem(withIdentifier: id) { return item }
        guard let external = link.externalID else { return nil }
        let matches = store.calendarItems(withExternalIdentifier: external).filter {
            $0.calendar.calendarIdentifier == calendar.calendarIdentifier && $0.url == marker
        }
        return matches.count == 1 ? matches.first : nil
    }
    private func unchanged(_ item: EKCalendarItem, calendar: EKCalendar, marker: URL?, link: AppleAgendaLink?) -> Bool {
        guard let marker, item.url == marker, item.calendar.calendarIdentifier == calendar.calendarIdentifier,
              !item.hasRecurrenceRules, !item.hasAttendees, !item.hasAlarms, item.notes?.isEmpty != false else { return false }
        if let event = item as? EKEvent { return !event.isAllDay }
        if let reminder = item as? EKReminder {
            let start = date(reminder.startDateComponents)
            // EventKit can synthesize a start equal to the deadline when only a due date is supplied.
            return reminder.location?.isEmpty != false && (start == link?.reminderStart || (link?.reminderStart == nil && start == date(reminder.dueDateComponents)))
        }
        return false
    }
    private func value(_ item: EKCalendarItem, kind: AppleAgendaKind) -> AppleAgendaItem? {
        let title = item.title ?? ""
        if let event = item as? EKEvent, kind == .calendar {
            let location = event.location.flatMap { $0.isEmpty ? nil : $0 }
            return .init(kind: kind, title: title, start: event.startDate, end: event.endDate, location: location)
        }
        if let reminder = item as? EKReminder, kind == .reminders {
            let due = date(reminder.dueDateComponents)
            return .init(kind: kind, title: title, due: due, completed: reminder.isCompleted)
        }
        return nil
    }
    private func date(_ components: DateComponents?) -> Date? {
        components.flatMap { ($0.calendar ?? utcCalendar).date(from: $0) }
    }
    private var utcCalendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return value
    }
    private func write(_ target: AppleAgendaTarget, for kind: AppleAgendaKind) throws {
        guard writable else { throw AppleAgendaError.fileRead }
        var next = targets; next[kind] = target
        try PrivateDeviceFile.write(next, at: file)
        targets = next
    }
}
#endif
