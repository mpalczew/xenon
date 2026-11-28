import Foundation

public struct WorkspaceID: Hashable, Codable, Sendable {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
}

public struct TabID: Hashable, Codable, Sendable {
    public let rawValue: UInt64
    public init(_ rawValue: UInt64) { self.rawValue = rawValue }
}

public struct WorklistItemID: Hashable, Codable, Sendable {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
}

public struct WorklistGroupID: Hashable, Codable, Sendable {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
}

public enum ActivityDot: String, Hashable, Sendable {
    case working
    case attention
}

public struct Workspace: Identifiable, Hashable, Sendable {
    public let id: WorkspaceID
    public let name: String
    public let isOpen: Bool
    public let rootPath: String
    public let dot: ActivityDot?
    public let terminalCount: Int

    public init(
        id: WorkspaceID,
        name: String,
        isOpen: Bool,
        rootPath: String,
        dot: ActivityDot?,
        terminalCount: Int
    ) {
        self.id = id
        self.name = name
        self.isOpen = isOpen
        self.rootPath = rootPath
        self.dot = dot
        self.terminalCount = terminalCount
    }

    public func withDot(_ dot: ActivityDot?) -> Workspace {
        Workspace(
            id: id,
            name: name,
            isOpen: isOpen,
            rootPath: rootPath,
            dot: dot,
            terminalCount: terminalCount
        )
    }
}

public struct TerminalTab: Identifiable, Hashable, Sendable {
    public var id: TabID { tabID }
    public let tabID: TabID
    public let title: String?
    public let cwd: String
    public let dot: ActivityDot?

    public init(tabID: TabID, title: String?, cwd: String, dot: ActivityDot?) {
        self.tabID = tabID
        self.title = title
        self.cwd = cwd
        self.dot = dot
    }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        let last = (cwd as NSString).lastPathComponent
        return last.isEmpty ? "Terminal \(tabID.rawValue)" : last
    }

    public func withDot(_ dot: ActivityDot?) -> TerminalTab {
        TerminalTab(tabID: tabID, title: title, cwd: cwd, dot: dot)
    }
}

public struct TerminalSelection: Hashable, Codable, Sendable {
    public let workspaceID: WorkspaceID
    public let tabID: TabID

    public init(workspaceID: WorkspaceID, tabID: TabID) {
        self.workspaceID = workspaceID
        self.tabID = tabID
    }
}

public struct WorkspaceTask: Identifiable, Hashable, Sendable {
    public var id: String { label }
    public let label: String
    public let detail: String?
    public let command: String
    public let group: String?
    public let isDefault: Bool
    public let unsupportedReason: String?

    public init(
        label: String,
        detail: String?,
        command: String,
        group: String?,
        isDefault: Bool,
        unsupportedReason: String?
    ) {
        self.label = label
        self.detail = detail
        self.command = command
        self.group = group
        self.isDefault = isDefault
        self.unsupportedReason = unsupportedReason
    }
}

public struct TaskPrompt: Identifiable, Hashable, Sendable {
    public struct Option: Identifiable, Hashable, Sendable {
        public var id: String { value }
        public let label: String
        public let value: String

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    public enum Kind: Hashable, Sendable {
        case text(isSecret: Bool, defaultValue: String?)
        case pick(options: [Option], defaultValue: String?)
    }

    public var id: UInt64 { token }
    public let token: UInt64
    public let fieldID: String
    public let description: String
    public let kind: Kind

    public init(token: UInt64, fieldID: String, description: String, kind: Kind) {
        self.token = token
        self.fieldID = fieldID
        self.description = description
        self.kind = kind
    }
}

public struct TaskStarted: Hashable, Sendable {
    public let workspaceID: WorkspaceID
    public let label: String
    public let tabID: TabID

    public init(workspaceID: WorkspaceID, label: String, tabID: TabID) {
        self.workspaceID = workspaceID
        self.label = label
        self.tabID = tabID
    }
}

public struct Worklist: Hashable, Sendable {
    public let groups: [WorklistGroup]
    public let notice: String?
    public let undoToken: UInt64?

    public init(groups: [WorklistGroup], notice: String?, undoToken: UInt64?) {
        self.groups = groups
        self.notice = notice
        self.undoToken = undoToken
    }
}

public struct WorklistGroup: Identifiable, Hashable, Sendable {
    public var id: WorklistGroupID { place }
    public let place: WorklistGroupID
    public let label: String
    public let items: [WorklistItem]

    public init(place: WorklistGroupID, label: String, items: [WorklistItem]) {
        self.place = place
        self.label = label
        self.items = items
    }
}

public struct WorklistItem: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case note
        case task(done: Bool)
    }

    public let id: WorklistItemID
    public let title: String
    public let details: String
    public let status: Status
    public let isEditable: Bool

    public init(id: WorklistItemID, title: String, details: String, status: Status, isEditable: Bool) {
        self.id = id
        self.title = title
        self.details = details
        self.status = status
        self.isEditable = isEditable
    }
}

public enum WorklistAction: Sendable {
    case setDone(itemID: WorklistItemID, done: Bool)
    case add(place: WorklistGroupID, title: String)
    case remove(itemID: WorklistItemID)
    case undo(token: UInt64)
}

public enum ClosedNotice: Hashable, Sendable {
    case tabClosed
    case revoked
    case serverStopping
}

public enum ConnectionState: Hashable, Sendable {
    case disconnected
    case connecting
    case connected(serverBuild: String)
    case reconnecting(attempt: Int)
    case revoked
    case serverStopped
}

public enum AppearanceMode: String, Codable, CaseIterable, Sendable {
    case system
    case dark
    case light
    case host

    public var label: String {
        switch self {
        case .system: "Auto"
        case .dark: "Dark"
        case .light: "Light"
        case .host: "Host"
        }
    }
}

public enum RemoteError: Error, LocalizedError, Sendable, Equatable {
    case notConnected
    case unauthorized
    case pairingRejected
    case rateLimited
    case invalidImage(String)
    case server(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: "Not connected to a Xenon host."
        case .unauthorized: "Device authorization was revoked. Pair again."
        case .pairingRejected: "Pairing code was not recognized or expired."
        case .rateLimited: "Too many pairing attempts. Wait a moment and try again."
        case .invalidImage(let msg): msg
        case .server(let msg): msg
        case .network(let msg): msg
        }
    }
}
