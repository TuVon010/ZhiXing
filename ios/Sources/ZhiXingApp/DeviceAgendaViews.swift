#if os(iOS)
import SwiftUI
import UIKit
#if SWIFT_PACKAGE
import SyncCore
#endif

struct DeviceAgendaSettings: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @ObservedObject var reminders: DeviceReminderCenter
    @ObservedObject var agenda: AppleAgendaBridge
    @State private var setup: AppleAgendaKind?
    @State private var pause: AppleAgendaKind?
    @State private var showPause = false
    @State private var issue: String?

    var body: some View {
        Form {
            Section("知行通知") {
                switch reminders.authorization {
                case .denied:
                    LabeledContent("普通通知", value: "未允许")
                    Button("打开系统设置", action: openSettings)
                case .notDetermined:
                    Button("开启普通通知") { Task {
                        do { try await model.enableReminders(); issue = nil }
                        catch { issue = error.localizedDescription }
                    } }.accessibilityIdentifier("device.notifications.enable")
                default: LabeledContent("普通通知", value: "已允许")
                }
                Text("在事项详情可调整日程的提前量或关闭提醒。点通知可回到对应事项；待办和跟进可选「15 分钟后提醒」。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let issue = reminders.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("苹果系统联动") {
                ForEach(AppleAgendaKind.allCases, id: \.self) { kind in
                    if agenda.isEnabled(kind) {
                        LabeledContent(kind.title, value: "已开启")
                        Text("\(agenda.destination(kind) ?? "系统账户") / 知行").font(.footnote).foregroundStyle(.secondary)
                        Button("暂停\(kind.title)联动") { pause = kind; showPause = true }
                    } else {
                        Button("开启\(kind.title)联动") { setup = kind }
                            .accessibilityIdentifier("device.agenda.\(kind.rawValue).enable")
                    }
                    if let note = agenda.problems[kind] { Text(note).font(.footnote).foregroundStyle(.secondary) }
                    if !agenda.hasAccess(kind) && !agenda.canAsk(kind) {
                        Button("检查\(kind.title)权限", action: openSettings)
                    }
                }
                Text("知行只维护专用日历或清单中的关联记录。在苹果系统应用里的手动修改会保留，知行会提示核对。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.disabled(model.isCloud)
            if model.isCloud { Text("切换到本机空间后可以设置苹果系统联动。") }
            Section("系统闹钟") {
                Text(DeviceReminderCenter.alarmAvailable ? "可在本机事项详情选择一次性系统闹钟。只有选择时才申请闹钟权限。" : "本系统可使用普通通知。系统闹钟需要 iOS 26 或更新版本。")
                    .font(.footnote).foregroundStyle(.secondary)
                if DeviceReminderCenter.alarmAvailable { Button("查看系统权限", action: openSettings) }
            }
            if let issue { Text(issue).foregroundStyle(.red) }
        }.navigationTitle("通知与系统联动").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: Binding(get: { setup != nil }, set: { if !$0 { setup = nil } })) {
                if let setup { AppleAgendaSetup(kind: setup, agenda: agenda) }
            }
            .confirmationDialog("暂停系统联动？", isPresented: $showPause, titleVisibility: .visible, presenting: pause) { kind in
                Button("暂停更新", role: .destructive) {
                    do { try agenda.disable(kind); issue = nil }
                    catch { issue = error.localizedDescription }
                }
            } message: { _ in Text("苹果系统应用里已有的日程或待办会保留。暂停期间的新增事项可以在重新开启时挑选。") }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

private struct AppleAgendaSetup: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let kind: AppleAgendaKind
    @ObservedObject var agenda: AppleAgendaBridge
    @State private var sourceID = ""
    @State private var selected: Set<String> = []
    @State private var authorizing = false
    @State private var issue: String?

    private var candidates: [Item] {
        model.visible.filter { item in
            (item.kind == .event) == (kind == .calendar) && !agenda.wasAdded(item) && AppleAgendaItem.eligibleForFirstExport(item, now: .now)
        }.sorted { ($0.startsAt ?? $0.dueAt ?? .distantFuture, $0.id) < ($1.startsAt ?? $1.dueAt ?? .distantFuture, $1.id) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("访问权限") {
                    Text("需要完整访问来查找并更新知行自己创建的条目。不会导入你的私人日历或清单。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if agenda.hasAccess(kind) { Label("已获得权限", systemImage: "checkmark.shield") }
                    else if agenda.canAsk(kind) { Button("允许访问", action: authorize).disabled(authorizing) }
                    else {
                        Button("打开系统设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                }
                if agenda.hasAccess(kind) {
                    Section("存放位置") {
                        if let label = agenda.destination(kind) { LabeledContent("系统账户", value: label) }
                        else {
                            let sources = agenda.sources(kind)
                            if sources.isEmpty { Text("这个系统暂时没有可写入的账户。") }
                            else {
                                Picker("存放账户", selection: $sourceID) {
                                    ForEach(sources) { Text($0.title).tag($0.id) }
                                }
                                if sources.first(where: { $0.id == sourceID })?.isDeviceOnly == false {
                                    Text("该账户可能由苹果在设备间同步。建议只在一台 iPhone 上为同一个账户开启知行联动。")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                        LabeledContent(kind.containerTitle, value: "知行")
                    }
                    Section("写入范围") {
                        if !candidates.isEmpty {
                            NavigationLink {
                                List(candidates) { item in
                                    Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { active in
                                        if active { selected.insert(item.id) } else { selected.remove(item.id) }
                                    })) {
                                        VStack(alignment: .leading) {
                                            Text(item.title)
                                            if let date = item.startsAt ?? item.dueAt { Text(date, format: dateAndTime).font(.footnote).foregroundStyle(.secondary) }
                                        }
                                    }
                                }.navigationTitle("挑选已有事项")
                            } label: { LabeledContent("挑选已有事项", value: "\(selected.intersection(candidates.map(\.id)).count) 条") }
                        }
                        Text("默认只自动写入开启后新建的事项。你可以在这里挑选已有事项，或稍后在单条事项详情中添加。只写入标题、时间和状态，日程可带地点。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }.navigationTitle(kind.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("开启", action: enable).disabled(!agenda.hasAccess(kind) || (sourceID.isEmpty && agenda.destination(kind) == nil))
                            .accessibilityIdentifier("device.agenda.confirm")
                    }
                }
                .onAppear(perform: selectDefault)
                .onChange(of: agenda.authorizationRevision) { _, _ in selectDefault() }
        }
    }

    private func selectDefault() {
        if sourceID.isEmpty { sourceID = agenda.sources(kind).first?.id ?? "" }
    }
    private func authorize() {
        authorizing = true
        Task {
            defer { authorizing = false }
            do { try await agenda.authorize(kind); selectDefault(); issue = nil }
            catch { issue = error.localizedDescription }
        }
    }
    private func enable() {
        do {
            guard !model.isCloud else { throw PhoneWorkspaceError.wrongWorkspace }
            try agenda.enable(kind, sourceID: sourceID, items: model.state.visibleItems, selected: selected.intersection(candidates.map(\.id)))
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

struct DeviceItemSettings: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var reminders: DeviceReminderCenter
    @ObservedObject var agenda: AppleAgendaBridge
    let item: Item
    let openEditor: () -> Void
    @State private var reminderIssue: String?
    @State private var issue: String?

    var body: some View {
        if PlannedReminder.occurrence(for: item) != nil {
            Section("提醒") {
                Button(action: openEditor) { LabeledContent("提醒方式", value: reminderLabel) }
                    .accessibilityIdentifier("item.reminder.edit")
                if let snooze = model.state.reminderOptions(item.id).snooze, snooze.occurrence == PlannedReminder.occurrence(for: item), snooze.until > .now {
                    LabeledContent("已延后到") { Text(snooze.until, format: dateAndTime) }
                }
                if let occurrence = PlannedReminder.occurrence(for: item), occurrence <= .now, item.kind != .event,
                   model.state.reminderOptions(item.id).channel == .notification,
                   [.authorized, .provisional, .ephemeral].contains(reminders.authorization) {
                    Button("15 分钟后提醒") { Task {
                        do { try await model.snoozeLocalItem(item); reminderIssue = nil }
                        catch { reminderIssue = error.localizedDescription }
                    } }
                }
                if let issue = reminderIssue ?? reminders.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        let kind: AppleAgendaKind = item.kind == .event ? .calendar : .reminders
        if agenda.isEnabled(kind) {
            Section(kind.title) {
                if let note = agenda.itemProblems[item.id] { Text(note).foregroundStyle(.secondary) }
                else if agenda.wasAdded(item) { Label("已关联到「知行」\(kind.containerTitle)", systemImage: "checkmark.circle") }
                else if agenda.needsExplicitAdd(item) {
                    Button("写入知行\(kind.containerTitle)") {
                        do { try agenda.include(item, items: model.state.visibleItems); issue = nil }
                        catch { issue = error.localizedDescription }
                    }
                }
                if let issue = issue ?? agenda.problems[kind] { Text(issue).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }

    private var reminderLabel: String {
        let options = model.state.reminderOptions(item.id)
        switch options.channel {
        case .off: return "关闭"
        case .alarm:
            if reminders.scheduledAlarms.contains(.init(space: model.reminderSpace, itemID: item.id)) { return "系统闹钟" }
            return "系统闹钟（未排定）"
        case .notification:
            if ![.authorized, .provisional, .ephemeral].contains(reminders.authorization) { return "普通通知（未授权）" }
            return item.kind == .event ? options.lead.title : "普通通知"
        }
    }
}

struct ItemReminderEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: Item
    @State private var options = ItemReminderOptions()
    @State private var busy = false
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    channelRow("普通通知", .notification)
                    if DeviceReminderCenter.alarmAvailable { channelRow("系统闹钟", .alarm) }
                    channelRow("关闭提醒", .off)
                    if item.kind == .event && options.channel != .off {
                        Picker("提醒时间", selection: $options.lead) {
                            ForEach(EventReminderLead.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                }.disabled(busy)
                if options.channel == .alarm {
                    Text("这是一次性闹钟。若排定失败，已获授权的普通通知会代为提醒。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }.navigationTitle("事项提醒").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(busy).accessibilityIdentifier("reminder.save") }
                }.onAppear { options = model.state.reminderOptions(item.id) }.interactiveDismissDisabled(busy)
        }
    }
    private func channelRow(_ title: String, _ channel: ReminderChannel) -> some View {
        Button { options.channel = channel } label: {
            HStack { Text(title); Spacer(); if options.channel == channel { Image(systemName: "checkmark") } }
                .foregroundStyle(.primary).contentShape(Rectangle())
        }.accessibilityAddTraits(options.channel == channel ? .isSelected : [])
            .accessibilityIdentifier("reminder.\(channel.rawValue)")
    }
    private func save() {
        busy = true; issue = nil
        Task {
            defer { busy = false }
            if options != model.state.reminderOptions(item.id) { options.snooze = nil }
            do { try await model.setReminder(item, options: options); dismiss() }
            catch { issue = error.localizedDescription }
        }
    }
}
#endif
