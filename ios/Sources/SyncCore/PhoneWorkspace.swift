import CryptoKit
import Foundation

public enum PhoneWorkspaceError: LocalizedError {
    case invalidItem, changedItem, invalidMailbox, duplicateMailbox, wrongWorkspace, unavailableMail, invalidMailRange

    public var errorDescription: String? {
        switch self {
        case .invalidItem: "请检查事项的标题、时间或关联邮件。"
        case .changedItem: "事项已经更新，请返回列表后重试。"
        case .invalidMailbox: "请检查邮箱地址、服务器主机名和端口。"
        case .duplicateMailbox: "这个邮箱已经添加，请从账号列表进入。"
        case .wrongWorkspace: "本机资料与当前工作区不匹配。"
        case .unavailableMail: "这封邮件目前不在缓存中。"
        case .invalidMailRange: "导入或感知的起始日期不能晚于今天。"
        }
    }
}

public struct WorkspaceFiles {
    public static let phoneID = "phone-local"
    public let directory: URL
    public init(directory: URL) { self.directory = directory }
    public var phone: URL { directory.appendingPathComponent("phone-local.json") }
    public func cloud(root: URL, workspace: String) -> URL {
        let key = SHA256.hash(data: Data("\(root.absoluteString)|\(workspace)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("sync-\(key).json")
    }
    public static func load(_ file: URL, workspace: String) throws -> LocalState {
        do {
            let state = try LocalState.load(file)
            guard state.workspace == workspace else { throw PhoneWorkspaceError.wrongWorkspace }
            return state
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return LocalState(workspace: workspace)
        }
    }
}

public struct PhoneMailPolicy: Codable, Equatable {
    public var importFrom: Date
    public var perceptionFrom: Date
    public var perceptionModel: ModelProfile?
    public static let requestsPerHour = 20

    public init(now: Date = .now, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        importFrom = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        perceptionFrom = today
    }
}

extension LocalState {
    public var isPhone: Bool { workspace == WorkspaceFiles.phoneID }
    public var mail: [Clip] {
        let downloaded = Dictionary((phoneInbox ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let sharedIDs = Set(clips.map(\.id))
        return clips.map { shared in
            guard let device = downloaded[shared.id] else { return shared }
            var value = shared
            if !device.excerpt.isEmpty { value.excerpt = device.excerpt }
            value.read = device.read
            if let priority = device.priority { value.priority = priority }
            if device.perceptionStatus == "corrected" || device.perceptionStatus == "device" {
                value.needsReply = device.needsReply
                value.summary = device.summary ?? shared.summary
                value.perceptionReason = device.perceptionReason ?? shared.perceptionReason
                value.perceptionStatus = device.perceptionStatus
                if !device.category.isEmpty { value.category = device.category }
            }
            return value
        } + downloaded.values.filter { !sharedIDs.contains($0.id) }
    }

    public mutating func applyOnPhone(_ operation: SyncOperation) throws {
        guard isPhone else { throw PhoneWorkspaceError.wrongWorkspace }
        let previous = items.first { $0.id == operation.itemId }
        guard (previous?.revision ?? 0) == operation.baseRevision,
              (operation.action == .create) == (previous == nil),
              var next = operation.overlay(previous) else { throw PhoneWorkspaceError.changedItem }
        switch operation.action {
        case .create:
            guard !next.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, next.title.count <= 240,
                  next.location.count <= 240, next.candidateId == nil, next.proposedStart == nil else { throw PhoneWorkspaceError.invalidItem }
            if let sourceID = next.sourceId {
                guard let source = mail.first(where: { $0.id == sourceID }),
                      source.mailboxId == next.mailboxId, source.threadId == next.threadId else { throw PhoneWorkspaceError.invalidItem }
            }
            if next.kind == .waiting {
                guard next.status == .waiting, next.dueAt != nil, !next.person.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      next.person.count <= 180, next.sourceId != nil else { throw PhoneWorkspaceError.invalidItem }
            } else {
                guard next.status == .open else { throw PhoneWorkspaceError.invalidItem }
            }
        case .complete:
            guard previous?.kind == .todo, previous?.status == .open else { throw PhoneWorkspaceError.changedItem }
        case .reopen:
            guard previous?.kind == .todo, previous?.status == .done else { throw PhoneWorkspaceError.changedItem }
        case .reschedule:
            guard previous?.kind == .event, previous?.status == .open else { throw PhoneWorkspaceError.changedItem }
        case .receive:
            guard next.kind == .waiting, let status = previous?.status, [.waiting, .review].contains(status) else { throw PhoneWorkspaceError.changedItem }
        case .cancel:
            guard let status = previous?.status, [.open, .waiting, .review].contains(status) else { throw PhoneWorkspaceError.changedItem }
        case .rejectCandidate:
            guard previous?.kind == .waiting, previous?.status == .review, let candidate = previous?.candidateId else { throw PhoneWorkspaceError.changedItem }
            var rejected = rejectedReplies ?? [:]
            rejected[next.id, default: []].append(candidate)
            rejectedReplies = rejected
        case .acceptMove, .ignoreMove:
            throw PhoneWorkspaceError.invalidItem
        }
        if next.kind == .event {
            guard let start = next.startsAt, next.endsAt.map({ $0 > start }) != false else { throw PhoneWorkspaceError.invalidItem }
        }
        next.revision += 1
        update(next)
        if operation.action == .create || operation.action == .rejectCandidate { detectReplies() }
    }

    public mutating func editOnPhone(_ draft: Item) throws {
        guard isPhone, var current = items.first(where: { $0.id == draft.id }), current.revision == draft.revision,
              current.kind == draft.kind, [.open, .waiting, .review].contains(current.status) else {
            throw PhoneWorkspaceError.changedItem
        }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 240 else { throw PhoneWorkspaceError.invalidItem }
        current.title = title
        switch current.kind {
        case .event:
            guard let start = draft.startsAt, draft.endsAt.map({ $0 > start }) != false, draft.location.count <= 240 else { throw PhoneWorkspaceError.invalidItem }
            current.startsAt = start; current.endsAt = draft.endsAt; current.location = draft.location
        case .todo:
            current.dueAt = draft.dueAt
        case .waiting:
            let person = draft.person.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !person.isEmpty, person.count <= 180, let due = draft.dueAt else { throw PhoneWorkspaceError.invalidItem }
            if current.person != person {
                current.status = .waiting; current.candidateId = nil
            }
            current.person = person; current.dueAt = due
        }
        current.revision += 1
        update(current)
        if current.kind == .waiting { detectReplies() }
    }

    public mutating func configurePhoneMailbox(_ input: MailboxConfig) throws -> MailboxConfig {
        guard isPhone else { throw PhoneWorkspaceError.wrongWorkspace }
        var config = try input.validated()
        let old = mailboxes.first { $0.id == config.id }
        guard (old == nil) == (config.id == nil), (old?.revision ?? 0) == config.revision else { throw PhoneWorkspaceError.invalidMailbox }
        guard !mailboxes.contains(where: { $0.id != config.id && $0.address.caseInsensitiveCompare(config.address) == .orderedSame }) else {
            throw PhoneWorkspaceError.duplicateMailbox
        }
        if let old, !old.sameInbox(as: config) { removeInbox(mailbox: old.id) }
        config.id = config.id ?? "phone-mailbox:" + UUID().uuidString.lowercased()
        config.revision += 1
        updateMailbox(config)
        return config
    }

    public mutating func removePhoneMailbox(_ config: MailboxConfig) throws {
        guard isPhone, config.id != nil, mailboxes.contains(config) else { throw PhoneWorkspaceError.invalidMailbox }
        deleteMailbox(id: config.id)
        removeInbox(mailbox: config.id)
        if let id = config.id {
            phoneMailPolicies?[id] = nil
            phoneMailRequests?[id] = nil
        }
    }

    public mutating func removeInbox(mailbox: String?) {
        phoneInbox?.removeAll { $0.mailboxId == mailbox }
        if let mailbox { phoneMailCheckpoints?[mailbox] = nil }
        // A vanished candidate is not evidence of completion. Keep the follow-up open.
        if isPhone {
            let available = Set((phoneInbox ?? []).map(\.id))
            for index in items.indices where items[index].status == .review {
                if let candidate = items[index].candidateId, !available.contains(candidate) {
                    items[index].candidateId = nil
                    items[index].status = .waiting
                    items[index].revision += 1
                }
            }
        }
    }

    public mutating func mergePhoneInbox(_ incoming: [Clip], mailbox: String) {
        let old = phoneInbox ?? []
        var merged = Dictionary(old.filter { $0.mailboxId == mailbox }.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for var message in incoming where message.mailboxId == mailbox {
            if let existing = merged[message.id] {
                if message.excerpt.isEmpty { message.excerpt = existing.excerpt }
                message.priority = existing.priority; message.needsReply = existing.needsReply
                message.summary = existing.summary; message.perceptionStatus = existing.perceptionStatus
                message.perceptionReason = existing.perceptionReason; message.category = existing.category
            }
            merged[message.id] = message
        }
        let pinned = Set(items.flatMap { [$0.sourceId, $0.candidateId].compactMap { $0 } })
        let ordered = merged.values.sorted { $0.receivedAt == $1.receivedAt ? $0.id < $1.id : $0.receivedAt > $1.receivedAt }
        phoneInbox = old.filter { $0.mailboxId != mailbox } + ordered.enumerated().compactMap { offset, message in
            isPhone || offset < 200 || pinned.contains(message.id) ? message : nil
        }
        if isPhone { detectReplies() }
    }

    public func phoneMailPolicy(_ mailbox: String?) -> PhoneMailPolicy? {
        mailbox.flatMap { phoneMailPolicies?[$0] }
    }

    public mutating func setPhoneMailPolicy(_ policy: PhoneMailPolicy, mailbox: String, now: Date = .now) throws {
        guard isPhone, mailboxes.contains(where: { $0.id == mailbox }) else { throw PhoneWorkspaceError.invalidMailbox }
        guard policy.importFrom <= now, policy.perceptionFrom <= now else { throw PhoneWorkspaceError.invalidMailRange }
        if phoneMailPolicies?[mailbox]?.importFrom != policy.importFrom { phoneMailCheckpoints?[mailbox] = nil }
        if phoneMailPolicies == nil { phoneMailPolicies = [:] }
        phoneMailPolicies?[mailbox] = policy
    }

    public func phoneMailCheckpoint(_ mailbox: String) -> MailImportCheckpoint? { phoneMailCheckpoints?[mailbox] }

    public mutating func applyPhoneImport(_ batch: MailImportBatch, mailbox: String) {
        if !batch.messages.isEmpty { mergePhoneInbox(batch.messages, mailbox: mailbox) }
        if phoneMailCheckpoints == nil { phoneMailCheckpoints = [:] }
        phoneMailCheckpoints?[mailbox] = batch.checkpoint
    }

    public func automaticPerceptionEligible(_ clip: Clip, profile: ModelProfile, now: Date = .now) -> Bool {
        guard isPhone, let policy = phoneMailPolicies?[clip.mailboxId], policy.perceptionModel == profile else { return false }
        return clip.receivedAt >= policy.perceptionFrom && clip.receivedAt <= now &&
            (clip.perceptionStatus == nil || clip.perceptionStatus == "unprocessed") &&
            clip.priority == nil && !clip.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func pendingAutomaticPerception(mailbox: String, profile: ModelProfile, now: Date = .now) -> [Clip] {
        (phoneInbox ?? []).filter { $0.mailboxId == mailbox && automaticPerceptionEligible($0, profile: profile, now: now) }
            .sorted { $0.receivedAt == $1.receivedAt ? $0.id < $1.id : $0.receivedAt > $1.receivedAt }
    }

    public func automaticPerceptionRequestsLeft(_ mailbox: String, now: Date = .now) -> Int {
        max(0, PhoneMailPolicy.requestsPerHour - automaticPerceptionRequests(mailbox, now: now).count)
    }

    private func automaticPerceptionRequests(_ mailbox: String, now: Date) -> [Date] {
        (phoneMailRequests?[mailbox] ?? []).filter { $0 > now.addingTimeInterval(-3600) }
    }

    public mutating func reserveAutomaticPerception(_ mailbox: String, now: Date = .now) -> Bool {
        guard isPhone else { return false }
        let recent = automaticPerceptionRequests(mailbox, now: now)
        guard recent.count < PhoneMailPolicy.requestsPerHour else { return false }
        if phoneMailRequests == nil { phoneMailRequests = [:] }
        phoneMailRequests?[mailbox] = recent + [now]
        return true
    }

    public mutating func applyAutomaticPerception(_ assessment: MailAssessment?, for source: Clip, profile: ModelProfile) throws {
        guard let index = phoneInbox?.firstIndex(where: { $0.id == source.id }), let current = phoneInbox?[index],
              current.excerpt == source.excerpt, automaticPerceptionEligible(current, profile: profile) else { return }
        if let assessment {
            try editPhonePerception(id: source.id, priority: assessment.priority, needsReply: assessment.needsReply, proposal: assessment)
        } else {
            phoneInbox?[index].perceptionStatus = "auto_failed"
        }
    }

    public mutating func editPhonePerception(id: String, priority: MailPriority, needsReply: Bool, proposal: MailAssessment? = nil) throws {
        guard let index = phoneInbox?.firstIndex(where: { $0.id == id }) else { throw PhoneWorkspaceError.unavailableMail }
        phoneInbox?[index].priority = priority
        phoneInbox?[index].needsReply = needsReply
        phoneInbox?[index].perceptionStatus = proposal == nil ? "corrected" : "device"
        if let proposal {
            phoneInbox?[index].summary = proposal.summary
            phoneInbox?[index].perceptionReason = proposal.quote
            phoneInbox?[index].category = proposal.category
        }
    }

    private mutating func detectReplies() {
        let inbox = phoneInbox ?? []
        let byID = Dictionary(inbox.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let byThread = Dictionary(grouping: inbox, by: \.threadId)
        for index in items.indices where items[index].kind == .waiting && items[index].status == .waiting {
            let item = items[index]
            guard let sourceId = item.sourceId, let source = byID[sourceId], let thread = item.threadId,
                  let person = MailboxConfig.mailAddress(in: item.person) else { continue }
            let rejected = Set(rejectedReplies?[item.id] ?? [])
            let candidate = byThread[thread]?.filter {
                $0.id != sourceId && $0.mailboxId == item.mailboxId && $0.receivedAt > source.receivedAt &&
                MailboxConfig.mailAddress(in: $0.sender) == person && !rejected.contains($0.id)
            }.min { $0.receivedAt == $1.receivedAt ? $0.id < $1.id : $0.receivedAt < $1.receivedAt }
            if let candidate {
                items[index].candidateId = candidate.id
                items[index].status = .review
                items[index].revision += 1
            }
        }
    }
}

extension MailboxConfig {
    public func validated() throws -> MailboxConfig {
        var copy = self
        copy.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.imapHost = imapHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        copy.smtpHost = smtpHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = #"^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$"#
        guard Self.mailAddress(in: copy.address) == copy.address.lowercased(), copy.address.utf8.count <= 254,
              copy.imapHost.count <= 253, copy.smtpHost.count <= 253,
              copy.imapHost.range(of: host, options: .regularExpression) != nil,
              copy.smtpHost.range(of: host, options: .regularExpression) != nil,
              (1...65535).contains(copy.imapPort), (1...65535).contains(copy.smtpPort) else { throw PhoneWorkspaceError.invalidMailbox }
        return copy
    }
    public func sameInbox(as other: MailboxConfig) -> Bool {
        address == other.address && imapHost == other.imapHost && imapPort == other.imapPort && imapTls == other.imapTls
    }
    public static func mailAddress(in text: String) -> String? {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = MailConnection.capture(#"<([^<>]+)>\s*$"#, in: source) ?? source
        guard candidate.range(of: #"^[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-z0-9.-]+\.[a-z0-9-]+$"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        return candidate.lowercased()
    }
}

public enum MailSearch {
    public static func results(_ query: String, in clips: [Clip], mailbox: String = "") -> [Clip] {
        let terms = Set(query.split(whereSeparator: \.isWhitespace).map(String.init))
        guard !terms.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return clips.compactMap { clip -> (clip: Clip, score: Int)? in
            guard mailbox.isEmpty || clip.mailboxId == mailbox else { return nil }
            var score = 0
            for term in terms {
                let hit: Int
                if clip.subject.range(of: term, options: options) != nil { hit = 6 }
                else if clip.sender.range(of: term, options: options) != nil { hit = 4 }
                else if clip.excerpt.range(of: term, options: options) != nil { hit = 2 }
                else { return nil }
                score += hit
            }
            return (clip, score)
        }.sorted { left, right in
            if left.score != right.score { return left.score > right.score }
            if left.clip.receivedAt != right.clip.receivedAt { return left.clip.receivedAt > right.clip.receivedAt }
            return left.clip.id < right.clip.id
        }.map(\.clip)
    }
}
