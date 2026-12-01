import Foundation
import Observation

@MainActor
@Observable
public final class WorkspaceDocument: Identifiable {
    public enum LoadState: Equatable, Sendable {
        case idle
        case loading
        case loaded
        case preview(URL)
        case failed(String)
    }

    public enum SaveResult: Equatable, Sendable {
        case saved
        case conflict(FileConflict)
        case failed(String)
    }

    public nonisolated var id: String { "\(workspaceID.rawValue):\(path)" }
    public let workspaceID: WorkspaceID
    public let path: String
    public var name: String { loaded?.name ?? (path as NSString).lastPathComponent }
    public var isMarkdown: Bool { loaded?.isMarkdown ?? FileEntry.isMarkdownName(path) }
    public var isHTML: Bool {
        let lower = path.lowercased()
        return lower.hasSuffix(".html") || lower.hasSuffix(".htm")
    }

    public private(set) var state: LoadState = .idle
    public private(set) var loaded: WorkspaceFile?
    public private(set) var loadGeneration: Int = 0
    public private(set) var isSaving: Bool = false
    public private(set) var conflict: FileConflict?
    public private(set) var lastSavedAt: Date?

    public var text: String = ""

    public var isDirty: Bool {
        guard let loaded else { return false }
        return text != loaded.content
    }

    public var isReadOnly: Bool { loaded?.isReadOnly ?? false }

    private let hostID: HostID
    private weak var session: XenonSession?

    internal init(
        hostID: HostID,
        workspaceID: WorkspaceID,
        path: String,
        session: XenonSession,
        initial: WorkspaceFile? = nil
    ) {
        self.hostID = hostID
        self.workspaceID = workspaceID
        self.path = path
        self.session = session
        if let initial {
            self.loaded = initial
            self.text = initial.content
            self.state = .loaded
            self.loadGeneration = 1
        }
    }

    public func load() async {
        guard let session else {
            state = .failed("Session closed.")
            return
        }
        state = .loading
        conflict = nil
        do {
            let file = try await session.readFile(hostID: hostID, workspaceID: workspaceID, path: path)
            loaded = file
            text = file.content
            state = .loaded
            loadGeneration += 1
        } catch .binaryFile {
            do {
                let url = try await session.downloadRawFile(hostID: hostID, workspaceID: workspaceID, path: path)
                loaded = nil
                text = ""
                state = .preview(url)
            } catch {
                state = .failed(error.localizedDescription)
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    public func refreshFromDisk() async {
        guard state == .loaded, let current = loaded, let session else { return }
        do {
            let fresh = try await session.readFile(hostID: hostID, workspaceID: workspaceID, path: path)
            if fresh.revision == current.revision { return }
            if !isDirty {
                loaded = fresh
                text = fresh.content
                conflict = nil
                loadGeneration += 1
            } else {
                conflict = FileConflict(reason: .modifiedOnDisk, diskFile: fresh)
            }
        } catch .server(let msg) where msg == "not found" {
            conflict = FileConflict(reason: .deletedOnDisk, diskFile: nil)
        } catch {
            // Keep current buffer intact on transient network failure.
        }
    }

    @discardableResult
    public func save() async -> SaveResult {
        guard let current = loaded else { return .failed("File not loaded.") }
        if !isDirty && conflict == nil { return .saved }
        return await write(mode: .match(current.revision))
    }

    @discardableResult
    public func overwriteDisk() async -> SaveResult {
        await write(mode: .force)
    }

    public func reloadDiscardingChanges() async {
        if let disk = conflict?.diskFile {
            loaded = disk
            text = disk.content
            conflict = nil
            state = .loaded
            loadGeneration += 1
            return
        }
        await load()
    }

    private func write(mode: InternalWriteMode) async -> SaveResult {
        guard !isSaving else { return .failed("Save already in progress.") }
        guard let session else { return .failed("Session closed.") }
        let snapshotText = text
        isSaving = true
        defer { isSaving = false }
        do {
            let result = try await session.writeFile(
                hostID: hostID,
                workspaceID: workspaceID,
                path: path,
                content: snapshotText,
                mode: mode
            )
            switch result {
            case .saved(let revision, let byteCount, let modifiedAt):
                loaded = WorkspaceFile(
                    workspaceID: workspaceID,
                    path: path,
                    name: name,
                    content: snapshotText,
                    revision: revision,
                    byteCount: byteCount,
                    modifiedAt: modifiedAt,
                    isReadOnly: false
                )
                conflict = nil
                lastSavedAt = Date()
                return .saved
            case .conflict(let found):
                conflict = found
                return .conflict(found)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

internal enum InternalWriteMode: Sendable {
    case match(FileRevision)
    case createNew
    case force
}

internal enum InternalWriteResult: Sendable {
    case saved(revision: FileRevision, byteCount: UInt64, modifiedAt: Date?)
    case conflict(FileConflict)
}
