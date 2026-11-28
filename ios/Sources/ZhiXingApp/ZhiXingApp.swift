import SwiftUI
import UserNotifications
#if os(iOS)
import UIKit
#endif
#if SWIFT_PACKAGE
import SyncCore
#endif

#if os(iOS)
private final class NotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            .init(identifier: DeviceReminderCenter.category, actions: [], intentIdentifiers: []),
            .init(identifier: DeviceReminderCenter.snoozeCategory,
                  actions: [.init(identifier: DeviceReminderCenter.snoozeAction, title: "15 分钟后提醒", options: [.authenticationRequired])],
                  intentIdentifiers: [])
        ])
        return true
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        let snooze = response.actionIdentifier == DeviceReminderCenter.snoozeAction
        guard snooze || response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let info = request.content.userInfo
        if let space = info["space"] as? String, let id = info["item"] as? String,
           let occurrence = info["occurrence"] as? NSNumber {
            await ReminderInbox.shared.receive(.init(destination: .init(space: space, itemID: id),
                                                    occurrence: Date(timeIntervalSince1970: occurrence.doubleValue),
                                                    identifier: request.identifier, snooze: snooze))
        } else if !snooze, request.identifier.hasPrefix("zx.phone.") {
            let legacy = request.identifier.dropFirst("zx.phone.".count).split(separator: ".", maxSplits: 1)
            guard legacy.count == 2, UUID(uuidString: String(legacy[0])) != nil else { return }
            await MainActor.run {
                ReminderInbox.shared.pending = .init(destination: .init(space: "phone", itemID: String(legacy[0])),
                                                     occurrence: .distantPast, identifier: request.identifier, snooze: false)
            }
        }
    }

}
#endif

@main struct ZhiXingApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(NotificationDelegate.self) private var notificationDelegate
    #endif
    @StateObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let model = AppModel()
        _model = StateObject(wrappedValue: model)
        #if os(iOS)
        ReminderInbox.shared.onSnooze = { [weak model] response in
            guard let model else { return false }
            return await model.receiveReminder(response)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Root().environmentObject(model)
                .task(id: scenePhase) {
                    model.setMailForeground(scenePhase == .active)
                    guard scenePhase == .active else { return }
                    await model.refreshForeground()
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        await model.pollForegroundMail()
                    }
                }
        }
    }
}

private enum Area: String, CaseIterable {
    case today = "今天", mail = "邮件", calendar = "日历", search = "检索", settings = "设置"
    var icon: String {
        switch self {
        case .today: "house"; case .mail: "envelope"; case .calendar: "calendar"
        case .search: "magnifyingglass"; case .settings: "gearshape"
        }
    }
}

private struct Root: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var area: Area = .today
    #if os(iOS)
    @ObservedObject private var reminderInbox = ReminderInbox.shared
    #endif
    var body: some View {
        NavigationStack {
            Group {
                switch area {
                case .today: TodayView(openSearch: { area = .search }, openSettings: { area = .settings })
                case .mail: MailView(openSettings: { area = .settings })
                case .calendar: CalendarView()
                case .search: SearchView(openSettings: { area = .settings })
                case .settings: SettingsView()
                }
            }
        }.id("\(model.isCloud)-\(area)")
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 4) {
                    ForEach(Area.allCases, id: \.self) { tab in
                        Button { area = tab } label: {
                            VStack(spacing: 3) {
                                Image(systemName: tab.icon).font(.system(size: 17))
                                Text(tab.rawValue).font(.caption2)
                            }.frame(maxWidth: .infinity, minHeight: 46)
                                .foregroundStyle(area == tab ? Color.accentColor : Color.secondary)
                                .background(area == tab ? Color.accentColor.opacity(0.12) : .clear, in: Capsule())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(area == tab ? .isSelected : [])
                            .accessibilityIdentifier("tab.\(tab.icon)")
                    }
                }.padding(4)
                    .background {
                        if reduceTransparency { Capsule().fill(Color.secondary.opacity(0.18)).background(.background, in: Capsule()) }
                        else { Capsule().fill(.regularMaterial) }
                    }
                    .overlay { Capsule().strokeBorder(.primary.opacity(0.08)) }
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
                    .padding(.horizontal, 14).padding(.bottom, 6)
            }
            #if os(iOS)
            .task(id: reminderInbox.pending) { await handleReminder() }
            .onChange(of: model.busy) { _, busy in if !busy { Task { await handleReminder() } } }
            .sheet(item: $model.openedReminder) { item in
                NavigationStack {
                    ItemDetail(id: item.id, fallback: item)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { model.openedReminder = nil } } }
                }
            }
            #endif

    }
    #if os(iOS)
    private func handleReminder() async {
        if let response = reminderInbox.pending, await model.receiveReminder(response), reminderInbox.pending == response {
            reminderInbox.pending = nil
        }
    }
    #endif

}

struct SyncStatus: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        if let message = model.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        if model.busy { ProgressView(model.isCloud ? "正在更新" : "正在连接").font(.footnote) }
        if !model.state.pending.isEmpty { Text("\(model.state.pending.count) 条待同步").foregroundStyle(.orange).font(.footnote) }
        if let op = model.stopped {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.conflict == nil ? "操作未被接受" : "云端已更新，请选择保留哪份").font(.headline)
                if let item = model.conflict {
                    Text("云端：\(item.title) · \(statusTitle(item.status))")
                    if let time = item.startsAt { Text(time, format: dateAndTime) }
                }
                if let mine = op.startsAt { Text("我的修改：\(mine.formatted(dateAndTime))") }
                Button(model.conflict == nil ? "丢弃待提交操作" : "保留云端版本") { model.resolve(keepMine: false) }
                if model.canReapply { Button("应用我的修改") { model.resolve(keepMine: true) } }
            }
        }
    }
}

let dateAndTime = Date.FormatStyle.dateTime.month().day().hour().minute()
func statusTitle(_ value: ItemStatus) -> String {
    switch value { case .open: "待处理"; case .done: "已完成"; case .waiting: "等待中"; case .review: "待核实"; case .received: "已收到"; case .cancelled: "已取消" }
}
func priorityLabel(_ value: MailPriority?) -> String {
    switch value { case .high: "高优先级"; case .normal: "普通优先级"; case .low: "低优先级"; case nil: "暂无感知结果" }
}
