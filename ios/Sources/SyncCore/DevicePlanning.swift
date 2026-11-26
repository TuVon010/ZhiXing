import CryptoKit
import Foundation

public enum ReminderChannel: String, Codable {
    case notification, alarm, off
}

public enum EventReminderLead: Int, CaseIterable, Codable {
    case atStart = 0, tenMinutes = 10, thirtyMinutes = 30, oneHour = 60

    public var title: String {
        switch self {
        case .atStart: "开始时"
        case .tenMinutes: "提前 10 分钟"
        case .thirtyMinutes: "提前 30 分钟"
        case .oneHour: "提前 1 小时"
        }
    }
}

public struct ItemReminderOptions: Codable, Equatable {
    public var channel: ReminderChannel = .notification
    public var lead: EventReminderLead = .thirtyMinutes
    public var snooze: SnoozedReminder?
    public init() {}
}

public struct SnoozedReminder: Codable, Equatable {
    public let occurrence: Date
    public let until: Date
    public init(occurrence: Date, until: Date) { self.occurrence = occurrence; self.until = until }
}

public struct ReminderDestination: Hashable, Sendable {
    public let space: String
    public let itemID: String
    public init(space: String, itemID: String) { self.space = space; self.itemID = itemID }
}

public struct PlannedReminder: Equatable {
    public let destination: ReminderDestination
    public let occurrence: Date
    public let fireAt: Date
    public let channel: ReminderChannel
    public let kind: ItemKind
    public let identifier: String
    public let alarmID: UUID
    public let allowsSnooze: Bool

    public static func occurrence(for item: Item) -> Date? {
        let date = switch item.kind {
        case .event: item.status == .open ? item.startsAt : nil
        case .todo: item.status == .open ? item.dueAt : nil
        case .waiting: [.waiting, .review].contains(item.status) ? item.dueAt : nil
        }
        return date.map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970)) }
    }

    public static func make(_ item: Item, space: String, options: ItemReminderOptions, now: Date) -> PlannedReminder? {
        guard options.channel != .off, let occurrence = occurrence(for: item) else { return nil }
        let snooze = options.snooze.flatMap { item.kind != .event && $0.occurrence == occurrence ? $0.until : nil }
        let fire: Date
        if let snooze { fire = snooze }
        else if item.kind == .event {
            let early = occurrence.addingTimeInterval(-Double(options.lead.rawValue) * 60)
            fire = early > now ? early : occurrence
        } else { fire = occurrence }
        guard fire > now else { return nil }
        // Key the reminder by the intended occurrence, not the recovery time used
        // if the lead time passed while alerts were disabled.
        let parts = [space, item.id, item.kind.rawValue, options.channel.rawValue,
                     String(occurrence.timeIntervalSince1970), item.kind == .event ? String(options.lead.rawValue) : "-",
                     snooze.map { String($0.timeIntervalSince1970) } ?? "-"]
        let bytes = (try? JSONEncoder().encode(parts)) ?? Data()
        let digest = Array(SHA256.hash(data: bytes).prefix(16))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        let uuid = UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                              digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
        return PlannedReminder(destination: .init(space: space, itemID: item.id), occurrence: occurrence, fireAt: fire,
                               channel: options.channel, kind: item.kind, identifier: "zx.v2.\(hash)", alarmID: uuid,
                               allowsSnooze: item.kind != .event)
    }

    public static func snoozed(_ item: Item, occurrence: Date, options: ItemReminderOptions, now: Date) -> ItemReminderOptions? {
        guard item.kind != .event, options.channel == .notification,
              Self.occurrence(for: item) == occurrence else { return nil }
        var updated = options
        // Match the second precision of the persisted workspace.
        updated.snooze = .init(occurrence: occurrence, until: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) + 15 * 60))
        return updated
    }
}

extension LocalState {
    public func reminderOptions(_ id: String) -> ItemReminderOptions { deviceReminders?[id] ?? .init() }
    public mutating func setReminderOptions(_ options: ItemReminderOptions, for id: String) {
        if deviceReminders == nil { deviceReminders = [:] }
        if options == .init() { deviceReminders?.removeValue(forKey: id) }
        else { deviceReminders?[id] = options }
    }
}

public enum AppleAgendaKind: String, Codable, CaseIterable, Hashable {
    case calendar, reminders
}

/// Only these fields are exported. No email source, excerpt, participant, or credential is passed to EventKit.
public struct AppleAgendaItem: Equatable, Codable {
    public let kind: AppleAgendaKind
    public let title: String
    public let start: Date?
    public let end: Date?
    public let due: Date?
    public let location: String?
    public let completed: Bool

    public init(kind: AppleAgendaKind, title: String, start: Date? = nil, end: Date? = nil,
                due: Date? = nil, location: String? = nil, completed: Bool = false) {
        self.kind = kind; self.title = title; self.start = start; self.end = end
        self.due = due; self.location = location; self.completed = completed
    }

    public static func project(_ item: Item) -> AppleAgendaItem? {
        guard item.status != .cancelled else { return nil }
        if item.kind == .event {
            guard item.status == .open, let start = item.startsAt else { return nil }
            return .init(kind: .calendar, title: item.title, start: start, end: item.endsAt ?? start,
                         due: nil, location: item.location.isEmpty ? nil : item.location, completed: false)
        }
        let due = item.dueAt.map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970 / 60) * 60) }
        return .init(kind: .reminders, title: item.title, start: nil, end: nil, due: due,
                     location: nil, completed: item.status == .done || item.status == .received)
    }

    public static func eligibleForFirstExport(_ item: Item, now: Date) -> Bool {
        guard let projection = project(item), !projection.completed else { return false }
        return item.kind != .event || (projection.end ?? .distantPast) > now
    }
}

/// An interrupted insert has unknown results. An externally edited or missing item also needs review.
/// In each case, keep the system record untouched instead of creating a duplicate or overwriting user edits.
public enum AgendaDecision: Equatable {
    case create, update, remove, leave, review

    public static func next(wasTracked: Bool, expected: AppleAgendaItem?, actual: AppleAgendaItem?,
                            desired: AppleAgendaItem?, extrasUnchanged: Bool) -> AgendaDecision {
        if !wasTracked { return desired == nil || desired?.completed == true ? .leave : .create }
        guard let expected, let actual, extrasUnchanged, actual == expected else { return .review }
        guard let desired else { return .remove }
        return desired == actual ? .leave : .update
    }
}

public enum PrivateDeviceFile {
    public static func read<T: Decodable>(_ type: T.Type, at url: URL) throws -> T? {
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
    }

    public static func write<T: Encodable>(_ value: T, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        var directory = url.deletingLastPathComponent()
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        #endif
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
