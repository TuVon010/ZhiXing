#if os(iOS)
import Foundation
import SwiftUI
import UserNotifications
#if canImport(AlarmKit)
import AlarmKit
#endif
#if SWIFT_PACKAGE
import SyncCore
#endif

struct ReminderResponse: Equatable, Sendable {
    let destination: ReminderDestination
    let occurrence: Date
    let identifier: String
    let snooze: Bool
}

@MainActor final class ReminderInbox: ObservableObject {
    static let shared = ReminderInbox()
    @Published var pending: ReminderResponse?
    var onSnooze: ((ReminderResponse) async -> Bool)?

    func receive(_ response: ReminderResponse) async {
        if response.snooze, await onSnooze?(response) == true { return }
        pending = response
    }
}

enum DeviceReminderError: LocalizedError {
    case alarmUnavailable, alarmPermission, futureTimeRequired

    var errorDescription: String? {
        switch self {
        case .alarmUnavailable: "系统闹钟需要 iOS 26 或更新版本。可以使用普通通知。"
        case .alarmPermission: "系统闹钟未获授权。可以在系统设置开启，或继续使用普通通知。"
        case .futureTimeRequired: "要设闹钟，请先为事项设置一个将来的时间。"
        }
    }
}

@MainActor final class DeviceReminderCenter: ObservableObject {
    nonisolated static let category = "zx.item"
    nonisolated static let snoozeCategory = "zx.item.with-snooze"
    nonisolated static let snoozeAction = "zx.snooze15"
    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined
    @Published private(set) var issue: String?
    @Published private(set) var scheduledAlarms: Set<ReminderDestination> = []
    private let center = UNUserNotificationCenter.current()
    private let file: URL
    // Hold past submissions briefly. If an early alert has fired and been cleared,
    // entering the app must not schedule its fallback a second time.
    private var submitted: [String: Date]

    init(directory: URL) {
        file = directory.appendingPathComponent("reminder-log.json")
        submitted = (try? PrivateDeviceFile.read([String: Date].self, at: file)) ?? [:]
    }

    static var alarmAvailable: Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26, *) { return true }
        #endif
        return false
    }

    func authorizeNotifications() async throws {
        _ = try await center.requestAuthorization(options: [.alert, .sound])
        authorization = await center.notificationSettings().authorizationStatus
    }

    func authorizeAlarm() async throws {
        #if canImport(AlarmKit)
        if #available(iOS 26, *) {
            let manager = AlarmManager.shared
            let access = manager.authorizationState
            if access == .authorized { return }
            if access == .notDetermined, try await manager.requestAuthorization() == .authorized { return }
            throw DeviceReminderError.alarmPermission
        }
        #endif
        throw DeviceReminderError.alarmUnavailable
    }

    func reconcile(spaces: [(String, LocalState)], cloudLinked: Bool) async {
        let initial = submitted
        issue = nil
        let now = Date()
        submitted = submitted.filter { $0.value > now.addingTimeInterval(-7 * 24 * 3600) }
        let entries = spaces.flatMap { name, state in state.visibleItems.map { (name, state.reminderOptions($0.id), $0) } }
        let plans = entries.compactMap { name, options, item in
            PlannedReminder.make(item, space: name, options: options, now: now)
        }.sorted { ($0.fireAt, $0.identifier) < ($1.fireAt, $1.identifier) }
        let alarmIDs = Set(entries.compactMap { name, options, item -> UUID? in
            guard options.channel == .alarm else { return nil }
            return PlannedReminder.make(item, space: name, options: options, now: .distantPast)?.alarmID
        })
        var systemAlarms = Set<ReminderDestination>()
        var canReplaceAlarms = true
        #if canImport(AlarmKit)
        if #available(iOS 26, *) {
            (systemAlarms, canReplaceAlarms) = await reconcileAlarms(plans.filter { $0.channel == .alarm }, retaining: alarmIDs, now: now)
        }
        #endif
        scheduledAlarms = systemAlarms
        authorization = await center.notificationSettings().authorizationStatus
        let canNotify = [.authorized, .provisional, .ephemeral].contains(authorization)
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix("zx.") }
        let delivered = await center.deliveredNotifications().filter { $0.request.identifier.hasPrefix("zx.") }
        let deliveredIDs = Set(delivered.map(\.request.identifier))
        let activeIDs = Set(pending.map(\.identifier))
        let legacy = Set(entries.compactMap { name, options, item -> String? in
            guard options == .init(), let time = PlannedReminder.occurrence(for: item) else { return nil }
            return "zx.\(name == "phone" ? "phone" : "cloud").\(item.id).\(Int(time.timeIntervalSince1970))"
        })
        // Preserve a pending reminder created by the previous version until its next edit.
        let keptLegacy = activeIDs.intersection(legacy)
        let legacyFireDates = Dictionary(uniqueKeysWithValues: pending.compactMap { request -> (String, Date)? in
            guard keptLegacy.contains(request.identifier), let trigger = request.trigger as? UNTimeIntervalNotificationTrigger,
                  let next = trigger.nextTriggerDate() else { return nil }
            return (request.identifier, next)
        })
        let candidates = canNotify ? plans.filter { plan in
            let oldID = "zx.\(plan.destination.space == "phone" ? "phone" : "cloud").\(plan.destination.itemID).\(Int(plan.occurrence.timeIntervalSince1970))"
            if let previous = legacyFireDates[oldID] { submitted[plan.identifier] = previous }
            return !systemAlarms.contains(plan.destination) && !keptLegacy.contains(oldID) && !deliveredIDs.contains(oldID) &&
                (activeIDs.contains(plan.identifier) || (canReplaceAlarms && shouldSubmit(plan, now: now)))
        } : []
        let allowed = Array(candidates.prefix(max(0, 60 - keptLegacy.count)))
        let wanted = Set(allowed.map(\.identifier)).union(canNotify ? keptLegacy : [])
        center.removePendingNotificationRequests(withIdentifiers: Array(activeIDs.subtracting(wanted)))
        if !cloudLinked {
            center.removeDeliveredNotifications(withIdentifiers: delivered.compactMap { notification in
                let request = notification.request
                if let space = request.content.userInfo["space"] as? String { return space == "phone" ? nil : request.identifier }
                return request.identifier.hasPrefix("zx.cloud.") ? request.identifier : nil
            })
        }
        for plan in allowed where !activeIDs.contains(plan.identifier) && !deliveredIDs.contains(plan.identifier) {
            guard plan.fireAt > .now else { continue }
            let content = UNMutableNotificationContent()
            content.title = Self.title(for: plan.kind)
            content.body = "打开知行查看详情。"; content.sound = .default
            content.categoryIdentifier = plan.allowsSnooze && plan.channel == .notification ? Self.snoozeCategory : Self.category
            content.userInfo = ["space": plan.destination.space, "item": plan.destination.itemID,
                                "occurrence": plan.occurrence.timeIntervalSince1970]
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, plan.fireAt.timeIntervalSinceNow), repeats: false)
            do {
                try await center.add(.init(identifier: plan.identifier, content: content, trigger: trigger))
                submitted[plan.identifier] = plan.fireAt
            } catch { issue = "部分普通通知未能排定。请检查系统通知设置后重试。" }
        }
        if submitted != initial {
            do { try PrivateDeviceFile.write(submitted, at: file) }
            catch { issue = "提醒已处理，但无法保存本机提醒记录。" }
        }
    }

    private func shouldSubmit(_ plan: PlannedReminder, now: Date) -> Bool {
        submitted[plan.identifier].map { $0 > now } ?? true
    }

    private static func title(for kind: ItemKind) -> String {
        switch kind {
        case .event: "知行日程提醒"
        case .todo: "知行待办提醒"
        case .waiting: "知行邮件跟进提醒"
        }
    }

    #if canImport(AlarmKit)
    @available(iOS 26, *)
    private struct AlarmLabel: AlarmMetadata {}

    @available(iOS 26, *)
    private func reconcileAlarms(_ plans: [PlannedReminder], retaining desired: Set<UUID>, now: Date) async -> (Set<ReminderDestination>, Bool) {
        let manager = AlarmManager.shared
        guard manager.authorizationState == .authorized else {
            if !plans.isEmpty { issue = "系统闹钟权限未开启。可用时将改用普通通知。" }
            return ([], true)
        }
        // If the system cannot report which alarms exist, avoid scheduling a second
        // notification for an alarm that may already be on the device.
        guard let alarms = try? manager.alarms else {
            if !plans.isEmpty { issue = "暂时无法核对系统闹钟，请稍后打开知行重试。" }
            return ([], false)
        }
        var canReplace = true
        for alarm in alarms where !desired.contains(alarm.id) {
            do {
                if alarm.state == .alerting { try manager.stop(id: alarm.id) }
                else { try manager.cancel(id: alarm.id) }
            } catch {
                canReplace = false
                issue = "有系统闹钟暂时无法撤下，请在系统闹钟界面核对。"
            }
        }
        let existing = Set(alarms.map(\.id))
        var scheduled = Set<ReminderDestination>()
        for plan in plans {
            if existing.contains(plan.alarmID) { scheduled.insert(plan.destination); continue }
            guard canReplace, shouldSubmit(plan, now: now), plan.fireAt > .now else { continue }
            let title: LocalizedStringResource = switch plan.kind {
            case .event: "知行日程提醒"
            case .todo: "知行待办提醒"
            case .waiting: "知行邮件跟进提醒"
            }
            let alert: AlarmPresentation.Alert
            if #available(iOS 26.1, *) { alert = .init(title: title) }
            else { alert = .init(title: title, stopButton: .init(text: "停止", textColor: .white, systemImageName: "stop.circle")) }
            let attributes = AlarmAttributes<AlarmLabel>(presentation: .init(alert: alert), tintColor: .blue)
            do {
                _ = try await manager.schedule(id: plan.alarmID, configuration: .init(schedule: .fixed(plan.fireAt), attributes: attributes))
                submitted[plan.identifier] = plan.fireAt
                scheduled.insert(plan.destination)
            } catch { issue = "部分闹钟未能排定。可用时将改用普通通知。" }
        }
        return (scheduled, canReplace)
    }
    #endif
}
#endif
