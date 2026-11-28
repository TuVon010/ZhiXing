import SwiftUI
#if SWIFT_PACKAGE
import SyncCore
#endif

struct MailView: View {
    @EnvironmentObject private var model: AppModel
    let openSettings: () -> Void
    private enum Sort: String, CaseIterable { case smart = "优先级排序", latest = "最新优先", oldest = "最早优先" }
    @State private var sort: Sort = .smart
    @State private var actionOnly = false
    @State private var mailbox = ""
    private var values: [Clip] {
        model.allClips.filter { clip in
            (mailbox.isEmpty || mailbox == clip.mailboxId) && (!actionOnly || clip.needsReply || clip.priority == .high)
        }.sorted { a, b in
            if sort == .smart { return mailOrder(a, b) }
            if a.receivedAt == b.receivedAt { return a.id < b.id }
            return sort == .latest ? a.receivedAt > b.receivedAt : a.receivedAt < b.receivedAt
        }
    }
    var body: some View {
        List {
            Section {
                if model.state.mailboxes.count > 1 {
                    Picker("邮箱", selection: $mailbox) {
                        Text("全部邮箱").tag("")
                        ForEach(model.state.mailboxes) { config in Text(config.address).tag(config.id ?? "") }
                    }
                }
                Picker("排序方式", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Toggle("只看需要行动", isOn: $actionOnly)
                SyncStatus()
                if model.hasPendingMailImport {
                    Label("历史邮件正在分批导入", systemImage: "clock.arrow.circlepath")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !model.isCloud && !model.analyzingMailIDs.isEmpty {
                    ProgressView("正在感知邮件").font(.footnote)
                }
            }
            Section("邮件列表") {
                if values.isEmpty {
                    if model.state.mailboxes.isEmpty {
                        Button(action: openSettings) { Label("添加邮箱以开始收信", systemImage: "envelope.badge") }
                    } else { Text(actionOnly ? "没有符合条件的邮件。" : "暂时没有缓存。请在邮箱设置验证授权后收信。").foregroundStyle(.secondary) }
                }
                ForEach(values) { ClipLink(clip: $0) }
            }
        }.navigationTitle("邮件")
            .refreshable { await reload() }
            .toolbar {
                Button { Task { await reload() } } label: { Label("收取邮件", systemImage: "arrow.clockwise") }
                    .disabled(model.busy || (!model.hasConnectedMailbox && !model.isCloud))
            }
    }
    private func reload() async {
        if model.hasConnectedMailbox { await model.fetchConnectedMail() }
        else if model.isCloud { await model.refresh() }
    }
}

struct ClipLink: View {
    let clip: Clip
    var body: some View {
        NavigationLink {
            ClipDetail(clip: clip)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                if !clip.sender.isEmpty { Text(clip.sender).font(.subheadline).bold().lineLimit(1) }
                Text(clip.subject).lineLimit(2)
                HStack(spacing: 6) {
                    Text(priorityLabel(clip.priority)).foregroundStyle(clip.priority == .high ? Color.orange : Color.secondary)
                    if clip.needsReply { Text("待回复") }
                    if !clip.read { Text("邮箱未读").foregroundStyle(Color.accentColor) }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ClipDetail: View {
    @EnvironmentObject private var model: AppModel
    let initial: Clip
    init(clip: Clip) { self.initial = clip }
    @State private var addItem = false
    @State private var relatedKind = ItemKind.waiting
    @State private var confirmAnalysis = false
    @State private var analyzing = false
    @State private var proposal: MailAssessment?
    @State private var issue: String?
    var body: some View {
        Group {
            if let clip = model.clip(initial.id) {
                List {
                    Section {
                        Text(clip.subject).font(.headline)
                        Text(clip.sender).textSelection(.enabled)
                        if clip.receivedAt != .distantPast { Text(clip.receivedAt, format: dateAndTime) }
                    }
                    Section(model.isDownloaded(clip) ? "本机正文摘录" : "共享摘录") {
                        Text(clip.excerpt.isEmpty ? "仅有邮件头，暂无可读的正文摘录。" : clip.excerpt).textSelection(.enabled)
                    }
                    Section("邮件感知") {
                        if model.isDownloaded(clip) {
                            Picker("优先级", selection: Binding(get: { clip.priority }, set: { value in
                                change(clip, to: value, needsReply: clip.needsReply)
                            })) {
                                Text("未标记").tag(MailPriority?.none).disabled(true)
                                ForEach(MailPriority.allCases, id: \.self) { Text(priorityLabel($0)).tag(Optional($0)) }
                            }
                            Toggle("需要回复", isOn: Binding(get: { clip.needsReply }, set: { value in
                                change(clip, to: clip.priority ?? .normal, needsReply: value)
                            }))
                        } else { LabeledContent("优先级", value: priorityLabel(clip.priority)) }
                        if !clip.category.isEmpty { LabeledContent("分类", value: clip.category) }
                        if let summary = clip.summary, !summary.isEmpty { Text("摘要：\(summary)") }
                        if let reason = clip.perceptionReason, !reason.isEmpty { Text("判断依据：\(reason)").foregroundStyle(.secondary) }
                        if clip.perceptionStatus == "corrected" { Label("已手动标记", systemImage: "checkmark.seal") }
                        if clip.perceptionStatus == "auto_failed" {
                            Text("自动感知未得到有依据的结果，可手动重试。").font(.footnote).foregroundStyle(.secondary)
                        }
                        if model.hasModelKey && model.isDownloaded(clip) && !clip.excerpt.isEmpty {
                            let working = analyzing || model.analyzingMailIDs.contains(clip.id)
                            Button(working ? "正在分析…" : "用模型分析这封邮件…") { confirmAnalysis = true }.disabled(working)
                        }
                        if let proposal {
                            Text("建议：\(priorityLabel(proposal.priority)) · \(proposal.needsReply ? "需要回复" : "无需回复")")
                            Text(proposal.summary)
                            Text("原文依据：\(proposal.quote)").font(.footnote).foregroundStyle(.secondary)
                            Button("采用建议") {
                                change(clip, to: proposal.priority, needsReply: proposal.needsReply, proposal: proposal)
                                self.proposal = nil
                            }
                        }
                        if let issue { Text(issue).foregroundStyle(.red) }
                    }
                    Section("跟进") {
                        if !model.isCloud {
                            Button("从邮件新建待办") { create(.todo) }
                            Button("从邮件新建日程") { create(.event) }
                        }
                        if !model.isCloud || model.isShared(clip) { Button("等待对方回复") { create(.waiting) } }
                        else { Text("将这封邮件的邮件头共享后，可创建跨设备跟进。") }
                    }
                }.sheet(isPresented: $addItem) {
                    ItemEditor(kind: relatedKind, initial: .now.addingTimeInterval(relatedKind == .waiting ? 86400 : 3600), source: clip)
                }
                    .confirmationDialog("发送这封邮件的摘录给模型？", isPresented: $confirmAnalysis, titleVisibility: .visible) {
                        Button("发送并分析") { analyze(clip) }
                    } message: { Text("发送主题、发件人、时间和部分正文至已配置的模型服务。分析结果需手动采用。") }
            } else { ContentUnavailableView("邮件当前不可用", systemImage: "envelope") }
        }.navigationTitle("邮件详情")
    }
    private func create(_ kind: ItemKind) { relatedKind = kind; addItem = true }
    private func change(_ clip: Clip, to priority: MailPriority?, needsReply: Bool, proposal: MailAssessment? = nil) {
        guard let priority else { return }
        do { try model.changePerception(clip, priority: priority, needsReply: needsReply, proposal: proposal); issue = nil }
        catch { issue = error.localizedDescription }
    }
    private func analyze(_ clip: Clip) {
        analyzing = true; issue = nil; proposal = nil
        Task {
            defer { analyzing = false }
            do { proposal = try await model.analyzeManually(clip) }
            catch { issue = error.localizedDescription }
        }
    }
}

struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    let openSettings: () -> Void
    @State private var query = ""
    @State private var mailbox = ""
    @State private var selected = Set<String>()
    @State private var question = ""
    @State private var confirmSend = false
    @State private var prepared = [Clip]()
    @State private var target: ModelProfile?
    @State private var asking = false
    @State private var answer: MailAnswer?
    @State private var issue: String?
    @State private var answerSources: [Clip] = []
    private var results: [Clip] { MailSearch.results(query, in: model.allClips, mailbox: mailbox) }
    var body: some View {
        List {
            Section {
                TextField("关键字、发件人或主题", text: $query).autocorrectionDisabled().accessibilityIdentifier("mailSearch.query")
                Picker("搜索范围", selection: $mailbox) {
                    Text("全部邮箱").tag("")
                    ForEach(Set(model.allClips.map(\.mailboxId)).sorted(), id: \.self) { id in Text(model.mailboxName(id)).tag(id) }
                }
                Text("在设备缓存中检索。多个关键词可用空格分开。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("邮件来源") {
                if results.isEmpty { Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "输入关键词开始搜索。" : "没有匹配的邮件。试试更短的关键词。") }
                ForEach(results.prefix(30)) { clip in
                    HStack {
                        if model.hasModelKey {
                            Button { toggle(clip) } label: {
                                Image(systemName: selected.contains(clip.id) ? "checkmark.circle.fill" : "circle").frame(minWidth: 38, minHeight: 40)
                            }.buttonStyle(.borderless)
                                .disabled(asking || (!selected.contains(clip.id) && selected.count >= 5))
                                .accessibilityLabel(selected.contains(clip.id) ? "取消选择\(clip.subject)" : "选择\(clip.subject)作为依据")
                        }
                        ClipLink(clip: clip)
                    }
                }
                if results.count > 30 { Text("显示前 30 封。可增加关键词缩小范围。") }
            }
            if model.hasModelKey {
                Section("按邮件问答") {
                    TextField("例如：评审定在什么时候？", text: $question, axis: .vertical).disabled(asking).accessibilityIdentifier("mailSearch.question")
                    Button(asking ? "正在查找依据…" : "按所选邮件问答（\(selected.count)）…", action: prepareSend)
                        .disabled(asking || selected.isEmpty || !(1...500).contains(question.trimmingCharacters(in: .whitespacesAndNewlines).count))
                        .accessibilityIdentifier("mailSearch.ask")
                    if let issue { Text(issue).foregroundStyle(.red) }
                    if let answer {
                        Text(answer.answer).textSelection(.enabled).accessibilityIdentifier("mailSearch.answer")
                        ForEach(answer.citations, id: \.self) { evidence in
                            if let clip = answerSources.first(where: { $0.id == evidence.id }) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(evidence.quote).font(.footnote)
                                    ClipLink(clip: clip)
                                }
                            }
                        }
                    }
                }
            } else {
                Section("按邮件问答") {
                    Button("在设置中添加模型 API", action: openSettings)
                    Text("关键字搜索可直接使用。配置模型后，可指定最多 5 封邮件作为问答依据。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }.navigationTitle("检索")
            .onChange(of: query) { clearSelection() }
            .onChange(of: mailbox) { clearSelection() }
            .onChange(of: question) { answer = nil; issue = nil }
            .confirmationDialog("将所选邮件发给模型？", isPresented: $confirmSend, titleVisibility: .visible) {
                Button("发送并问答") { ask() }
            } message: { Text("问题及所选 \(prepared.count) 封邮件的主题、发件人、时间和部分正文将发至 \(target?.endpoint.host ?? "模型服务")。") }
    }
    private func toggle(_ clip: Clip) {
        if !selected.insert(clip.id).inserted { selected.remove(clip.id) }
        answer = nil; issue = nil
    }
    private func clearSelection() { selected = []; answer = nil; issue = nil }
    private func prepareSend() {
        let sources = results.prefix(30).filter { selected.contains($0.id) }
        guard !sources.isEmpty, sources.count == selected.count, let profile = model.modelProfile else {
            clearSelection(); issue = "搜索结果已变化，请重新选择邮件。"; return
        }
        prepared = Array(sources); target = profile; confirmSend = true
    }
    private func ask() {
        guard target == model.modelProfile, !prepared.isEmpty else { return }
        let sources = prepared
        let text = question, currentQuery = query, currentMailbox = mailbox
        asking = true; answer = nil; issue = nil
        Task {
            defer { asking = false }
            do {
                let result = try await model.assistant().ask(text, sources: sources)
                guard currentQuery == query, currentMailbox == mailbox else { return }
                answerSources = sources; answer = result
            } catch {
                if currentQuery == query && currentMailbox == mailbox { issue = error.localizedDescription }
            }
        }
    }
}
