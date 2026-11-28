import SwiftUI
#if os(iOS)
import UIKit
#endif
#if SWIFT_PACKAGE
import SyncCore
#endif

private extension View {
    func plainInput() -> some View {
        #if os(iOS)
        autocorrectionDisabled().textInputAutocapitalization(.never)
        #else
        autocorrectionDisabled()
        #endif
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var mailbox: MailboxConfig?
    @State private var editingMailbox = false
    var body: some View {
        Form {
            Section("当前空间") {
                if model.paired != nil {
                    Picker("使用空间", selection: Binding(get: { model.isCloud }, set: { model.switchWorkspace(cloud: $0) })) {
                        Text("本机").tag(false)
                        Text("同步").tag(true)
                    }.pickerStyle(.segmented).disabled(model.busy)
                        .accessibilityIdentifier("settings.workspace")
                } else { Label("本机空间", systemImage: "iphone") }
                Text(model.isCloud ? "此处的事项与邮箱配置在已配对设备间同步。" : "配置和资料保存在本机，可离线查看。")
                    .font(.footnote).foregroundStyle(.secondary)
                SyncStatus()
            }
            Section("邮箱账号") {
                ForEach(model.state.mailboxes) { config in
                    Button { mailbox = config; editingMailbox = true } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(config.address).foregroundStyle(.primary)
                            Text("\(config.provider.label) · \(model.hasMailCredential(config) ? "本机已授权" : "待填写授权码")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(model.busy)
                }
                Button { mailbox = nil; editingMailbox = true } label: { Label("添加邮箱", systemImage: "plus") }
                    .disabled(model.busy).accessibilityIdentifier("settings.addMailbox")
                Text("iPhone 直接连接邮箱。授权码保存在此设备的钥匙串。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("工具与服务") {
                NavigationLink(destination: ModelSettingsView()) {
                    LabeledContent("模型 API", value: model.hasModelKey ? "已配置" : "未配置")
                }.accessibilityIdentifier("settings.model")
                #if os(iOS)
                NavigationLink(destination: DeviceAgendaSettings(reminders: model.deviceReminders, agenda: model.appleAgenda)) {
                    Label("通知与系统联动", systemImage: "bell")
                }.accessibilityIdentifier("settings.deviceAgenda")
                #endif
                NavigationLink(destination: CloudSettingsView()) {
                    LabeledContent("知行账号与云同步", value: model.paired != nil ? "已配对" : "可选")
                }.accessibilityIdentifier("settings.cloud")
            }
        }.navigationTitle("设置")
            .sheet(isPresented: $editingMailbox) { MailboxEditor(existing: mailbox, policy: model.mailPolicy(mailbox)) }
    }
}

private struct CloudSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var url = ""
    @State private var code = ""
    @State private var name = "我的知行设备"
    @State private var leaving = false
    var body: some View {
        Form {
            Section("工作区配对 · 开发预览") {
                if let paired = model.paired {
                    LabeledContent("工作区", value: paired.session.workspace)
                    LabeledContent("地址", value: paired.url.host ?? "")
                    if !model.isCloud { Button("打开同步空间") { model.switchWorkspace(cloud: true) }.disabled(model.busy) }
                    Button("退出并撤销此设备", role: .destructive) { leaving = true }.disabled(model.busy)
                } else {
                    TextField("同步服务 HTTPS 地址", text: $url).plainInput().accessibilityIdentifier("cloud.url")
                    TextField("设备名称", text: $name)
                    SecureField("工作区配对码", text: $code).plainInput().accessibilityIdentifier("cloud.code")
                    Button("配对并打开同步空间") {
                        let secret = code; code = ""
                        Task { await model.pair(url: url, code: secret, name: name) }
                    }.disabled(url.isEmpty || code.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty || model.busy)
                        .accessibilityIdentifier("cloud.pair")
                    Text("配对用于联调同步服务。本机已有的邮箱、邮件和事项不会因配对而上传。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                SyncStatus()
            }
            if let paired = model.paired {
                Section("设备") {
                    Button("刷新设备列表") { Task { await model.listDevices() } }.disabled(model.busy)
                    ForEach(model.devices) { device in
                        if device.id == paired.session.deviceId { LabeledContent(device.deviceName, value: "本机") }
                        else { Button("撤销 \(device.deviceName)", role: .destructive) { Task { await model.revoke(device.id) } }.disabled(model.busy) }
                    }
                }
            }
        }.navigationTitle("知行同步").navigationBarTitleDisplayModeIfAvailable()
            .confirmationDialog("退出同步空间？", isPresented: $leaving, titleVisibility: .visible) {
                Button(model.cloudHasPending ? "丢弃待同步操作并退出" : "退出同步空间", role: .destructive) { Task { await model.signOut() } }
            } message: { Text("此设备将撤销会话并移除同步缓存。本机空间的邮箱和事项会保留。") }
    }
}

private extension View {
    func navigationBarTitleDisplayModeIfAvailable() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

private struct ModelSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var url = ""
    @State private var name = ""
    @State private var key = ""
    @State private var loaded = false
    @State private var testing = false
    @State private var feedback: String?
    @State private var issue: String?
    @State private var removing = false
    private var profile: ModelProfile? { try? ModelProfile(baseURL: url, model: name) }
    var body: some View {
        Form {
            Section("模型服务") {
                TextField("HTTPS Base URL，例如 api.example.com/v1", text: $url).plainInput().accessibilityIdentifier("model.url")
                TextField("模型名", text: $name).plainInput().accessibilityIdentifier("model.name")
                SecureField(model.hasModelKey ? "API Key（留空保留现有授权）" : "API Key", text: $key).plainInput().accessibilityIdentifier("model.key")
                Text("使用兼容 Chat Completions 的服务。API Key 只保存在本机钥匙串。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.disabled(testing)
            Section {
                Button(testing ? "正在测试…" : "测试连接（无邮件数据）", action: test).disabled(testing || profile == nil).accessibilityIdentifier("model.test")
                Button("保存模型配置", action: save).disabled(testing || profile == nil).accessibilityIdentifier("model.save")
                if model.modelProfile != nil { Button("移除模型配置", role: .destructive) { removing = true }.disabled(testing) }
                if let feedback { Text(feedback).font(.footnote).foregroundStyle(.secondary) }
                if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
            }
        }.navigationTitle("模型 API").navigationBarTitleDisplayModeIfAvailable()
            .onAppear {
                if !loaded { url = model.modelProfile?.endpoint.absoluteString ?? ""; name = model.modelProfile?.model ?? ""; loaded = true }
            }
            .confirmationDialog("移除本机模型配置？", isPresented: $removing, titleVisibility: .visible) {
                Button("移除", role: .destructive) {
                    do { try model.removeModel(); url = ""; name = ""; key = ""; issue = nil; feedback = "模型配置已移除。" }
                    catch { issue = error.localizedDescription }
                }
            }
    }
    private func save() {
        guard let profile else { return }
        feedback = nil; issue = nil
        do {
            try model.saveModel(profile, entered: key.trimmingCharacters(in: .whitespacesAndNewlines))
            key = ""; feedback = "已保存。可到邮箱设置开启自动感知。"
        } catch { issue = error.localizedDescription }
    }
    private func test() {
        guard let profile else { return }
        let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
        testing = true; issue = nil; feedback = nil
        Task {
            defer { testing = false }
            do { try await model.testModel(profile, entered: entered); feedback = "模型响应正常。" }
            catch { issue = error.localizedDescription }
        }
    }
}

private struct MailboxEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var config: MailboxConfig
    @State private var policy: PhoneMailPolicy
    @State private var imapPort: String
    @State private var smtpPort: String
    @State private var issue: String?
    @State private var saving = false
    @State private var password = ""
    @State private var feedback: String?
    @State private var confirming = false
    @State private var action: ManagementAction = .disconnect
    private enum ManagementAction { case disconnect, remove, share }

    init(existing: MailboxConfig?, policy: PhoneMailPolicy) {
        let value = existing ?? .init()
        _config = State(initialValue: value)
        _policy = State(initialValue: policy)
        _imapPort = State(initialValue: String(value.imapPort))
        _smtpPort = State(initialValue: String(value.smtpPort))
    }
    private var draft: MailboxConfig? {
        guard let incoming = Int(imapPort), let outgoing = Int(smtpPort) else { return nil }
        var value = config; value.imapPort = incoming; value.smtpPort = outgoing
        return try? value.validated()
    }
    private var configSaved: Bool { draft.map { model.state.mailboxes.contains($0) } == true }
    private var saved: Bool { configSaved && (model.isCloud || policy == model.mailPolicy(config)) }
    private var authorized: Bool { configSaved && model.hasMailCredential(config) }
    private var savedPolicy: PhoneMailPolicy? { model.isCloud ? nil : policy }
    private var autoPerception: Binding<Bool> {
        Binding(get: { policy.perceptionModel != nil }, set: { enabled in
            policy.perceptionModel = enabled ? model.modelProfile : nil
        })
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("邮箱账号") {
                    Picker("服务商", selection: Binding(get: { config.provider }, set: { value in
                        config.preset(value); imapPort = String(config.imapPort); smtpPort = String(config.smtpPort)
                    })) { ForEach(MailProvider.allCases, id: \.self) { Text($0.label).tag($0) } }
                    TextField("完整邮箱地址", text: $config.address).plainInput().accessibilityIdentifier("mailbox.address")
                    SecureField("邮箱授权码", text: $password).plainInput().accessibilityIdentifier("mailbox.password")
                    Text("请在邮箱服务商开启 IMAP。通常使用邮件客户端授权码。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.disabled(saving)
                Section("收件服务器 · IMAP") {
                    TextField("imap.example.com", text: $config.imapHost).plainInput().accessibilityIdentifier("mailbox.imapHost")
                    TextField("端口", text: $imapPort).accessibilityIdentifier("mailbox.imapPort")
                    Picker("加密", selection: $config.imapTls) { ForEach(MailTLS.allCases, id: \.self) { Text($0.label).tag($0) } }
                }.disabled(saving)
                Section("发件服务器 · SMTP") {
                    TextField("smtp.example.com", text: $config.smtpHost).plainInput().accessibilityIdentifier("mailbox.smtpHost")
                    TextField("端口", text: $smtpPort)
                    Picker("加密", selection: $config.smtpTls) { ForEach(MailTLS.allCases, id: \.self) { Text($0.label).tag($0) } }
                }.disabled(saving)
                if !model.isCloud { mailDateSettings }
                Section("连接状态") {
                    if authorized { Label("本机已授权", systemImage: "checkmark.shield") }
                    Button(saving ? "正在处理…" : authorized && password.isEmpty ? "收取最新邮件" : "验证授权并收信") { connect() }
                        .disabled(saving || model.busy || draft?.imapTls != .tls || (!authorized && password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                        .accessibilityIdentifier("mailbox.connect")
                    if let feedback { Text(feedback).font(.footnote).foregroundStyle(.secondary) }
                    if let issue { Text(issue).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("mailbox.error") }
                    if configSaved {
                        Button("测试发件连接（不发信）") { connect(smtp: true) }
                            .disabled(saving || model.busy || config.smtpTls != .tls || (!authorized && password.isEmpty))
                        if model.isCloud && !model.localInbox(config).isEmpty { Button("共享最近 20 封邮件头…") { confirm(.share) }.disabled(saving || model.busy) }
                        if authorized || !model.localInbox(config).isEmpty {
                            Button("移除本机授权与邮件缓存…", role: .destructive) { confirm(.disconnect) }.disabled(saving || model.busy)
                        }
                        if !model.isCloud { Button("删除此邮箱…", role: .destructive) { confirm(.remove) }.disabled(saving || model.busy) }
                    }
                    Text(model.isCloud
                         ? "支持直接 TLS。本机最多读取最近 20 封作为预览；此空间的服务器配置会同步。"
                         : "支持直接 TLS。邮箱授权码和下载的邮件摘录保存在这台设备。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.scrollDismissesKeyboard(.immediately)
                .navigationTitle(config.id == nil ? "添加邮箱" : "编辑邮箱").navigationBarTitleDisplayModeIfAvailable()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(config.id == nil ? "取消" : "完成") { dismiss() }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存配置", action: saveConfiguration)
                            .disabled(saved || saving || model.busy || draft == nil).accessibilityIdentifier("mailbox.save")
                    }
                }.interactiveDismissDisabled(saving)
                .confirmationDialog(managementTitle, isPresented: $confirming, titleVisibility: .visible) {
                    Button(action == .share ? "共享到同步空间" : "确认移除", role: action == .share ? nil : .destructive) { manage() }
                } message: {
                    Text(action == .share ? "已配对的设备可看到这些邮件的主题、发件人和收件时间。" : "此设备保存的授权码和邮件摘录将被移除。")
                }
        }
    }
    @ViewBuilder private var mailDateSettings: some View {
        Section("导入范围") {
            DatePicker("导入起始日", selection: $policy.importFrom, in: ...Date.now, displayedComponents: .date)
                .accessibilityIdentifier("mailbox.importFrom")
            if let id = config.id, model.state.phoneMailCheckpoint(id)?.hasMore == true {
                Label("还有历史邮件，保持打开会继续导入", systemImage: "clock.arrow.circlepath")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("从所选日期到最新。授权后打开知行会自动收信，历史邮件分批补齐。改晚日期保留已经导入的邮件。")
                .font(.footnote).foregroundStyle(.secondary)
        }.disabled(saving)
        Section("邮件自动感知") {
            Toggle("自动感知", isOn: autoPerception)
                .disabled(!model.hasModelKey && policy.perceptionModel == nil)
                .accessibilityIdentifier("mailbox.autoPerception")
            if policy.perceptionModel != nil {
                DatePicker("感知起始日", selection: $policy.perceptionFrom, in: ...Date.now, displayedComponents: .date)
                    .accessibilityIdentifier("mailbox.perceptionFrom")
                if let profile = model.modelProfile, model.hasModelKey {
                    if policy.perceptionModel != profile {
                        Button("使用当前模型继续感知") { policy.perceptionModel = profile }
                    }
                    if saved, let id = config.id, let issue = model.automaticMailIssues[id] {
                        Text(issue).font(.footnote).foregroundStyle(.secondary)
                    }
                    if policy.perceptionModel == profile, let host = profile.endpoint.host {
                        Text("保存后，从起始日到最新的已导入邮件会按需把主题、发件人和正文摘录发送给 \(host) 分析。每小时最多 \(PhoneMailPolicy.requestsPerHour) 封，已有结果和手动标记会保留。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("模型配置已更改，自动感知已暂停。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text("请先在「设置 → 模型 API」配置可用模型。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text(model.hasModelKey ? "开启后可单独选择要分析的历史日期。" : "配置模型 API 后即可在此开启。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.disabled(saving)
    }

    private var managementTitle: String {
        switch action {
        case .disconnect: "移除本机授权与邮件缓存？"
        case .remove: "删除此邮箱？"
        case .share: "共享最近 20 封邮件的邮件头？"
        }
    }
    private func confirm(_ intent: ManagementAction) { action = intent; confirming = true }
    private func manage() {
        issue = nil; feedback = nil
        if action == .share {
            saving = true
            Task {
                defer { saving = false }
                do { try await model.shareHeaders(config); feedback = "邮件头已共享。" }
                catch { issue = error.localizedDescription }
            }
        } else {
            do {
                try model.disconnectMailbox(config, removeAccount: action == .remove)
                password = ""
                if action == .remove { dismiss() }
                else { feedback = "已从本机移除授权和缓存。" }
            } catch { issue = error.localizedDescription }
        }
    }
    private func saveConfiguration() {
        guard let draft else { return }
        saving = true; issue = nil; feedback = nil
        Task {
            defer { saving = false }
            do {
                config = try await model.saveMailbox(draft, policy: savedPolicy)
                feedback = model.isCloud ? "配置已同步。" : "配置已保存在本机。"
                if !model.isCloud, model.hasMailCredential(config), let id = config.id {
                    policy = model.mailPolicy(config)
                    await model.fetchConnectedMail(only: id)
                }
            }
            catch { show(error) }
        }
    }
    private func connect(smtp: Bool = false) {
        guard let draft else { return }
        let needsSave = !saved
        let secret = password.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true; issue = nil; feedback = nil
        Task {
            defer { saving = false }
            do {
                if needsSave {
                    config = try await model.saveMailbox(draft, policy: savedPolicy)
                    if !model.isCloud { policy = model.mailPolicy(config) }
                }
                let count = try await model.connectMailbox(config, entered: secret, read: !smtp, smtp: smtp)
                if !smtp { password = "" }
                feedback = smtp ? "发件连接正常，未发出邮件。" : "已授权，本批读取 \(count) 封邮件。"
            } catch { show(error) }
        }
    }
    private func show(_ error: Error) {
        if let failure = error as? SyncFailure, failure.status == 409 { issue = "其他设备已修改这项配置，请先同步。" }
        else { issue = error.localizedDescription }
    }
}
