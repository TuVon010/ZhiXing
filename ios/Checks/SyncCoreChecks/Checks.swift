import Foundation

struct CheckFailed: Error { let line: Int }
@main struct SyncCoreChecks {
    static func check(_ condition: Bool, line: Int = #line) throws {
        if !condition { throw CheckFailed(line: line) }
    }
    static func main() async throws {
        try testDeviceCachePersistsPendingOperationsAndSyncFeed()
        try testIMAPHeadersAndQuotedCredentials()
        try testPhoneStorageDoesNotQueueOrReadCloudItems()
        try testMimeAndKeywordSearch()
        try testFollowUpRequiresConfirmationAndRemembersRejection()
        try testAssistantOnlyAcceptsEvidenceInSelectedMail()
        try testIndependentMailRangesAndAutomaticPerception()
        try testDeviceReminderTimesAndSnooze()
        try testAgendaNeverClobbersAnExternalEdit()
        if let keys = ProcessInfo.processInfo.environment["ZHIXING_CHECK_KEYS"],
           let url = ProcessInfo.processInfo.environment["ZHIXING_CHECK_URL"],
           let root = SyncClient.endpoint(url) {
            try await integration(root: root, keys: URL(fileURLWithPath: keys))
            print("Swift HTTP 集成通过：配对、读取、增量和撤销。")
        }
        print("Swift 本机/同步缓存、邮件解析、关键词排序、回复核实、模型证据、设备提醒与苹果联动规则检查通过。")
    }
    static func integration(root: URL, keys: URL) async throws {
        let config = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: keys))
        guard let code = config["pair"] else { throw CheckFailed(line: #line) }
        let session = try await SyncClient(root: root).pair(code: code, device: "Swift local smoke")
        let client = SyncClient(root: root, token: session.token)
        let snapshot = try await client.snapshot()
        try check(snapshot.mailboxes?.first?.address == "team@example.com")
        try check(snapshot.clips.contains { $0.priority == .high })
        let page = try await client.changes(epoch: snapshot.epoch, after: 0)
        try check(page.cursor >= snapshot.cursor)
        try check(page.changes.contains { if case .mailbox = $0 { return true }; return false })
        try await client.revoke(session.deviceId)
        do { _ = try await client.snapshot(); throw CheckFailed(line: #line) }
        catch let e as SyncFailure { try check(e.status == 401) }
    }

    static func testDeviceCachePersistsPendingOperationsAndSyncFeed() throws {
        var state = LocalState(workspace: "demo")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("cache.json")
        let item = Item(kind: .todo, title: "检查评审材料", status: .open)
        state.pending.append(.init(.create, for: item))
        let changes = Data(#"{"epoch":"Y","cursor":2,"has_more":false,"changes":[{"entity":"mailbox","value":{"address":"team@example.com","id":"mailbox:1","provider":"imap","imap_host":"imap.example.com","imap_port":993,"imap_tls":"tls","smtp_host":"smtp.example.com","smtp_port":465,"smtp_tls":"tls","revision":1}},{"entity":"clip","value":{"id":"mail-1","mailbox_id":"mailbox:1","thread_id":"thread-1","subject":"Test","sender":"Example","excerpt":"Preview","perception_status":"corrected","summary":"摘要","category":"work","priority":"high","needs_reply":true,"read":true,"received_at":"2026-11-24T08:00:00.123Z"}}]}"#.utf8)
        state.accept(try Wire.decoder().decode(ChangePage.self, from: changes))
        try state.persist(file)
        let restored = try LocalState.load(file)
        try check(restored.cursor == 2)
        try check(restored.mailboxes.first?.imapPort == 993)
        try check(restored.clips.first?.perceptionStatus == "corrected")
        try check(restored.pending.first?.id == state.pending.first?.id)
        try check(restored.visibleItems.first?.title == "检查评审材料")
    }

    static func testIMAPHeadersAndQuotedCredentials() throws {
        let text = "Subject: =?UTF-8?B?5rWL6K+V?=\r\nFrom: Someone <test@example.com>\r\nReferences: <first@example.com>\r\n <last@example.com>\r\n\r\n"
        let parsed = MailConnection.headers(Data(text.utf8))
        try check(parsed["subject"] == "测试")
        try check(parsed["references"] == "<first@example.com> <last@example.com>")
        try check(MailConnection.capture(#"<[^<>\s]+>"#, in: "<first@example.com> <last@example.com>") == "<first@example.com>")
        try check(try MailConnection.quoted("xx\"test") == "\"xx\\\"test\"")
        do { _ = try MailConnection.quoted("test\r\nZ2 NOOP"); throw CheckFailed(line: #line) }
        catch MailConnectionError.invalidCredentials {}
        try check(SyncClient.endpoint("http://192.168.1.1:8765") == nil)
        try check(SyncClient.endpoint("http://127.0.0.1:8765") != nil)
    }
}

extension SyncCoreChecks {
    static func testPhoneStorageDoesNotQueueOrReadCloudItems() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = WorkspaceFiles(directory: directory)
        let service = URL(string: "https://sync.example.com")!
        let cloud = files.cloud(root: service, workspace: "demo")
        try check(cloud != files.phone)
        try check(cloud != files.cloud(root: URL(string: "https://other.example.com")!, workspace: "demo"))
        var phone = try WorkspaceFiles.load(files.phone, workspace: WorkspaceFiles.phoneID)
        let todo = Item(kind: .todo, title: "本机事项", status: .open)
        try phone.applyOnPhone(.init(.create, for: todo))
        try phone.persist(files.phone)
        var synced = try WorkspaceFiles.load(cloud, workspace: "demo")
        try check(synced.visibleItems.isEmpty && synced.pending.isEmpty)
        synced.pending = [.init(.create, for: Item(kind: .todo, title: "同步事项", status: .open))]
        try synced.persist(cloud)
        var restored = try WorkspaceFiles.load(files.phone, workspace: WorkspaceFiles.phoneID)
        let initial = try require(restored.items.first)
        try restored.applyOnPhone(.init(.complete, for: initial))
        try restored.persist(files.phone)
        do { try restored.applyOnPhone(.init(.complete, for: initial)); throw CheckFailed(line: #line) }
        catch PhoneWorkspaceError.changedItem {}
        try FileManager.default.removeItem(at: cloud)
        let reopened = try WorkspaceFiles.load(files.phone, workspace: WorkspaceFiles.phoneID)
        try check(reopened.visibleItems.first?.title == todo.title && reopened.visibleItems.first?.status == .done)
        try check(reopened.pending.isEmpty && reopened.lastSync == nil)
        do { _ = try WorkspaceFiles.load(files.phone, workspace: "demo"); throw CheckFailed(line: #line) }
        catch PhoneWorkspaceError.wrongWorkspace {}
    }

    static func testMimeAndKeywordSearch() throws {
        let lines = ["Subject: Re: review", "Content-Type: multipart/mixed; boundary=outside", "",
                     "--outside", "Content-Type: text/plain; name=note.txt", "Content-Disposition: attachment; filename=note.txt", "", "Attachment is not evidence.",
                     "--outside", "Content-Type: multipart/alternative; boundary=\"inside\"", "",
                     "--inside", "Content-Type: text/html; charset=UTF-8", "", "<p>HTML copy</p>",
                     "--inside", "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: quoted-printable", "", "Review is at 3=3A30.=\r\n Bring the budget.",
                     "--inside--", "--outside--", ""]
        let mail = try require(MailMIME.split(Data(lines.joined(separator: "\r\n").utf8)))
        let excerpt = MailMIME.preview(mail.body, fields: mail.fields)
        try check(excerpt == "Review is at 3:30. Bring the budget.")
        let html = "<head><title>Not content</title></head><p>Budget &amp; review<br>at &#x33;:30</p><script>doNotRun()</script><img src=\"https://tracking.example.com/\">"
        try check(MailMIME.preview(Data(html.utf8), fields: ["content-type": "text/html"]) == "Budget & review\nat 3:30")
        var original = clip("one", subject: "Búdget", excerpt: excerpt, time: 100)
        original.summary = "Invented due date"
        let other = clip("two", mailbox: "other", subject: "Agenda", excerpt: "Budget discussion", time: 200)
        try check(MailSearch.results("budget", in: [other, original]).map(\.id) == ["one", "two"])
        try check(MailSearch.results("budget 3:30", in: [original, other]).map(\.id) == ["one"])
        try check(MailSearch.results("budget", in: [original, other], mailbox: "other").map(\.id) == ["two"])
        try check(MailSearch.results("invented", in: [original, other]).isEmpty)
    }

    static func testFollowUpRequiresConfirmationAndRemembersRejection() throws {
        var phone = LocalState(workspace: WorkspaceFiles.phoneID)
        var config = MailboxConfig(); config.preset(.qq); config.address = "sample@qq.com"
        let saved = try phone.configurePhoneMailbox(config)
        let mailbox = try require(saved.id)
        let source = clip("source", mailbox: mailbox, time: 100)
        let wrongSender = clip("wrong", mailbox: mailbox, sender: "Someone <other@example.com>", time: 150)
        phone.mergePhoneInbox([source, wrongSender], mailbox: mailbox)
        var waiting = Item(kind: .waiting, title: "等评审回复", status: .waiting)
        waiting.person = "reviewer@example.com"; waiting.dueAt = Date(timeIntervalSince1970: 30_000)
        waiting.sourceId = source.id; waiting.mailboxId = source.mailboxId; waiting.threadId = source.threadId
        try phone.applyOnPhone(.init(.create, for: waiting))
        try check(phone.items.first?.status == .waiting)
        let reply = clip("reply", mailbox: mailbox, time: 200)
        phone.mergePhoneInbox([reply], mailbox: mailbox)
        let review = try require(phone.items.first)
        try check(review.status == .review && review.candidateId == reply.id)
        try phone.applyOnPhone(.init(.rejectCandidate, for: review))
        phone.mergePhoneInbox([reply], mailbox: mailbox)
        try check(phone.items.first?.status == .waiting)
        let second = clip("second", mailbox: mailbox, time: 300)
        phone.mergePhoneInbox([second], mailbox: mailbox)
        let current = try require(phone.items.first)
        try check(current.status == .review && current.candidateId == second.id)
        try phone.applyOnPhone(.init(.receive, for: current))
        phone.mergePhoneInbox([second], mailbox: mailbox)
        try check(phone.items.first?.status == .received)
        try phone.editPhonePerception(id: source.id, priority: .high, needsReply: true)
        phone.mergePhoneInbox([source], mailbox: mailbox)
        try check(phone.mail.first { $0.id == source.id }?.priority == .high)
    }

    static func testAssistantOnlyAcceptsEvidenceInSelectedMail() throws {
        let mail = MailAssistant.Source(clip("source", excerpt: "The review starts at 15:30."))
        let valid = #"{"answer":"15:30","citations":[{"id":"source","quote":"starts at 15:30"}],"insufficient":false}"#
        try check(try MailAssistant.validateAnswer(valid, sources: [mail]).citations.first?.id == "source")
        for reply in [valid.replacingOccurrences(of: "\"source\"", with: "\"unselected\""), valid.replacingOccurrences(of: "starts at 15:30", with: "starts at 12:30")] {
            do { _ = try MailAssistant.validateAnswer(reply, sources: [mail]); throw CheckFailed(line: #line) }
            catch MailAssistantError.unsupportedEvidence {}
        }
        let refuse = #"{"answer":"Unverified text","citations":[],"insufficient":true}"#
        let refusal = try MailAssistant.validateAnswer(refuse, sources: [mail])
        try check(refusal.insufficient && refusal.citations.isEmpty && !refusal.answer.contains("Unverified text"))
        let profile = try ModelProfile(baseURL: "https://model.example.com/v1/", model: "test-model")
        try check(profile.endpoint.path == "/v1/chat/completions")
        try check((try? ModelProfile(baseURL: "https://model.example.com/v1?token=example", model: "test")) == nil)
        try check((try? ModelProfile(baseURL: "http://model.example.com", model: "test")) == nil)
    }

    static func testIndependentMailRangesAndAutomaticPerception() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let now = start.addingTimeInterval(3_600)
        let profile = try ModelProfile(baseURL: "https://model.example.com/v1", model: "fixture")
        let other = try ModelProfile(baseURL: "https://other.example.com/v1", model: "fixture")
        var config = MailboxConfig()
        config.address = "qa@example.com"; config.imapHost = "imap.example.com"; config.smtpHost = "smtp.example.com"
        var state = LocalState(workspace: WorkspaceFiles.phoneID)
        let id = try require(state.configurePhoneMailbox(config).id)
        let before = clip("before", mailbox: id, excerpt: "Earlier but imported", time: start.timeIntervalSince1970 - 1)
        let edge = clip("edge", mailbox: id, excerpt: "Review by 11:00", time: start.timeIntervalSince1970)
        let latest = clip("latest", mailbox: id, excerpt: "Reply needed", time: now.timeIntervalSince1970)
        let header = clip("header", mailbox: id, time: now.timeIntervalSince1970)
        let future = clip("future", mailbox: id, excerpt: "Incorrect server clock", time: now.timeIntervalSince1970 + 1)
        var policy = PhoneMailPolicy(now: now)
        policy.importFrom = start.addingTimeInterval(-86_400)
        policy.perceptionFrom = start
        try state.setPhoneMailPolicy(policy, mailbox: id, now: now)
        let checkpoint = MailImportCheckpoint(startsAt: policy.importFrom, uidValidity: "7", hasMore: true)
        let history = (1...210).map { clip("history-\($0)", mailbox: id, time: before.receivedAt.timeIntervalSince1970) }
        state.applyPhoneImport(.init(messages: [before, edge, latest, header, future] + history, checkpoint: checkpoint), mailbox: id)
        try check(state.mail.count == 215)
        try check(state.pendingAutomaticPerception(mailbox: id, profile: profile, now: now).isEmpty)

        policy.perceptionModel = profile
        try state.setPhoneMailPolicy(policy, mailbox: id, now: now)
        try check(state.phoneMailCheckpoint(id) == checkpoint)
        try check(state.pendingAutomaticPerception(mailbox: id, profile: profile, now: now).map(\.id) == ["latest", "edge"])
        try check(state.pendingAutomaticPerception(mailbox: id, profile: other, now: now).isEmpty)
        let result = try MailAssistant.validateAssessment(
            #"{"priority":"high","needsReply":true,"category":"工作","summary":"Review today","quote":"Review by 11:00"}"#,
            source: .init(edge)
        )
        try state.editPhonePerception(id: latest.id, priority: .low, needsReply: false)
        try state.applyAutomaticPerception(result, for: latest, profile: profile)
        try state.applyAutomaticPerception(result, for: edge, profile: profile)
        state.mergePhoneInbox([edge, latest], mailbox: id)
        try check(state.mail.first(where: { $0.id == latest.id })?.priority == .low)
        try check(state.mail.first(where: { $0.id == edge.id })?.perceptionStatus == "device")
        try check(state.pendingAutomaticPerception(mailbox: id, profile: profile, now: now).isEmpty)

        for _ in 0..<PhoneMailPolicy.requestsPerHour { try check(state.reserveAutomaticPerception(id, now: now)) }
        let bytes = try Wire.encoder().encode(state)
        var restored = try Wire.decoder().decode(LocalState.self, from: bytes)
        try check(restored.phoneMailPolicy(id) == policy && restored.phoneMailCheckpoint(id) == checkpoint)
        try check(!restored.reserveAutomaticPerception(id, now: now.addingTimeInterval(3_599)))
        try check(restored.reserveAutomaticPerception(id, now: now.addingTimeInterval(3_601)))
        policy.importFrom = policy.importFrom.addingTimeInterval(-86_400)
        policy.perceptionFrom = before.receivedAt
        try restored.setPhoneMailPolicy(policy, mailbox: id, now: now)
        try check(restored.phoneMailCheckpoint(id) == nil)
        try check(restored.pendingAutomaticPerception(mailbox: id, profile: profile, now: now).map(\.id) == ["before"])
    }

    private static func require<T>(_ value: T?, line: Int = #line) throws -> T {
        guard let value else { throw CheckFailed(line: line) }; return value
    }
    private static func clip(_ id: String, mailbox: String = "default", subject: String = "Review", sender: String = "Reviewer <reviewer@example.com>", excerpt: String = "", time: Double = 100) -> Clip {
        Clip(id: id, mailboxId: mailbox, threadId: "review-thread", subject: subject, sender: sender, excerpt: excerpt, summary: nil,
             perceptionReason: nil, perceptionStatus: "unprocessed", category: "", priority: nil,
             needsReply: false, read: true, receivedAt: Date(timeIntervalSince1970: time))
    }
}

extension SyncCoreChecks {
    static func testDeviceReminderTimesAndSnooze() throws {
        let now = Date(timeIntervalSince1970: 86_400)
        var event = Item(kind: .event, title: "Review", status: .open)
        event.startsAt = now.addingTimeInterval(3600)
        let normal = try require(PlannedReminder.make(event, space: "phone", options: .init(), now: now))
        try check(normal.fireAt == now.addingTimeInterval(1800))
        let resumed = try require(PlannedReminder.make(event, space: "phone", options: .init(), now: now.addingTimeInterval(2400)))
        try check(resumed.identifier == normal.identifier && resumed.fireAt == event.startsAt)
        var options = ItemReminderOptions(); options.channel = .alarm
        let alarm = try require(PlannedReminder.make(event, space: "phone", options: options, now: now))
        try check(alarm.identifier != normal.identifier && alarm.alarmID != normal.alarmID)
        try check(PlannedReminder.make(event, space: "other", options: options, now: now)?.alarmID != alarm.alarmID)
        event.status = .cancelled
        try check(PlannedReminder.make(event, space: "phone", options: options, now: now) == nil)

        var todo = Item(kind: .todo, title: "Check files", status: .open)
        todo.dueAt = now.addingTimeInterval(-30)
        let scheduled = try require(PlannedReminder.snoozed(todo, occurrence: try require(todo.dueAt), options: .init(), now: now))
        let snooze = try require(PlannedReminder.make(todo, space: "phone", options: scheduled, now: now))
        try check(snooze.fireAt == now.addingTimeInterval(15 * 60))
        try check(todo.dueAt == now.addingTimeInterval(-30))
        let oldDue = try require(todo.dueAt)
        todo.dueAt = now.addingTimeInterval(3600)
        try check(PlannedReminder.snoozed(todo, occurrence: oldDue, options: scheduled, now: now) == nil)
        try check(PlannedReminder.make(todo, space: "phone", options: scheduled, now: now)?.fireAt == todo.dueAt)
        todo.status = .done
        try check(PlannedReminder.make(todo, space: "phone", options: scheduled, now: now) == nil)
    }

    static func testAgendaNeverClobbersAnExternalEdit() throws {
        var todo = Item(kind: .todo, title: "Original", status: .open)
        let before = try require(AppleAgendaItem.project(todo))
        try check(AgendaDecision.next(wasTracked: false, expected: nil, actual: nil, desired: before, extrasUnchanged: false) == .create)
        let item = todo
        var workspace = LocalState(workspace: WorkspaceFiles.phoneID)
        try workspace.applyOnPhone(.init(.create, for: item))
        todo = try require(workspace.items.first)
        todo.title = "Edited"
        try workspace.editOnPhone(todo)
        let update = try require(workspace.items.first)
        try check(update.title == "Edited" && update.id == item.id && workspace.pending.isEmpty)
        let after = try require(AppleAgendaItem.project(update))
        try check(AgendaDecision.next(wasTracked: true, expected: before, actual: before, desired: after, extrasUnchanged: true) == .update)
        try check(AgendaDecision.next(wasTracked: true, expected: before, actual: before, desired: nil, extrasUnchanged: true) == .remove)
        try check(AgendaDecision.next(wasTracked: true, expected: before, actual: after, desired: nil, extrasUnchanged: true) == .review)
        try check(AgendaDecision.next(wasTracked: true, expected: before, actual: before, desired: after, extrasUnchanged: false) == .review)
        try check(AgendaDecision.next(wasTracked: true, expected: nil, actual: nil, desired: after, extrasUnchanged: true) == .review)
    }
}
