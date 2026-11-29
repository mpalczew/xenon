import SwiftUI
import UIKit
import XenonClient

struct FileTreeView: View {
    let session: XenonSession
    let workspace: Workspace
    let activeFilePath: String?
    let onOpenFile: (String) -> Void
    let onSendPathToTerminal: (String) -> Void
    let onDeletedPath: (String) -> Void
    let onRenamedPath: (String, String) -> Void

    @State private var searchQuery = ""
    @State private var searchResults: [FileEntry] = []
    @State private var includeHidden = false
    @State private var expandedDirs: Set<String> = [""]
    @State private var childrenByDir: [String: [FileEntry]] = [:]
    @State private var loadingDirs: Set<String> = []
    @State private var errorMessage: String?

    @State private var promptAction: TreePrompt?
    @State private var promptInput = ""
    @State private var deleteTarget: FileEntry?

    private enum TreePrompt: Identifiable {
        case newFile(parentDir: String)
        case newFolder(parentDir: String)
        case rename(entry: FileEntry)

        var id: String {
            switch self {
            case .newFile(let dir): "newFile:\(dir)"
            case .newFolder(let dir): "newFolder:\(dir)"
            case .rename(let e): "rename:\(e.path)"
            }
        }

        var title: String {
            switch self {
            case .newFile: "New File"
            case .newFolder: "New Folder"
            case .rename: "Rename"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            if let errorMessage, childrenByDir[""]?.isEmpty ?? true {
                ContentUnavailableView(
                    "Unable to Load Files",
                    systemImage: "folder.badge.questionmark",
                    description: Text(errorMessage)
                )
            } else if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchList
            } else {
                treeList
            }
        }
        .task(id: "\(workspace.id.rawValue):\(includeHidden)") {
            childrenByDir = [:]
            expandedDirs = [""]
            await loadDirectory("")
        }
        .task(id: "\(workspace.id.rawValue):\(searchQuery):\(includeHidden)") {
            let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                searchResults = []
                return
            }
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            do {
                searchResults = try await session.searchFiles(
                    workspaceID: workspace.id,
                    query: trimmed,
                    includeHidden: includeHidden
                )
            } catch {
                session.showToast(error.localizedDescription)
            }
        }
        .alert(
            promptAction?.title ?? "",
            isPresented: Binding(
                get: { promptAction != nil },
                set: { if !$0 { promptAction = nil } }
            )
        ) {
            TextField("Name or relative path", text: $promptInput)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) { promptAction = nil }
            Button("Confirm") {
                if let action = promptAction {
                    let value = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    promptAction = nil
                    Task { await commitPrompt(action, input: value) }
                }
            }
        }
        .confirmationDialog(
            "Delete \(deleteTarget?.name ?? "")?",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = deleteTarget {
                Button("Delete", role: .destructive) {
                    deleteTarget = nil
                    Task { await performDelete(target) }
                }
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField("Find file…", text: $searchQuery)
                    .font(.subheadline)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))

            Menu {
                Button {
                    promptInput = ""
                    promptAction = .newFile(parentDir: "")
                } label: {
                    Label("New File…", systemImage: "doc.badge.plus")
                }
                Button {
                    promptInput = ""
                    promptAction = .newFolder(parentDir: "")
                } label: {
                    Label("New Folder…", systemImage: "folder.badge.plus")
                }
                Divider()
                Button {
                    includeHidden.toggle()
                } label: {
                    Label(
                        includeHidden ? "Hide Ignored & Dotfiles" : "Show Ignored & Dotfiles",
                        systemImage: includeHidden ? "eye.slash" : "eye"
                    )
                }
                Button {
                    Task { await refreshExpanded() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var searchList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if searchResults.isEmpty {
                    Text("No matching files")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(16)
                } else {
                    ForEach(searchResults) { entry in
                        entryRow(entry, depth: 0, showFullPath: true)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
    }

    private var treeList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(flattenedRows(), id: \.entry.id) { item in
                    entryRow(item.entry, depth: item.depth, showFullPath: false)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .refreshable { await refreshExpanded() }
    }

    private struct FlatRow {
        let entry: FileEntry
        let depth: Int
    }

    private func flattenedRows() -> [FlatRow] {
        var out: [FlatRow] = []
        func walk(dir: String, depth: Int) {
            for entry in childrenByDir[dir] ?? [] {
                out.append(FlatRow(entry: entry, depth: depth))
                if entry.isDirectory && expandedDirs.contains(entry.path) {
                    walk(dir: entry.path, depth: depth + 1)
                }
            }
        }
        walk(dir: "", depth: 0)
        return out
    }

    private func entryRow(_ entry: FileEntry, depth: Int, showFullPath: Bool) -> some View {
        let isSelected = !entry.isDirectory && activeFilePath == entry.path
        let isExpanded = entry.isDirectory && expandedDirs.contains(entry.path)
        return Button {
            if entry.isDirectory {
                Task { await toggleDir(entry.path) }
            } else {
                onOpenFile(entry.path)
            }
        } label: {
            HStack(spacing: 6) {
                if entry.isDirectory {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Image(systemName: isExpanded ? "folder.fill" : "folder")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.accentColor)
                } else {
                    if !showFullPath {
                        Spacer().frame(width: 12)
                    }
                    Image(systemName: fileIcon(for: entry.name))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name)
                        .font(.subheadline)
                        .foregroundStyle(entry.isHidden ? .secondary : .primary)
                        .lineLimit(1)
                    if showFullPath, entry.path != entry.name {
                        Text(entry.path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if loadingDirs.contains(entry.path) {
                    ProgressView().controlSize(.mini)
                } else if let badge = gitBadge(entry.gitStatus) {
                    Text(badge.letter)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(badge.color)
                }
            }
            .padding(.leading, CGFloat(depth) * 14 + 6)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .draggable(entry.path)
        .contextMenu {
            if entry.isDirectory {
                Button {
                    promptInput = ""
                    promptAction = .newFile(parentDir: entry.path)
                } label: {
                    Label("New File Here…", systemImage: "doc.badge.plus")
                }
                Button {
                    promptInput = ""
                    promptAction = .newFolder(parentDir: entry.path)
                } label: {
                    Label("New Folder Here…", systemImage: "folder.badge.plus")
                }
                Divider()
            }
            Button {
                UIPasteboard.general.string = entry.path
                session.showToast("Copied \(entry.path)")
            } label: {
                Label("Copy Path", systemImage: "doc.on.doc")
            }
            Button {
                onSendPathToTerminal(entry.path)
            } label: {
                Label("Send Path to Terminal", systemImage: "terminal")
            }
            Divider()
            Button {
                promptInput = entry.path
                promptAction = .rename(entry: entry)
            } label: {
                Label("Rename…", systemImage: "pencil")
            }
            Button(role: .destructive) {
                deleteTarget = entry
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func toggleDir(_ path: String) async {
        if expandedDirs.contains(path) {
            expandedDirs.remove(path)
            return
        }
        expandedDirs.insert(path)
        if childrenByDir[path] == nil {
            await loadDirectory(path)
        }
    }

    private func loadDirectory(_ dir: String) async {
        loadingDirs.insert(dir)
        defer { loadingDirs.remove(dir) }
        do {
            let listing = try await session.listFiles(
                workspaceID: workspace.id,
                directory: dir,
                includeHidden: includeHidden
            )
            childrenByDir[dir] = listing.entries
            errorMessage = nil
        } catch {
            if dir.isEmpty { errorMessage = error.localizedDescription }
            session.showToast(error.localizedDescription)
        }
    }

    private func refreshExpanded() async {
        for dir in expandedDirs {
            await loadDirectory(dir)
        }
    }

    private func commitPrompt(_ action: TreePrompt, input: String) async {
        guard !input.isEmpty else { return }
        do {
            switch action {
            case .newFile(let parent):
                let rel = parent.isEmpty ? input : "\(parent)/\(input)"
                _ = try await session.createFile(workspaceID: workspace.id, path: rel)
                await loadDirectory(parent)
                onOpenFile(rel)
            case .newFolder(let parent):
                let rel = parent.isEmpty ? input : "\(parent)/\(input)"
                try await session.performFileOp(workspaceID: workspace.id, operation: .mkdir(path: rel))
                await loadDirectory(parent)
            case .rename(let entry):
                guard input != entry.path else { return }
                try await session.performFileOp(
                    workspaceID: workspace.id,
                    operation: .rename(from: entry.path, to: input)
                )
                onRenamedPath(entry.path, input)
                await refreshExpanded()
            }
        } catch {
            session.showToast(error.localizedDescription)
        }
    }

    private func performDelete(_ entry: FileEntry) async {
        do {
            try await session.performFileOp(workspaceID: workspace.id, operation: .delete(path: entry.path))
            onDeletedPath(entry.path)
            await refreshExpanded()
        } catch {
            session.showToast(error.localizedDescription)
        }
    }

    private func fileIcon(for name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "mdx": return "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "webp", "svg": return "photo"
        case "pdf": return "doc.text.fill"
        case "json", "toml", "yaml", "yml", "env": return "slider.horizontal.3"
        default: return "doc.text"
        }
    }

    private func gitBadge(_ status: FileGitStatus?) -> (letter: String, color: Color)? {
        switch status {
        case .modified: ("M", .orange)
        case .added: ("A", .green)
        case .untracked: ("?", .green)
        case .deleted: ("D", .red)
        case .renamed: ("R", .blue)
        case .conflict: ("!", .red)
        case nil: nil
        }
    }
}
