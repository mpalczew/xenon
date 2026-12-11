import Foundation

public struct FileRevision: Hashable, Sendable {
    internal let rawValue: String
    internal init(_ rawValue: String) { self.rawValue = rawValue }
}

public enum FileGitStatus: String, Hashable, Sendable {
    case modified
    case added
    case deleted
    case renamed
    case untracked
    case conflict
}

public struct FileEntry: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case file
        case directory
    }

    public var id: String { path }
    public let path: String
    public let name: String
    public let kind: Kind
    public let byteCount: UInt64?
    public let isHidden: Bool
    public let gitStatus: FileGitStatus?

    public var isDirectory: Bool { kind == .directory }
    public var isMarkdown: Bool { Self.isMarkdownName(name) }

    public init(
        path: String,
        name: String,
        kind: Kind,
        byteCount: UInt64?,
        isHidden: Bool,
        gitStatus: FileGitStatus?
    ) {
        self.path = path
        self.name = name
        self.kind = kind
        self.byteCount = byteCount
        self.isHidden = isHidden
        self.gitStatus = gitStatus
    }

    public static func isMarkdownName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".md") || lower.hasSuffix(".markdown") || lower.hasSuffix(".mdx")
    }
}

public struct FileListing: Hashable, Sendable {
    public let directory: String
    public let entries: [FileEntry]
    public let isTruncated: Bool

    public init(directory: String, entries: [FileEntry], isTruncated: Bool) {
        self.directory = directory
        self.entries = entries
        self.isTruncated = isTruncated
    }
}

public struct RawHostFile: Sendable {
    public let data: Data
    public let mimeType: String
    public let textEncodingName: String?

    public init(data: Data, mimeType: String, textEncodingName: String? = nil) {
        self.data = data
        self.mimeType = mimeType
        self.textEncodingName = textEncodingName
    }
}

public struct WorkspaceFile: Hashable, Sendable {
    public let workspaceID: WorkspaceID
    public let path: String
    public let name: String
    public let content: String
    public let revision: FileRevision
    public let byteCount: UInt64
    public let modifiedAt: Date?
    public let isReadOnly: Bool

    public var isMarkdown: Bool { FileEntry.isMarkdownName(name) }

    public init(
        workspaceID: WorkspaceID,
        path: String,
        name: String,
        content: String,
        revision: FileRevision,
        byteCount: UInt64,
        modifiedAt: Date?,
        isReadOnly: Bool
    ) {
        self.workspaceID = workspaceID
        self.path = path
        self.name = name
        self.content = content
        self.revision = revision
        self.byteCount = byteCount
        self.modifiedAt = modifiedAt
        self.isReadOnly = isReadOnly
    }
}

public struct FileConflict: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        case modifiedOnDisk
        case deletedOnDisk
        case alreadyExists
    }

    public let reason: Reason
    public let diskFile: WorkspaceFile?

    public init(reason: Reason, diskFile: WorkspaceFile?) {
        self.reason = reason
        self.diskFile = diskFile
    }
}

public enum FileOperation: Hashable, Sendable {
    case mkdir(path: String)
    case rename(from: String, to: String)
    case delete(path: String)
}
