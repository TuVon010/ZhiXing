import EventKit
import UserNotifications
#if canImport(AlarmKit)
import AlarmKit
#endif
import XCTest
@testable import ZhiXing

@MainActor final class AppleAgendaTests: XCTestCase {
    func testCalendarOwnershipAndUpdatesInEventKit() throws {
        try requirePermissions(.event)
        let (path, name) = try fixture()
        let reader = EKEventStore()
        defer { clean(reader, name: name, type: .event, path: path) }
        let bridge = AppleAgendaBridge(directory: path, containerName: name)
        let target = try XCTUnwrap(bridge.sources(.calendar).first(where: \.isDeviceOnly))
        let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60 + 5 * 3600)
        var selected = Item(kind: .event, title: "Selected Event", status: .open)
        selected.startsAt = start; selected.endsAt = start.addingTimeInterval(1800); selected.location = "Hall A"
        var existingOnly = Item(kind: .event, title: "Not Exported", status: .open)
        existingOnly.startsAt = start.addingTimeInterval(3600)
        try bridge.enable(.calendar, sourceID: target.id, items: [selected, existingOnly], selected: [selected.id])
        let initial = try XCTUnwrap(events(reader, name: name).first)
        XCTAssertEqual(initial.title, "Selected Event")
        let originalID = initial.calendarItemIdentifier
        XCTAssertEqual(initial.location, "Hall A")
        XCTAssertTrue(bridge.needsExplicitAdd(existingOnly))
        let restarted = AppleAgendaBridge(directory: path, containerName: name)
        selected.startsAt = start.addingTimeInterval(7200); selected.endsAt = start.addingTimeInterval(9000)
        restarted.reconcile([selected, existingOnly])
        var records = try events(reader, name: name)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].calendarItemIdentifier, originalID)
        XCTAssertEqual(records[0].startDate, selected.startsAt)

        // Real external edit on a different EventKit store instance.
        records[0].notes = "Keep my note"
        try reader.save(records[0], span: .thisEvent, commit: true)
        selected.location = "Hall B"
        restarted.reconcile([selected, existingOnly])
        records = try events(reader, name: name)
        XCTAssertEqual(records[0].location, "Hall A")
        XCTAssertEqual(records[0].notes, "Keep my note")
        XCTAssertNotNil(restarted.itemProblems[selected.id])

        // A new item without a specified end is written as a point in time.
        var next = Item(kind: .event, title: "New Event", status: .open)
        next.startsAt = start.addingTimeInterval(20 * 3600)
        restarted.reconcile([selected, existingOnly, next])
        let new = try XCTUnwrap(events(reader, name: name).first { $0.title == "New Event" })
        XCTAssertEqual(new.endDate, new.startDate)
        next.status = .cancelled
        restarted.reconcile([selected, existingOnly, next])
        XCTAssertEqual(try events(reader, name: name).map(\.title), ["Selected Event"])
    }

    func testRemindersCompleteAndPreserveUnselectedItems() async throws {
        try requirePermissions(.reminder)
        let (path, name) = try fixture()
        let reader = EKEventStore()
        defer { clean(reader, name: name, type: .reminder, path: path) }
        let bridge = AppleAgendaBridge(directory: path, containerName: name)
        let source = try XCTUnwrap(bridge.sources(.reminders).first(where: \.isDeviceOnly))
        var task = Item(kind: .todo, title: "An exported todo", status: .open)
        task.dueAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60 + 7200)
        var waiting = Item(kind: .waiting, title: "One reply to check", status: .waiting)
        waiting.dueAt = task.dueAt
        try bridge.enable(.reminders, sourceID: source.id, items: [task, waiting], selected: [task.id])
        let before = try await reminders(reader, name: name)
        XCTAssertEqual(before.count, 1)
        let id = try XCTUnwrap(before.first).calendarItemIdentifier
        XCTAssertFalse(before[0].isCompleted)
        XCTAssertEqual(before[0].dueDateComponents?.date, task.dueAt)
        task.status = .done
        let restarted = AppleAgendaBridge(directory: path, containerName: name)
        restarted.reconcile([task, waiting])
        let done = try await reminders(reader, name: name)
        XCTAssertEqual(done.count, 1)
        XCTAssertEqual(done.first?.calendarItemIdentifier, id)
        XCTAssertEqual(done.first?.isCompleted, true, "link \(restarted.itemProblems[task.id] ?? "ok"), url=\(done.first?.url?.scheme ?? "nil"), start offset=\(done.first?.startDateComponents?.date.flatMap { start in task.dueAt.map { start.timeIntervalSince($0) } } ?? -99999), alarms=\(done.first?.hasAlarms ?? false), attendees=\(done.first?.hasAttendees ?? false), repeat=\(done.first?.hasRecurrenceRules ?? false), notes=\(done.first?.notes != nil), location=\(done.first?.location != nil)")

        try restarted.disable(.reminders)
        task.status = .open
        restarted.reconcile([task, waiting])
        let paused = try await reminders(reader, name: name)
        XCTAssertEqual(paused.first?.isCompleted, true)
        try restarted.enable(.reminders, sourceID: nil, items: [task, waiting], selected: [waiting.id])
        let resumed = try await reminders(reader, name: name)
        XCTAssertEqual(resumed.count, 2)
        XCTAssertEqual(resumed.first { $0.calendarItemIdentifier == id }?.isCompleted, false)
    }

    private func requirePermissions(_ entity: EKEntityType) throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZHIXING_SYSTEM_TEST"] == "1", "Run these EventKit tests on a dedicated simulator with granted permissions.")
        XCTAssertEqual(EKEventStore.authorizationStatus(for: entity), .fullAccess, "Grant calendar and reminders permissions to app.zhixing.mobile on the test simulator.")
    }
    private func fixture() throws -> (URL, String) {
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory, "ZhiXing QA \(id)")
    }
    private func clean(_ store: EKEventStore, name: String, type: EKEntityType, path: URL) {
        store.reset()
        if let owned = store.calendars(for: type).first(where: { $0.title == name }) { try? store.removeCalendar(owned, commit: true) }
        try? FileManager.default.removeItem(at: path)
    }
    private func events(_ store: EKEventStore, name: String) throws -> [EKEvent] {
        store.reset()
        let calendar = try XCTUnwrap(store.calendars(for: .event).first { $0.title == name })
        return store.events(matching: store.predicateForEvents(withStart: .now.addingTimeInterval(-3600), end: .now.addingTimeInterval(3 * 86400), calendars: [calendar]))
    }
    private func reminders(_ store: EKEventStore, name: String) async throws -> [EKReminder] {
        store.reset()
        let list = try XCTUnwrap(store.calendars(for: .reminder).first { $0.title == name })
        let filter = store.predicateForReminders(in: [list])
        return await withCheckedContinuation { continuation in
            _ = store.fetchReminders(matching: filter) { continuation.resume(returning: $0 ?? []) }
        }
    }
}

@MainActor final class ReminderSystemTests: XCTestCase {
    #if canImport(AlarmKit)
    func testAlarmKitReplacesAndCancelsTheSystemAlarm() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZHIXING_ALARM_TEST"] == "1", "Enable AlarmKit permission on a dedicated iOS 26 simulator first.")
        guard #available(iOS 26, *) else { throw XCTSkip("AlarmKit requires iOS 26.") }
        let manager = AlarmManager.shared
        XCTAssertEqual(manager.authorizationState, .authorized)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let coordinator = DeviceReminderCenter(directory: path)
        var task = Item(kind: .todo, title: "Alarm fixture", status: .open)
        task.dueAt = Date.now.addingTimeInterval(600)
        var options = ItemReminderOptions(); options.channel = .alarm
        var workspace = LocalState(workspace: WorkspaceFiles.phoneID)
        workspace.items = [task]; workspace.setReminderOptions(options, for: task.id)
        let first = try XCTUnwrap(PlannedReminder.make(task, space: "phone", options: options, now: .now))
        await coordinator.reconcile(spaces: [("phone", workspace)], cloudLinked: false)
        XCTAssertTrue(try manager.alarms.contains { $0.id == first.alarmID })
        let fallbacks = await UNUserNotificationCenter.current().pendingNotificationRequests()
        XCTAssertFalse(fallbacks.contains { $0.identifier == first.identifier })
        task.dueAt = Date.now.addingTimeInterval(1200)
        workspace.items = [task]
        let second = try XCTUnwrap(PlannedReminder.make(task, space: "phone", options: options, now: .now))
        await coordinator.reconcile(spaces: [("phone", workspace)], cloudLinked: false)
        let alarms = try manager.alarms
        XCTAssertFalse(alarms.contains { $0.id == first.alarmID })
        XCTAssertTrue(alarms.contains { $0.id == second.alarmID })
        task.status = .done; workspace.items = [task]
        await coordinator.reconcile(spaces: [("phone", workspace)], cloudLinked: false)
        XCTAssertFalse(try manager.alarms.contains { $0.id == second.alarmID })
    }
    #endif

    func testReschedulingReplacesAndCompletingRemovesThePendingRequest() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZHIXING_ALERT_TEST"] == "1", "Enable ordinary notifications on a dedicated simulator first.")
        let center = UNUserNotificationCenter.current()
        let permission = await center.notificationSettings().authorizationStatus
        XCTAssertEqual(permission, .authorized)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let coordinator = DeviceReminderCenter(directory: path)
        var task = Item(kind: .todo, title: "Reminder fixture", status: .open)
        task.dueAt = Date.now.addingTimeInterval(600)
        var workspace = LocalState(workspace: WorkspaceFiles.phoneID)
        workspace.items = [task]
        await coordinator.reconcile(spaces: [("phone", workspace)], cloudLinked: false)
        let initial = try XCTUnwrap(PlannedReminder.make(task, space: "phone", options: .init(), now: .now))
        let first = await center.pendingNotificationRequests().filter { $0.identifier == initial.identifier }
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?.content.userInfo["item"] as? String, task.id)
        XCTAssertEqual(first.first?.content.categoryIdentifier, DeviceReminderCenter.snoozeCategory)
        task.dueAt = Date.now.addingTimeInterval(1200)
        workspace.items = [task]
        await coordinator.reconcile(spaces: [("phone", workspace)], cloudLinked: false)
        let updated = try XCTUnwrap(PlannedReminder.make(task, space: "phone", options: .init(), now: .now))
        let afterMove = Set(await center.pendingNotificationRequests().map(\.identifier))
        XCTAssertFalse(afterMove.contains(initial.identifier))
        XCTAssertTrue(afterMove.contains(updated.identifier))
        task.status = .done
        workspace.items = [task]
        await coordinator.reconcile(spaces: [("phone", workspace)], cloudLinked: false)
        let afterCompletion = Set(await center.pendingNotificationRequests().map(\.identifier))
        XCTAssertFalse(afterCompletion.contains(updated.identifier))
    }
}
