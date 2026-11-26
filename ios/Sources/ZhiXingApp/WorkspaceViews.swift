import SwiftUI
#if SWIFT_PACKAGE
import SyncCore
#endif

struct TodayView: View {
    @EnvironmentObject private var model: AppModel
    @State private var adding = false
    let openSearch: () -> Void
    let openSettings: () -> Void
    private var tasks: [Item] {
        model.visible.filter { $0.kind == .todo && $0.status == .open && ($0.dueAt ?? .distantPast) < (Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now)) ?? .now) }
            .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }
    }
    var body: some View {
        List {
            Section {
                Label(model.isCloud ? "同步空间" : "本机空间", systemImage: model.isCloud ? "icloud" : "iphone")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button(action: openSearch) { Label("找邮件或查依据", systemImage: "magnifyingglass") }
                if model.state.mailboxes.isEmpty { Button(action: openSettings) { Label("配置邮箱", systemImage: "envelope.badge") } }
                SyncStatus()
            }
            let moves = model.visible.filter { $0.kind == .event && $0.proposedStart != nil }
            if !moves.isEmpty { Section("需要确认") { ForEach(moves) { ItemLink(item: $0) } } }
            Section("我的待办") {
                if tasks.isEmpty { Text("今天没有待办").foregroundStyle(.secondary) }
                ForEach(tasks.prefix(3)) { item in
                    HStack {
                        Button { model.enqueue(.init(.complete, for: item)) } label: { Image(systemName: "circle").padding(.vertical, 6) }
                            .buttonStyle(.borderless).disabled(model.pending(item.id)).accessibilityLabel("完成\(item.title)")
                        ItemLink(item: item)
                    }
                }
                NavigationLink("全部待办") { ItemList(kind: .todo, title: "全部待办") }
            }
            Section("等待对方") {
                NavigationLink(destination: ItemList(kind: .waiting, title: "等待对方回复")) {
                    let items = model.visible.filter { $0.kind == .waiting && [.waiting, .review].contains($0.status) }
                    let review = items.filter { $0.status == .review }.count
                    LabeledContent("等待对方回复", value: review > 0 ? "\(review) 条待核实" : "\(items.count) 条等待中")
                }
            }
            let clips = model.allClips.filter { $0.priority == .high || $0.needsReply }.sorted(by: mailOrder)
            if !clips.isEmpty { Section("重要邮件") { ForEach(clips.prefix(2)) { ClipLink(clip: $0) } } }
            Section("今日日程") {
                let events = model.visible.filter { $0.kind == .event && $0.startsAt.map { Calendar.current.isDateInToday($0) } == true }
                    .sorted { ($0.startsAt ?? .distantFuture) < ($1.startsAt ?? .distantFuture) }
                if events.isEmpty { Text("今天没有日程").foregroundStyle(.secondary) }
                ForEach(events.prefix(3)) { ItemLink(item: $0) }
            }
            if model.isCloud {
                Section("同步") {
                    if let last = model.state.lastSync { LabeledContent("上次成功同步") { Text(last, format: dateAndTime) } }
                    Button("立即同步") { Task { await model.refresh() } }.disabled(model.busy)
                }
            }
        }.navigationTitle("今天").refreshable { await model.refresh() }
            .toolbar { Button { adding = true } label: { Label("新建待办", systemImage: "plus") }.accessibilityIdentifier("today.addTodo") }
            .sheet(isPresented: $adding) { ItemEditor(kind: .todo) }
    }
}

private struct ItemList: View {
    @EnvironmentObject private var model: AppModel
    let kind: ItemKind
    let title: String
    @State private var adding = false
    var body: some View {
        List {
            if let stopped = model.stopped, model.state.pending.contains(stopped) { SyncStatus() }
            let values = model.visible.filter { $0.kind == kind }.sorted { a, b in
                if a.status == .review || b.status == .review { return a.status == .review && b.status != .review }
                return (a.dueAt ?? .distantFuture) < (b.dueAt ?? .distantFuture)
            }
            if values.isEmpty { Text("还没有记录").foregroundStyle(.secondary) }
            ForEach(values) { ItemLink(item: $0) }
        }.navigationTitle(title)
            .toolbar { Button { adding = true } label: { Label("新增", systemImage: "plus") }.disabled(kind == .waiting && model.followUpSources.isEmpty) }
            .sheet(isPresented: $adding) { ItemEditor(kind: kind) }
    }
}

private struct ItemLink: View {
    @EnvironmentObject private var model: AppModel
    let item: Item
    var body: some View {
        NavigationLink {
            ItemDetail(id: item.id, fallback: item)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                HStack {
                    Text(model.pending(item.id) ? "待同步" : statusTitle(item.status))
                    if let date = item.startsAt ?? item.dueAt { Text(date, format: dateAndTime) }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct CalendarView: View {
    @EnvironmentObject private var model: AppModel
    @State private var picked = Date()
    @State private var adding = false
    var body: some View {
        List {
            Section {
                DatePicker("查看日期", selection: $picked, displayedComponents: [.date]).datePickerStyle(.graphical)
            }
            Section(picked.formatted(.dateTime.month().day())) {
                let events = model.visible.filter { item in item.kind == .event && item.startsAt.map { Calendar.current.isDate($0, inSameDayAs: picked) } == true }
                    .sorted { ($0.startsAt ?? .distantFuture) < ($1.startsAt ?? .distantFuture) }
                if events.isEmpty { Text("当天没有日程").foregroundStyle(.secondary) }
                ForEach(events) { ItemLink(item: $0) }
            }
        }.navigationTitle("日历").refreshable { await model.refresh() }
            .toolbar {
                Button("回到今天") { picked = .now }
                Button { adding = true } label: { Label("新建日程", systemImage: "plus") }
            }.sheet(isPresented: $adding) { ItemEditor(kind: .event, initial: Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: picked) ?? picked) }
    }
}

struct ItemDetail: View {
    @EnvironmentObject private var model: AppModel
    let id: String
    let fallback: Item
    @State private var editing = false
    #if os(iOS)
    @State private var editingReminder = false
    #endif
    @State private var draft = false
    @State private var confirm = false
    @State private var cancel = false
    var item: Item { model.state.visibleItems.first { $0.id == id } ?? fallback }
    var body: some View {
        List {
            Section {
                Text(item.title).font(.headline)
                Text(model.pending(id) ? "待同步" : statusTitle(item.status)).foregroundStyle(.secondary).accessibilityIdentifier("item.status")
                if let start = item.startsAt { LabeledContent("开始") { Text(start, format: dateAndTime) } }
                if let end = item.endsAt { LabeledContent("结束") { Text(end, format: dateAndTime) } }
                if let date = item.dueAt { LabeledContent(item.kind == .waiting ? "检查日期" : "截止日期") { Text(date, format: dateAndTime) } }
                if !item.person.isEmpty { LabeledContent("等待", value: item.person) }
                if !item.location.isEmpty { LabeledContent("地点", value: item.location) }
            }
            if let source = model.clip(item.sourceId) { Section("邮件来源") { ClipLink(clip: source) } }
            else if item.sourceId != nil { Section("邮件来源") { Text("关联邮件当前不在此空间的缓存中。") } }
            if let candidate = model.clip(item.candidateId) { Section("候选回复") { ClipLink(clip: candidate) } }
            if let proposal = item.proposedStart { Section("改期建议") { Text(proposal, format: dateAndTime) } }
            #if os(iOS)
            if !model.isCloud {
                DeviceItemSettings(reminders: model.deviceReminders, agenda: model.appleAgenda, item: item) { editingReminder = true }
            }
            #endif
            Section("操作") {
                if !model.isCloud && item.kind == .todo && item.status == .open { Button("编辑待办") { editing = true }.accessibilityIdentifier("item.edit") }
                if !model.isCloud && item.kind == .waiting && [.waiting, .review].contains(item.status) { Button("编辑跟进") { editing = true }.accessibilityIdentifier("item.edit") }
                if item.kind == .todo {
                    if item.status == .open { action("标为完成", .complete) }
                    if item.status == .done { action("重新打开", .reopen) }
                }
                if item.kind == .event && item.status == .open {
                    Button(model.isCloud ? "编辑时间" : "编辑日程") { editing = true }.disabled(model.pending(id)).accessibilityIdentifier("item.edit")
                    if item.proposedStart != nil { action("确认改期", .acceptMove); action("保留旧时间", .ignoreMove) }
                }
                if item.kind == .waiting && [ItemStatus.waiting, .review].contains(item.status) {
                    Button("确认已收到") { confirm = true }.disabled(model.pending(id))
                    if item.status == .review { action("这不是我要等的", .rejectCandidate) }
                    Button("预览催办草稿") { draft = true }
                }
                if [ItemStatus.open, .waiting, .review].contains(item.status) {
                    Button("取消此事项", role: .destructive) { cancel = true }.disabled(model.pending(id))
                }
            }
            SyncStatus()
        }.navigationTitle(item.kind == .event ? "日程详情" : item.kind == .waiting ? "跟进详情" : "待办详情")
            #if os(iOS)
            .sheet(isPresented: $editingReminder) { ItemReminderEditor(item: item) }
            #endif
            .sheet(isPresented: $editing) { ItemEditor(kind: item.kind, initial: item.startsAt ?? item.dueAt ?? .now, existing: item) }
            .sheet(isPresented: $draft) {
                NavigationStack {
                    Form {
                        Text("\(item.person)你好，想确认一下「\(item.title)」的进展。方便时请在原邮件线程回复，谢谢。")
                            .textSelection(.enabled)
                        Text("可复制草稿，在自己的邮箱里核对后发送。知行没有发出邮件。").foregroundStyle(.secondary)
                    }.navigationTitle("催办草稿").toolbar { Button("关闭") { draft = false } }
                }
            }.confirmationDialog("确认已收到交付？", isPresented: $confirm, titleVisibility: .visible) {
                Button("收到并停止提醒") { model.enqueue(.init(.receive, for: item)) }
            }
            .alert("取消此事项？", isPresented: $cancel) {
                Button("暂不取消", role: .cancel) {}
                Button("确认取消", role: .destructive) { model.enqueue(.init(.cancel, for: item)) }
            } message: {
                Text(model.isCloud ? "将停止此事项的提醒。" : "将撤下此事项的提醒。若已写入苹果系统应用，仍由知行管理的那一条也会移除。")
            }
    }
    private func action(_ label: String, _ action: Action) -> some View {
        Button(label) { model.enqueue(.init(action, for: item)) }.disabled(model.pending(id))
    }
}

struct ItemEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let kind: ItemKind
    let existing: Item?
    @State private var title = ""
    @State private var place = ""
    @State private var person = ""
    @State private var date: Date
    @State private var end: Date
    @State private var hasEnd = true
    @State private var hasDeadline = false
    @State private var sourceId: String?
    @State private var issue: String?
    init(kind: ItemKind, initial: Date = .now.addingTimeInterval(3600), existing: Item? = nil, source: Clip? = nil) {
        self.kind = kind; self.existing = existing
        _date = State(initialValue: initial)
        _end = State(initialValue: existing?.endsAt ?? initial.addingTimeInterval(3600))
        _hasEnd = State(initialValue: existing == nil || existing?.endsAt != nil)
        _sourceId = State(initialValue: source?.id)
        _hasDeadline = State(initialValue: existing?.dueAt != nil)
        _title = State(initialValue: existing?.title ?? source?.subject ?? "")
        _place = State(initialValue: existing?.location ?? "")
        _person = State(initialValue: existing?.person ?? source.flatMap { MailboxConfig.mailAddress(in: $0.sender) } ?? "")
    }
    var body: some View {
        NavigationStack {
            Form {
                if existing == nil || !model.isCloud { TextField(kind == .waiting ? "等什么" : "标题", text: $title).accessibilityIdentifier("item.title") }
                if kind == .waiting {
                    if !model.isCloud || existing == nil { TextField("等待谁（建议填邮箱地址）", text: $person).autocorrectionDisabled() }
                    if existing == nil {
                        Picker("关联邮件", selection: $sourceId) {
                            Text("请选择").tag(String?.none)
                            ForEach(model.followUpSources) { clip in Text("\(model.mailboxName(clip.mailboxId)) · \(clip.subject)").tag(Optional(clip.id)) }
                        }
                    }
                    DatePicker("检查时间", selection: $date)
                    Text(model.isCloud ? "检查时间只提醒自己。请关联已共享的邮件。" : "填对方邮箱后，同一线程中的后续来信可标为待核实。请自行确认收到。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if kind == .event {
                    DatePicker("开始", selection: $date)
                        .onChange(of: date) { old, new in end = new.addingTimeInterval(max(60, end.timeIntervalSince(old))) }
                    Toggle("设置结束时间", isOn: $hasEnd)
                    if hasEnd { DatePicker("结束", selection: $end) }
                    if !model.isCloud || existing == nil { TextField("地点（选填）", text: $place) }
                } else {
                    Toggle("设置截止时间", isOn: $hasDeadline).accessibilityIdentifier("item.deadline.toggle")
                    if hasDeadline { DatePicker("截止时间", selection: $date).accessibilityIdentifier("item.deadline.date") }
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }.navigationTitle(existing != nil ? (model.isCloud ? "编辑时间" : "编辑事项") : kind == .waiting ? "登记等待" : kind == .todo ? "新建待办" : "新建日程")
                .toolbar { Button("取消") { dismiss() }; Button("保存", action: save).disabled(!valid).accessibilityIdentifier("item.save") }
        }
    }
    private var clean: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        let validTitle = (model.isCloud && existing != nil) || (!clean.isEmpty && clean.count <= 240)
        let validPerson = kind != .waiting || ((existing != nil || sourceId != nil) && !person.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && person.count <= 180)
        return validTitle && validPerson && (kind != .event || !hasEnd || end > date) && place.count <= 240
    }
    private func save() {
        do {
            if let existing, model.isCloud {
                try model.perform(.init(.reschedule, for: existing, start: date, end: hasEnd ? end : nil))
            } else {
                var item = existing ?? Item(kind: kind, title: clean, status: kind == .waiting ? .waiting : .open)
                item.title = clean
                if kind == .event { item.startsAt = date; item.endsAt = hasEnd ? end : nil; item.location = place }
                if kind == .todo { item.dueAt = hasDeadline ? date : nil }
                if kind == .waiting { item.person = person.trimmingCharacters(in: .whitespacesAndNewlines); item.dueAt = date }
                if existing != nil { try model.editLocalItem(item) }
                else {
                    if let clip = model.clip(sourceId) {
                        item.sourceId = clip.id; item.threadId = clip.threadId; item.mailboxId = clip.mailboxId
                    }
                    try model.perform(.init(.create, for: item))
                }
            }
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

func mailOrder(_ a: Clip, _ b: Clip) -> Bool {
    if a.score != b.score { return a.score > b.score }
    if a.receivedAt != b.receivedAt { return a.receivedAt > b.receivedAt }
    return a.id < b.id
}
