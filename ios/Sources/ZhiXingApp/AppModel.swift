import CryptoKit
import Foundation
import Security
import SwiftUI
#if SWIFT_PACKAGE
import SyncCore
#endif

private struct DeviceSecret {
    let service: String
    let account: String
    var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    func read() -> Data? {
        var key = query; key[kSecReturnData as String] = true; key[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(key as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }
    func write(_ data: Data, accessibility: CFString = kSecAttrAccessibleWhenUnlockedThisDeviceOnly) throws {
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var entry = query; entry[kSecValueData as String] = data; entry[kSecAttrAccessible as String] = accessibility
            status = SecItemAdd(entry as CFDictionary, nil)
        }
        try Self.check(status)
    }
    func remove() throws { try Self.check(SecItemDelete(query as CFDictionary), missingOK: true) }
    static func removeAll(service: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        try check(SecItemDelete(query as CFDictionary), missingOK: true)
    }
    private static func check(_ status: OSStatus, missingOK: Bool = false) throws {
        guard status == errSecSuccess || (missingOK && status == errSecItemNotFound) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法访问设备钥匙串（\(status)）。"])
        }
    }
}

struct Paired: Codable {
    let url: URL
    let session: Session
    fileprivate static let key = DeviceSecret(service: "app.zhixing.sync", account: "current-device")
    fileprivate static func load() -> Paired? { key.read().flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
}

private enum MailKeychain {
    static func service(_ pair: Paired?) -> String {
        pair.map { "app.zhixing.mail.\($0.session.deviceId)" } ?? "app.zhixing.phone.mail"
    }
    static func secret(_ config: MailboxConfig, pair: Paired?) -> DeviceSecret {
        // Existing cloud credential keys keep the same format.
        let text = [config.address, config.imapHost, String(config.imapPort), config.imapTls.rawValue,
                    config.smtpHost, String(config.smtpPort), config.smtpTls.rawValue].joined(separator: "|")
        let hash = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return DeviceSecret(service: service(pair), account: hash)
    }
}

@MainActor final class AppModel: ObservableObject {
    @Published private(set) var paired: Paired?
    @Published private(set) var isCloud = false
    @Published private(set) var state = LocalState(workspace: WorkspaceFiles.phoneID)
    @Published private(set) var busy = false
    @Published private(set) var devices: [Device] = []
    @Published private(set) var modelProfile: ModelProfile?
    @Published private(set) var analyzingMailIDs = Set<String>()
    @Published private(set) var automaticMailIssues: [String: String] = [:]
    #if os(iOS)
    let deviceReminders: DeviceReminderCenter
    let appleAgenda: AppleAgendaBridge
    @Published var openedReminder: Item?
    #endif
    @Published var message: String?
    @Published var conflict: Item?
    @Published var stopped: SyncOperation?

    private let files: WorkspaceFiles
    private var storeIssue: String?
    private var notificationPass = false
    private var notificationRequested = false
    private var mailInForeground = false
    private var lastPhoneMailCheck: [String: Date] = [:]
    private var automaticMailTask: Task<Void, Never>?
    private var importRetryAfter: [String: Date] = [:]
    private var analysisRetryAfter: [String: Date] = [:]
    private static let profilePreference = "mailAssistantProfile"
    private static let spacePreference = "showCloudWorkspace"

    init() {
        let directory = URL.applicationSupportDirectory.appendingPathComponent("ZhiXing")
        files = WorkspaceFiles(directory: directory)
        #if os(iOS)
        deviceReminders = DeviceReminderCenter(directory: directory)
        appleAgenda = AppleAgendaBridge(directory: directory)
        #endif
        paired = Paired.load()
        modelProfile = UserDefaults.standard.data(forKey: Self.profilePreference).flatMap { try? JSONDecoder().decode(ModelProfile.self, from: $0) }
        activate(cloud: paired != nil && UserDefaults.standard.object(forKey: Self.spacePreference) as? Bool != false)
    }

    private var activePair: Paired? { isCloud ? paired : nil }
    private var client: SyncClient? { activePair.map { SyncClient(root: $0.url, token: $0.session.token) } }
    private func cacheURL(_ pair: Paired?) -> URL {
        pair.map { files.cloud(root: $0.url, workspace: $0.session.workspace) } ?? files.phone
    }
    private func load(_ pair: Paired?) throws -> LocalState {
        try WorkspaceFiles.load(cacheURL(pair), workspace: pair?.session.workspace ?? WorkspaceFiles.phoneID)
    }
    private func activate(cloud: Bool) {
        automaticMailTask?.cancel()
        lastPhoneMailCheck.removeAll()
        importRetryAfter.removeAll(); analysisRetryAfter.removeAll(); automaticMailIssues.removeAll()
        isCloud = cloud && paired != nil
        UserDefaults.standard.set(isCloud, forKey: Self.spacePreference)
        conflict = nil; stopped = nil; message = nil
        do { state = try load(activePair); storeIssue = nil }
        catch {
            state = LocalState(workspace: activePair?.session.workspace ?? WorkspaceFiles.phoneID)
            storeIssue = "无法读取此空间的设备缓存。原文件已保留，请重启后重试。"
            message = storeIssue
        }
    }
    func switchWorkspace(cloud: Bool) {
        guard !busy, isCloud != cloud, !cloud || paired != nil else { return }
        activate(cloud: cloud)
        Task { await refreshForeground() }
    }
    var visible: [Item] { state.visibleItems.filter { $0.status != .cancelled } }
    func pending(_ id: String) -> Bool { state.pending.contains { $0.itemId == id } }
    var allClips: [Clip] { state.mail }
    var followUpSources: [Clip] { (isCloud ? state.clips : allClips).sorted { $0.receivedAt > $1.receivedAt } }
    func clip(_ id: String?) -> Clip? { allClips.first { $0.id == id } }
    func isShared(_ clip: Clip) -> Bool { state.clips.contains { $0.id == clip.id } }
    func isDownloaded(_ clip: Clip) -> Bool { state.phoneInbox?.contains { $0.id == clip.id } == true }
    func hasMailCredential(_ config: MailboxConfig) -> Bool { mailKey(config) != nil }
    private func mailKey(_ config: MailboxConfig) -> String? {
        MailKeychain.secret(config, pair: activePair).read().flatMap { String(data: $0, encoding: .utf8) }
    }
    func localInbox(_ config: MailboxConfig) -> [Clip] {
        (state.phoneInbox ?? []).filter { $0.mailboxId == config.id }.sorted { $0.receivedAt > $1.receivedAt }
    }
    var hasConnectedMailbox: Bool { state.mailboxes.contains { hasMailCredential($0) } }

    func mailPolicy(_ config: MailboxConfig?) -> PhoneMailPolicy {
        state.phoneMailPolicy(config?.id) ?? .init()
    }

    func setMailForeground(_ active: Bool) {
        mailInForeground = active
        if !active { automaticMailTask?.cancel() }
    }

    func refreshForeground() async {
        await refresh()
        if mailInForeground, !isCloud { await fetchConnectedMail(automatic: true) }
    }

    func pollForegroundMail() async {
        await fetchConnectedMail(automatic: true, onlyDue: true)
    }

    var hasPendingMailImport: Bool {
        !isCloud && state.mailboxes.contains { config in
            config.id.map { state.phoneMailCheckpoint($0)?.hasMore == true } == true
        }
    }

    func connectMailbox(_ config: MailboxConfig, entered: String, read: Bool, smtp: Bool) async throws -> Int {
        guard !busy, state.mailboxes.contains(config), config.id != nil else { throw PhoneWorkspaceError.invalidMailbox }
        guard let password = entered.isEmpty ? mailKey(config) : entered else { throw MailConnectionError.invalidCredentials }
        busy = true; defer { busy = false }
        if smtp { try await MailConnection.testSMTP(config: config, password: password); return 0 }
        if !read {
            _ = try await MailConnection.fetchInbox(config: config, password: password, read: false)
            if !entered.isEmpty { try MailKeychain.secret(config, pair: activePair).write(Data(entered.utf8)) }
            return 0
        }
        let count = try await receiveMail(config, password: password, remember: !entered.isEmpty)
        await updateNotifications()
        requestAutomaticPerception()
        return count
    }

    private func receiveMail(_ config: MailboxConfig, password: String, remember: Bool = false) async throws -> Int {
        guard let mailbox = config.id else { throw PhoneWorkspaceError.invalidMailbox }
        if isCloud {
            let incoming = try await MailConnection.fetchInbox(config: config, password: password, read: true)
            try Task.checkCancellation()
            if remember { try MailKeychain.secret(config, pair: activePair).write(Data(password.utf8)) }
            var next = state; next.mergePhoneInbox(incoming, mailbox: mailbox); try save(next)
            return incoming.count
        }
        let policy = mailPolicy(config)
        let previous = state.phoneMailCheckpoint(mailbox)
        let batch = try await MailConnection.importInbox(config: config, password: password, startsAt: policy.importFrom, checkpoint: previous)
        try Task.checkCancellation()
        if remember { try MailKeychain.secret(config, pair: activePair).write(Data(password.utf8)) }
        if previous != batch.checkpoint || !batch.messages.isEmpty || state.phoneMailPolicy(mailbox) == nil {
            var next = state
            if next.phoneMailPolicy(mailbox) == nil { try next.setPhoneMailPolicy(policy, mailbox: mailbox) }
            next.applyPhoneImport(batch, mailbox: mailbox)
            try save(next)
        }
        lastPhoneMailCheck[mailbox] = .now
        importRetryAfter[mailbox] = nil
        return batch.messages.count
    }

    func fetchConnectedMail(automatic: Bool = false, only mailbox: String? = nil, onlyDue: Bool = false) async {
        guard !busy, storeIssue == nil, !Task.isCancelled, !automatic || (mailInForeground && !isCloud) else { return }
        let now = Date.now
        let entries = state.mailboxes.compactMap { config -> (MailboxConfig, String)? in
            guard let id = config.id, mailbox == nil || mailbox == id,
                  !automatic || (importRetryAfter[id] ?? .distantPast) <= now,
                  !onlyDue || state.phoneMailCheckpoint(id)?.hasMore == true || (lastPhoneMailCheck[id] ?? .distantPast).addingTimeInterval(60) <= now,
                  let password = mailKey(config) else { return nil }
            return (config, password)
        }
        if !entries.isEmpty {
            busy = true
            defer { busy = false }
            var failures: [String] = []
            for (config, password) in entries {
                guard !Task.isCancelled, let id = config.id else { break }
                do { _ = try await receiveMail(config, password: password) }
                catch {
                    guard !Task.isCancelled else { break }
                    importRetryAfter[id] = .now.addingTimeInterval(60)
                    failures.append("\(config.address)：\(error.localizedDescription)")
                }
            }
            if !Task.isCancelled {
                message = failures.isEmpty ? nil : failures.joined(separator: "\n")
                await updateNotifications()
            }
        }
        if !Task.isCancelled { requestAutomaticPerception() }
    }

    func disconnectMailbox(_ config: MailboxConfig, removeAccount: Bool = false) throws {
        guard !busy, state.mailboxes.contains(config) else { throw PhoneWorkspaceError.invalidMailbox }
        var next = state
        if removeAccount { guard !isCloud else { throw PhoneWorkspaceError.wrongWorkspace }; try next.removePhoneMailbox(config) }
        else { next.removeInbox(mailbox: config.id) }
        try MailKeychain.secret(config, pair: activePair).remove()
        try save(next)
        if let id = config.id {
            lastPhoneMailCheck[id] = nil
            importRetryAfter[id] = nil; analysisRetryAfter[id] = nil; automaticMailIssues[id] = nil
        }
        Task { await updateNotifications() }
    }
    func shareHeaders(_ config: MailboxConfig) async throws {
        guard let client, !busy, state.mailboxes.contains(config) else { throw URLError(.notConnectedToInternet) }
        busy = true; defer { busy = false }
        try await client.shareHeaders(Array(localInbox(config).prefix(20)))
        try await pull(using: client)
    }
    func changePerception(_ clip: Clip, priority: MailPriority, needsReply: Bool, proposal: MailAssessment? = nil) throws {
        var next = state
        try next.editPhonePerception(id: clip.id, priority: priority, needsReply: needsReply, proposal: proposal)
        try save(next)
    }

    private func save(_ next: LocalState) throws {
        guard storeIssue == nil else { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: storeIssue ?? "无法写入缓存。"]) }
        guard next.workspace == (activePair?.session.workspace ?? WorkspaceFiles.phoneID) else { throw PhoneWorkspaceError.wrongWorkspace }
        try next.persist(cacheURL(activePair))
        state = next
    }

    func pair(url: String, code: String, name: String) async {
        guard !busy, paired == nil else { return }
        guard let root = SyncClient.endpoint(url) else { message = "请输入有效的 HTTPS 地址；本机开发可用 http://127.0.0.1:8765"; return }
        busy = true; message = nil
        do {
            let session = try await SyncClient(root: root).pair(code: code, device: name)
            let entry = Paired(url: root, session: session)
            do { try Paired.key.write(try JSONEncoder().encode(entry), accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly) }
            catch { try? await SyncClient(root: root, token: session.token).revoke(session.deviceId); throw error }
            paired = entry
            activate(cloud: true)
        } catch { message = error.localizedDescription }
        busy = false
        if isCloud { await refresh() }
    }

    func enqueue(_ operation: SyncOperation) {
        do { try perform(operation) }
        catch { message = error.localizedDescription }
    }
    func perform(_ operation: SyncOperation) throws {
        guard !pending(operation.itemId) else { throw PhoneWorkspaceError.changedItem }
        var next = state
        if isCloud { next.pending.append(operation) }
        else { try next.applyOnPhone(operation) }
        try save(next)
        if isCloud { Task { await refresh() } }
        else { Task { await updateNotifications() } }
    }
    func editLocalItem(_ draft: Item) throws {
        guard !isCloud else { throw PhoneWorkspaceError.wrongWorkspace }
        var next = state; try next.editOnPhone(draft); try save(next)
        Task { await updateNotifications() }
    }

    func refresh() async {
        if busy { await updateNotifications(); return }
        guard let client else { await updateNotifications(); return }
        guard storeIssue == nil else { return }
        busy = true; message = nil
        defer { busy = false }
        do {
            try await pull(using: client)
            while let op = state.pending.first {
                do {
                    let result = try await client.submit(op)
                    var next = state; next.update(result.item)
                    next.pending.removeAll { $0.id == op.id }
                    try save(next)
                    conflict = nil; stopped = nil
                } catch let e as SyncFailure where [404, 409, 422].contains(e.status) {
                    conflict = e.current; stopped = op; message = e.localizedDescription
                    break
                }
            }
            try await pull(using: client)
            var next = state; next.lastSync = Date(); try save(next)
        } catch let e as SyncFailure where e.status == 401 {
            do { try clearCloud(); message = "设备会话已撤销或过期，已返回本机空间。" }
            catch { message = "会话失效，但无法清理同步缓存：\(error.localizedDescription)" }
        } catch { message = "同步暂不可用，保留本机记录：\(error.localizedDescription)" }
        await updateNotifications()
    }
    private func pull(using client: SyncClient) async throws {
        if state.epoch == nil { try await installSnapshot(using: client); return }
        while let epoch = state.epoch {
            do {
                let page = try await client.changes(epoch: epoch, after: state.cursor)
                var next = state; next.accept(page); try save(next)
                if !page.hasMore { break }
            } catch let e as SyncFailure where e.status == 409 {
                try await installSnapshot(using: client)
                break
            }
        }
    }
    private func installSnapshot(using client: SyncClient) async throws {
        let snapshot = try await client.snapshot()
        guard snapshot.workspace == state.workspace else { throw PhoneWorkspaceError.wrongWorkspace }
        var next = state; next.accept(snapshot); try save(next)
    }

    var canReapply: Bool {
        guard let conflict, let stopped else { return false }
        switch stopped.action {
        case .reschedule: return conflict.kind == .event && conflict.status == .open
        case .complete: return conflict.kind == .todo && conflict.status == .open
        case .reopen: return conflict.kind == .todo && conflict.status == .done
        default: return false
        }
    }
    func resolve(keepMine: Bool) {
        guard isCloud, !busy, let stopped, !keepMine || canReapply else { return }
        var next = state; next.pending.removeAll { $0.id == stopped.id }
        if let conflict {
            next.update(conflict)
            if keepMine { next.pending.insert(.init(stopped.action, for: conflict, start: stopped.startsAt, end: stopped.endsAt), at: 0) }
        }
        do { try save(next); self.stopped = nil; conflict = nil; Task { await refresh() } }
        catch { message = error.localizedDescription }
    }

    func saveMailbox(_ config: MailboxConfig, policy: PhoneMailPolicy? = nil) async throws -> MailboxConfig {
        guard !busy else { throw URLError(.resourceUnavailable) }
        let old = state.mailboxes.first { $0.id == config.id }
        var next: LocalState
        let saved: MailboxConfig
        if let client {
            busy = true; defer { busy = false }
            saved = try await client.saveMailbox(config.validated())
            next = state
            if let old, !old.sameInbox(as: saved) { next.removeInbox(mailbox: old.id) }
            next.updateMailbox(saved)
            try save(next)
        } else {
            next = state; saved = try next.configurePhoneMailbox(config)
            if var policy, let id = saved.id {
                policy.importFrom = Calendar.current.startOfDay(for: policy.importFrom)
                policy.perceptionFrom = Calendar.current.startOfDay(for: policy.perceptionFrom)
                try next.setPhoneMailPolicy(policy, mailbox: id)
                lastPhoneMailCheck[id] = nil
                importRetryAfter[id] = nil; analysisRetryAfter[id] = nil; automaticMailIssues[id] = nil
            }
            try save(next)
        }
        if let old {
            let previous = MailKeychain.secret(old, pair: activePair)
            if previous.account != MailKeychain.secret(saved, pair: activePair).account { try? previous.remove() }
        }
        return saved
    }
    func mailboxName(_ id: String) -> String { state.mailboxes.first { $0.id == id }?.address ?? "关联邮箱" }
    func listDevices() async {
        guard let paired, !busy else { return }
        busy = true; defer { busy = false }
        do { devices = try await SyncClient(root: paired.url, token: paired.session.token).devices() }
        catch { message = error.localizedDescription }
    }
    func revoke(_ id: String) async {
        guard let paired, !busy, id != paired.session.deviceId else { return }
        busy = true
        do {
            try await SyncClient(root: paired.url, token: paired.session.token).revoke(id)
            devices.removeAll { $0.id == id }
        } catch { message = error.localizedDescription }
        busy = false
    }
    var cloudHasPending: Bool { paired.map { ((try? load($0))?.pending.isEmpty == false) } ?? false }
    func signOut() async {
        guard !busy, let paired else { return }
        busy = true; defer { busy = false }
        let client = SyncClient(root: paired.url, token: paired.session.token)
        do { try await client.revoke(paired.session.deviceId) }
        catch let e as SyncFailure where e.status == 401 { }
        catch { message = "未能撤销在线会话，请联网后重试。"; return }
        do { try clearCloud(); message = "已退出同步空间。" }
        catch { message = "会话已撤销，无法清理同步缓存：\(error.localizedDescription)" }
        await updateNotifications()
    }
    private func clearCloud() throws {
        guard let paired else { return }
        try DeviceSecret.removeAll(service: MailKeychain.service(paired))
        let file = cacheURL(paired)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        try Paired.key.remove()
        self.paired = nil; devices = []; activate(cloud: false)
    }

    private func modelSecret(_ profile: ModelProfile) -> DeviceSecret {
        DeviceSecret(service: "app.zhixing.model", account: profile.endpoint.absoluteString)
    }
    private func secret(for profile: ModelProfile) -> String? {
        modelSecret(profile).read().flatMap { String(data: $0, encoding: .utf8) }
    }
    var hasModelKey: Bool { modelProfile.flatMap { secret(for: $0) } != nil }
    func saveModel(_ profile: ModelProfile, entered: String) throws {
        let data = try JSONEncoder().encode(profile)
        guard let key = entered.isEmpty ? secret(for: profile) : entered, MailAssistant.validKey(key) else { throw MailAssistantError.missingKey }
        if !entered.isEmpty { try modelSecret(profile).write(Data(entered.utf8)) }
        let previous = modelProfile
        UserDefaults.standard.set(data, forKey: Self.profilePreference)
        modelProfile = profile
        if previous != profile { automaticMailTask?.cancel() }
        analysisRetryAfter.removeAll(); automaticMailIssues.removeAll()
        if let previous, previous.endpoint != profile.endpoint { try? modelSecret(previous).remove() }
    }
    func removeModel() throws {
        if let modelProfile { try modelSecret(modelProfile).remove() }
        UserDefaults.standard.removeObject(forKey: Self.profilePreference)
        modelProfile = nil
        automaticMailTask?.cancel()
        analysisRetryAfter.removeAll(); automaticMailIssues.removeAll()
    }
    func testModel(_ profile: ModelProfile, entered: String) async throws {
        guard let key = entered.isEmpty ? secret(for: profile) : entered else { throw MailAssistantError.missingKey }
        try await MailAssistant(profile: profile, key: key).test()
    }
    func assistant() throws -> MailAssistant {
        guard let profile = modelProfile, let key = secret(for: profile) else { throw MailAssistantError.missingKey }
        return MailAssistant(profile: profile, key: key)
    }

    func analyzeManually(_ clip: Clip) async throws -> MailAssessment {
        try await assessMail(clip, using: assistant())
    }

    private func assessMail(_ clip: Clip, using assistant: MailAssistant) async throws -> MailAssessment {
        guard analyzingMailIDs.insert(clip.id).inserted else { throw MailAssistantError.analysisInProgress }
        defer { analyzingMailIDs.remove(clip.id) }
        return try await assistant.assess(clip)
    }

    private func requestAutomaticPerception() {
        guard mailInForeground, !isCloud, automaticMailTask == nil, hasModelKey else { return }
        automaticMailTask = Task { [weak self] in
            guard let self else { return }
            defer { self.automaticMailTask = nil }
            await self.runAutomaticPerception()
        }
    }

    private func runAutomaticPerception() async {
        guard let profile = modelProfile, let assistant = try? assistant() else { return }
        for config in state.mailboxes {
            guard let id = config.id, hasMailCredential(config), (analysisRetryAfter[id] ?? .distantPast) <= .now,
                  state.automaticPerceptionRequestsLeft(id) > 0 else { continue }
            let candidates = state.pendingAutomaticPerception(mailbox: id, profile: profile)
                .filter { !analyzingMailIDs.contains($0.id) }.prefix(4)
            for source in candidates {
                guard mailInForeground, !isCloud, !Task.isCancelled, modelProfile == profile else { return }
                guard state.mailboxes.contains(where: { $0.id == id && hasMailCredential($0) }),
                      let current = state.phoneInbox?.first(where: { $0.id == source.id }),
                      !analyzingMailIDs.contains(current.id), state.automaticPerceptionEligible(current, profile: profile) else { continue }
                do {
                    // Reserve before each request so failures, relaunches and cancelled calls also count.
                    var reserved = state
                    guard reserved.reserveAutomaticPerception(id) else { break }
                    try save(reserved)
                    let assessment: MailAssessment?
                    do { assessment = try await assessMail(current, using: assistant) }
                    catch MailAssistantError.unsupportedEvidence { assessment = nil }
                    catch MailAssistantError.invalidResponse { assessment = nil }
                    try Task.checkCancellation()
                    guard mailInForeground, !isCloud, modelProfile == profile else { return }
                    var next = state
                    try next.applyAutomaticPerception(assessment, for: current, profile: profile)
                    try save(next)
                    automaticMailIssues[id] = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    analysisRetryAfter[id] = .now.addingTimeInterval(300)
                    automaticMailIssues[id] = "自动感知暂缓：\(error.localizedDescription)"
                    break
                }
            }
        }
    }

    #if os(iOS)
    var reminderSpace: String { scope(activePair) }
    private func scope(_ pair: Paired?) -> String {
        pair == nil ? "phone" : cacheURL(pair).deletingPathExtension().lastPathComponent
    }
    func enableReminders() async throws {
        try await deviceReminders.authorizeNotifications()
        await updateNotifications()
    }

    func setReminder(_ item: Item, options: ItemReminderOptions) async throws {
        let space = reminderSpace
        guard !isCloud, state.visibleItems.contains(where: { $0.id == item.id && $0.revision == item.revision }) else {
            throw PhoneWorkspaceError.changedItem
        }
        if options.channel == .notification && state.reminderOptions(item.id).channel == .alarm {
            try await deviceReminders.authorizeNotifications()
        }
        if options.channel == .alarm {
            guard PlannedReminder.make(item, space: space, options: options, now: .now) != nil else {
                throw DeviceReminderError.futureTimeRequired
            }
            try await deviceReminders.authorizeAlarm()
        }
        guard space == reminderSpace, state.visibleItems.contains(where: { $0.id == item.id && $0.revision == item.revision }) else {
            throw PhoneWorkspaceError.changedItem
        }
        var next = state
        next.setReminderOptions(options, for: item.id)
        try save(next)
        await updateNotifications()
    }

    func snoozeLocalItem(_ item: Item) async throws {
        guard !isCloud, let current = state.visibleItems.first(where: { $0.id == item.id }),
              let occurrence = PlannedReminder.occurrence(for: current),
              let options = PlannedReminder.snoozed(current, occurrence: occurrence, options: state.reminderOptions(item.id), now: .now) else {
            throw PhoneWorkspaceError.changedItem
        }
        try await setReminder(current, options: options)
    }

    func receiveReminder(_ response: ReminderResponse) async -> Bool {
        guard !busy || response.snooze else { return false }
        let pair: Paired?
        if response.destination.space == "phone" { pair = nil }
        else if let paired, response.destination.space == scope(paired) { pair = paired }
        else { return true }
        let active = response.destination.space == reminderSpace
        do {
            var store = try active ? state : load(pair)
            guard let item = store.visibleItems.first(where: { $0.id == response.destination.itemID && $0.status != .cancelled }) else { return true }
            if response.snooze {
                let options = store.reminderOptions(item.id)
                guard PlannedReminder.make(item, space: response.destination.space, options: options, now: .distantPast)?.identifier == response.identifier,
                      let options = PlannedReminder.snoozed(item, occurrence: response.occurrence, options: options, now: .now) else { return true }
                store.setReminderOptions(options, for: item.id)
                if active { try save(store) } else { try store.persist(cacheURL(pair)) }
                await updateNotifications()
            } else {
                if !active { activate(cloud: pair != nil) }
                openedReminder = item
            }
        } catch { message = error.localizedDescription }
        return true
    }
    #endif

    private func updateNotifications() async {
        #if os(iOS)
        notificationRequested = true
        guard !notificationPass else { return }
        notificationPass = true
        defer { notificationPass = false }
        while notificationRequested {
            notificationRequested = false
            guard let phone = try? load(nil) else { return }
            // EventKit is a local workspace feature; no paired records are exported.
            appleAgenda.reconcile(phone.visibleItems)
            var spaces = [("phone", phone)]
            if let paired {
                guard let cloud = try? load(paired) else { return }
                spaces.append((scope(paired), cloud))
            }
            await deviceReminders.reconcile(spaces: spaces, cloudLinked: paired != nil)
        }
        #endif
    }
}
