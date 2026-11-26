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
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
#endif

@main struct ZhiXingApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(NotificationDelegate.self) private var notificationDelegate
    #endif
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            Root().environmentObject(model)
                .task { await model.refresh() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await model.refresh() } }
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
            }.navigationDestination(for: Item.self) { item in ItemDetail(id: item.id, fallback: item) }
                .navigationDestination(for: Clip.self) { clip in ClipDetail(clip: clip) }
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
    }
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
