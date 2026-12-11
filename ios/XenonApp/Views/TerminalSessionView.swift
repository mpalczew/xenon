import GameController
import PhotosUI
import SwiftUI
import UIKit
import XenonClient

struct TerminalSessionView: View {
    let session: XenonSession
    let workspace: Workspace
    @Binding var selectedTab: TerminalSelection?
    let openFiles: [WorkspaceDocument]
    let openWebTabs: [WebTab]
    @Binding var activeWorkspaceTab: WorkspaceTab?
    let isPhone: Bool
    let onBack: () -> Void
    let onToggleWorklist: () -> Void
    let onOpenTasks: () -> Void
    let onOpenFiles: () -> Void
    let onOpenFilePath: (String) -> Void
    let onOpenDocument: (WorkspaceDocument) -> Void
    let onCloseFile: (WorkspaceDocument) -> Void
    let onOpenWeb: (String?) -> Void
    let onCloseWeb: (WebTab) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    @State private var showQuickKeys = false
    @State private var draft = ""
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var activeUploads = 0
    @State private var isFollowing = true
    @State private var jumpToLiveToken = 0

    private var isUploading: Bool { activeUploads > 0 }

    private var inputMode: TerminalInputMode {
        session.preferences.inputMode ?? (GCKeyboard.coalesced != nil ? .direct : .field)
    }

    private var tabs: [TerminalTab] {
        session.terminals(for: workspace.id)
    }

    private var activeTab: TerminalTab? {
        if let sel = selectedTab, sel.workspaceID == workspace.id,
           let found = tabs.first(where: { $0.tabID == sel.tabID })
        {
            return found
        }
        return tabs.first
    }

    private var activeDocument: WorkspaceDocument? {
        guard case .file(let path) = activeWorkspaceTab else { return nil }
        return openFiles.first(where: { $0.path == path })
    }

    private var activeWebTab: WebTab? {
        guard case .web(let id) = activeWorkspaceTab else { return nil }
        return openWebTabs.first(where: { $0.id == id })
    }

    var body: some View {
        VStack(spacing: 0) {
            quietTopBar

            if let banner = session.reconnectBanner {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(banner).font(.footnote.weight(.medium))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.18))
            }

            if let webTab = activeWebTab {
                WebTabView(
                    tab: webTab,
                    onOpenInEditor: { path in onOpenFilePath(path) },
                    onClose: { onCloseWeb(webTab) }
                )
            } else if let doc = activeDocument {
                FileTabView(
                    document: doc,
                    session: session,
                    onOpenWebURL: { url in onOpenWeb(url.absoluteString) },
                    onClose: { onCloseFile(doc) }
                )
            } else if let tab = activeTab {
                ZStack(alignment: .bottomTrailing) {
                    TerminalSurfaceView(
                        selection: TerminalSelection(workspaceID: workspace.id, tabID: tab.tabID),
                        snapshot: session.terminal,
                        inputMode: inputMode,
                        fontSize: CGFloat(session.preferences.fontSize),
                        jumpToLiveToken: jumpToLiveToken,
                        onEvent: { event in
                            switch event {
                            case .openLink(let url):
                                routeTerminalLink(url, cwd: tab.cwd)
                            case .openPath(let raw, let fallbackClick):
                                Task { await openTappedPath(raw, cwd: tab.cwd, fallbackClick: fallbackClick) }
                            default:
                                Task { await session.handle(event) }
                            }
                        },
                        onFollowChanged: { following in
                            isFollowing = following
                        },
                        onZoom: { action in
                            switch action {
                            case .reset:
                                session.setFontSize(14)
                            case .zoomIn:
                                session.setFontSize(session.preferences.fontSize + 1)
                            case .zoomOut:
                                session.setFontSize(session.preferences.fontSize - 1)
                            }
                        },
                        onPasteImage: { data in
                            Task { await uploadImageData(data, toTerminal: true) }
                        }
                    )

                    if !isFollowing && !session.terminal.buffer.isAltScreen {
                        Button {
                            jumpToLiveToken += 1
                        } label: {
                            Label("Live", systemImage: "arrow.down")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                        }
                        .buttonStyle(.borderedProminent)
                        .clipShape(Capsule())
                        .padding(14)
                    }
                }
                .task(id: TerminalSelection(workspaceID: workspace.id, tabID: tab.tabID)) {
                    await session.attach(workspaceID: workspace.id, tabID: tab.tabID)
                }

                if showQuickKeys {
                    QuickKeysStrip { event in
                        Task { await session.handle(event) }
                    }
                }

                if inputMode == .field {
                    composerBar
                }
            } else {
                ContentUnavailableView {
                    Label("No Open Terminals", systemImage: "terminal")
                } description: {
                    Text("Start a terminal in \(workspace.name).")
                } actions: {
                    Button("New Terminal") { createNewTerminal() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: tabs) { _, next in
            if let sel = selectedTab, sel.workspaceID == workspace.id,
               !next.contains(where: { $0.tabID == sel.tabID })
            {
                selectedTab = next.first.map { TerminalSelection(workspaceID: workspace.id, tabID: $0.tabID) }
            }
        }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task {
                guard let raw = try? await item.loadTransferable(type: Data.self) else {
                    session.showToast("Couldn\u{2019}t read selected photo.")
                    return
                }
                await uploadImageData(raw, toTerminal: inputMode == .direct)
            }
        }
    }

    @ViewBuilder
    private var quietTopBar: some View {
        if isPhone {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button(action: onBack) {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13, weight: .semibold))
                            Text(workspace.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 8)

                    trailingActions
                }
                .padding(.horizontal, 12)
                .frame(height: 38)

                tabStrip
                    .frame(height: 36)
            }
            .background(Color(.systemBackground))
            .overlay(alignment: .bottom) {
                Divider()
            }
        } else {
            HStack(spacing: 10) {
                tabStrip
                trailingActions
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Color(.systemBackground))
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: isPhone ? 4 : 16) {
                ForEach(tabs) { tab in
                    let isSelected = activeDocument == nil && activeWebTab == nil && activeTab?.tabID == tab.tabID
                    tabButton(isSelected: isSelected) {
                        activeWorkspaceTab = .terminal(tab.tabID)
                        selectedTab = TerminalSelection(workspaceID: workspace.id, tabID: tab.tabID)
                    } label: {
                        HStack(spacing: 6) {
                            Text(tab.displayTitle)
                                .font(isPhone
                                    ? .system(size: 12.5, weight: isSelected ? .semibold : .medium)
                                    : .subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                            ActivityDotView(dot: tab.dot)
                        }
                    }
                    .contextMenu {
                        Button("Close Terminal", role: .destructive) {
                            closeTab(tab.tabID)
                        }
                    }
                }

                ForEach(openFiles) { doc in
                    let isSelected = activeDocument?.path == doc.path
                    tabButton(isSelected: isSelected) {
                        activeWorkspaceTab = .file(doc.path)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 11))
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            Text(doc.name)
                                .font(isPhone
                                    ? .system(size: 12.5, weight: isSelected ? .semibold : .medium)
                                    : .subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                            if doc.isDirty {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                            }
                        }
                    }
                    .contextMenu {
                        Button("Close File", role: .destructive) {
                            onCloseFile(doc)
                        }
                    }
                }

                ForEach(openWebTabs) { webTab in
                    let isSelected = activeWebTab?.id == webTab.id
                    tabButton(isSelected: isSelected) {
                        activeWorkspaceTab = .web(webTab.id)
                    } label: {
                        HStack(spacing: 5) {
                            if webTab.isLoading {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "globe")
                                    .font(.system(size: 11))
                                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            }
                            Text(webTab.displayTitle)
                                .font(isPhone
                                    ? .system(size: 12.5, weight: isSelected ? .semibold : .medium)
                                    : .subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                        }
                    }
                    .contextMenu {
                        Button("Close Web Tab", role: .destructive) {
                            onCloseWeb(webTab)
                        }
                    }
                }

                Button {
                    createNewTerminal()
                } label: {
                    Image(systemName: isPhone ? "plus" : "terminal")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: isPhone ? 28 : 42)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New Terminal")
            }
            .padding(.horizontal, isPhone ? 10 : 0)
        }
    }

    @ViewBuilder
    private func tabButton<Label: View>(
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            if isPhone {
                label()
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Color(.tertiarySystemFill) : .clear)
                    )
            } else {
                label()
                    .frame(height: 42)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(isSelected ? Color.accentColor : .clear)
                            .frame(height: 2)
                    }
            }
        }
        .buttonStyle(.plain)
    }

    private var trailingActions: some View {
        HStack(spacing: 4) {
                Button {
                    onOpenWeb(nil)
                } label: {
                    Image(systemName: "globe")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .accessibilityLabel("Open URL")

                Button(action: onOpenFiles) {
                    Image(systemName: "folder")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("p", modifiers: .command)
                .accessibilityLabel("Files")

                Button(action: onToggleWorklist) {
                    Image(systemName: "checklist")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Worklist")

                Button {
                    showQuickKeys.toggle()
                } label: {
                    Image(systemName: "command")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(showQuickKeys ? Color.accentColor : .secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Quick keys")

                Menu {
                    Button {
                        session.setInputMode(inputMode == .field ? .direct : .field)
                    } label: {
                        Label(
                            inputMode == .direct ? "Use Composer Field" : "Use Direct Typing",
                            systemImage: inputMode == .direct ? "text.cursor" : "keyboard"
                        )
                    }

                    Button(action: onOpenTasks) {
                        Label("Run Task…", systemImage: "play.rectangle")
                    }

                    Divider()

                    Menu("Appearance: \(session.preferences.appearance.label)") {
                        ForEach(AppearanceMode.allCases, id: \.self) { mode in
                            Button {
                                Task { await session.setAppearance(mode, systemIsDark: colorScheme == .dark) }
                            } label: {
                                Label(mode.label, systemImage: session.preferences.appearance == mode ? "checkmark" : "")
                            }
                        }
                    }

                    Toggle(
                        "Low Bandwidth",
                        isOn: Binding(
                            get: { session.preferences.lowBandwidth },
                            set: { enabled in Task { await session.setLowBandwidth(enabled) } }
                        )
                    )

                    Menu("Font Size (\(Int(session.preferences.fontSize))pt)") {
                        Button("Larger") { session.setFontSize(session.preferences.fontSize + 1) }
                        Button("Smaller") { session.setFontSize(session.preferences.fontSize - 1) }
                        Button("Reset (14pt)") { session.setFontSize(14) }
                    }

                    if let tab = activeTab {
                        Divider()
                        Button(role: .destructive) {
                            closeTab(tab.tabID)
                        } label: {
                            Label("Close Terminal", systemImage: "xmark.square")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
            }
    }

    private var composerBar: some View {
        HStack(spacing: 10) {
            if isUploading {
                ProgressView().controlSize(.small)
            } else {
                PhotosPicker(selection: $pickedPhoto, matching: .images) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            TextField("Message the agent…", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { sendDraft() }

            Button {
                sendDraft()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(.systemBackground))
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func uploadImageData(_ data: Data, toTerminal: Bool) async {
        activeUploads += 1
        defer { activeUploads -= 1 }
        do {
            let path = try await session.uploadImage(data)
            if toTerminal {
                await session.handle(.text(ComposerPath.insert(path, into: "") + " "))
            } else {
                draft = ComposerPath.insert(path, into: draft)
            }
        } catch {
            session.showToast("Couldn\u{2019}t upload image: \(error.localizedDescription)")
        }
    }

    private func openTappedPath(_ raw: String, cwd: String, fallbackClick: CellPosition?) async {
        let candidates = TerminalLink.workspaceCandidates(
            raw: raw,
            cwd: cwd,
            workspaceRoot: workspace.rootPath
        )
        for path in candidates {
            if WebAddress.isHTMLPath(path) {
                if (try? await session.fetchRawFile(workspaceID: workspace.id, path: path)) != nil {
                    onOpenWeb(path)
                    return
                }
                continue
            }
            if openFiles.contains(where: { $0.path == path }) {
                activeWorkspaceTab = .file(path)
                return
            }
            if let doc = await session.openExistingDocument(workspaceID: workspace.id, path: path) {
                onOpenDocument(doc)
                return
            }
        }
        if let fallbackClick {
            await session.handle(.click(fallbackClick))
        }
    }

    private func routeTerminalLink(_ url: URL, cwd: String) {
        let scheme = url.scheme?.lowercased()
        if scheme == "http" || scheme == "https" {
            onOpenWeb(url.absoluteString)
        } else if url.isFileURL {
            let stripped = TerminalLink.stripLineSuffix(url.path)
            if WebAddress.isHTMLPath(stripped) {
                onOpenWeb(url.absoluteString)
            } else {
                Task { await openTappedPath(stripped, cwd: cwd, fallbackClick: nil) }
            }
        } else {
            openURL(url)
        }
    }

    private func sendDraft() {
        let text = draft
        draft = ""
        Task { await session.submitMessage(text) }
    }

    private func createNewTerminal() {
        Task {
            if let created = try? await session.createTerminal(workspaceID: workspace.id) {
                selectedTab = TerminalSelection(workspaceID: workspace.id, tabID: created.tabID)
                activeWorkspaceTab = .terminal(created.tabID)
            }
        }
    }

    private func closeTab(_ tabID: TabID) {
        Task {
            try? await session.closeTerminal(workspaceID: workspace.id, tabID: tabID)
            let remaining = session.terminals(for: workspace.id)
            if selectedTab?.tabID == tabID {
                selectedTab = remaining.first.map { TerminalSelection(workspaceID: workspace.id, tabID: $0.tabID) }
            }
        }
    }
}

private struct QuickKeysStrip: View {
    let onEvent: (TerminalSurfaceEvent) -> Void

    private let items: [(String, TerminalSurfaceEvent)] = [
        ("Esc", .key(.escape)),
        ("^C", .key(.ctrlC)),
        ("Tab", .key(.tab)),
        ("⇧Tab", .key(.shiftTab)),
        ("↑", .key(.up)),
        ("↓", .key(.down)),
        ("←", .key(.left)),
        ("→", .key(.right)),
        ("1", .text("1")),
        ("2", .text("2")),
        ("3", .text("3")),
        ("PgUp", .key(.pageUp)),
        ("PgDn", .key(.pageDown)),
        ("^U", .key(.ctrlU)),
        ("^D", .key(.ctrlD)),
        ("⌫", .key(.backspace)),
        ("⏎", .key(.enter)),
    ]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Button(item.0) {
                        onEvent(item.1)
                    }
                    .font(.caption.monospaced().weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }
}
