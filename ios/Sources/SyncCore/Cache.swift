import Foundation

public struct LocalState: Codable {
    public var workspace: String
    public var epoch: String?
    public var cursor = 0
    public var items: [Item] = []
    public var clips: [Clip] = []
    public var phoneInbox: [Clip]?
    var phoneMailPolicies: [String: PhoneMailPolicy]?
    var phoneMailCheckpoints: [String: MailImportCheckpoint]?
    var phoneMailRequests: [String: [Date]]?
    var deviceReminders: [String: ItemReminderOptions]?
    var rejectedReplies: [String: [String]]?
    private var mailboxCache: [MailboxConfig]?
    public var mailboxes: [MailboxConfig] { mailboxCache ?? [] }
    public var pending: [SyncOperation] = []
    public var lastSync: Date?

    public init(workspace: String) { self.workspace = workspace }
    public mutating func accept(_ snapshot: Snapshot) {
        workspace = snapshot.workspace; epoch = snapshot.epoch; cursor = snapshot.cursor
        items = snapshot.items; clips = snapshot.clips; mailboxCache = snapshot.mailboxes
    }
    public mutating func accept(_ page: ChangePage) {
        epoch = page.epoch; cursor = page.cursor
        for change in page.changes {
            switch change {
            case let .item(item): update(item)
            case let .mailbox(config): updateMailbox(config)
            case let .clip(clip): clips.removeAll { $0.id == clip.id }; clips.append(clip)
            }
        }
    }
    public mutating func updateMailbox(_ config: MailboxConfig) {
        var entries = mailboxes
        if let old = entries.first(where: { $0.id == config.id }), old.revision > config.revision { return }
        entries.removeAll { $0.id == config.id }; entries.append(config)
        mailboxCache = entries.sorted { $0.address < $1.address }
    }
    mutating func deleteMailbox(id: String?) { mailboxCache?.removeAll { $0.id == id } }
    public mutating func update(_ item: Item) {
        if items.first(where: { $0.id == item.id })?.revision ?? 0 > item.revision { return }
        items.removeAll { $0.id == item.id }; items.append(item)
    }
    public var visibleItems: [Item] {
        var values = items
        for op in pending {
            let current = values.first { $0.id == op.itemId }
            guard let overlay = op.overlay(current) else { continue }
            values.removeAll { $0.id == op.itemId }; values.append(overlay)
        }
        return values
    }
    public static func load(_ file: URL) throws -> LocalState { try Wire.decoder().decode(Self.self, from: Data(contentsOf: file)) }
    public func persist(_ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        var protectedURL = file.deletingLastPathComponent()
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try protectedURL.setResourceValues(values)
        #endif
        try Wire.encoder().encode(self).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
