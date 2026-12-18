import SwiftUI
import XenonClient

enum WorkspaceTab: Hashable {
    case terminal(TabID)
    case file(String)
    case web(UUID)
}

struct RootShellView: View {
    @State private var session: XenonSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum SidebarPage: Hashable {
        case workspaces
        case files
        case ai
    }

    @State private var selectedWorkspaceID: WorkspaceID?
    @State private var selectedTabByWorkspace: [WorkspaceID: TabID] = [:]
    @State private var sidebarPage: SidebarPage = .workspaces
    @State private var openDocuments: [WorkspaceID: [WorkspaceDocument]] = [:]
    @State private var openWebTabs: [WorkspaceID: [WebTab]] = [:]
    @State private var activeTabByWorkspace: [WorkspaceID: WorkspaceTab] = [:]
    @State private var pendingCloseDocument: WorkspaceDocument?
    @State private var showFilesSheet = false
    @State private var railCollapsed = false
    @State private var showRecent = false
    @State private var showPairingSheet = false
    @State private var showWorklist = false
    @State private var showTasks = false
    @State private var phonePath: [WorkspaceID] = []

    init(store: HostStore) {
        _session = State(initialValue: XenonSession(store: store))
    }

    var body: some View {
        Group {
            if session.activeHost == nil || session.connection == .revoked {
                PairingView(
                    onPair: { target in
                        try await session.pair(target, deviceLabel: DeviceLabel.current())
                    }
                )
            } else if sizeClass == .regular {
                ipadLayout
            } else {
                iphoneLayout
            }
        }
        .task {
            await session.start()
            await session.setAppearance(session.preferences.appearance, systemIsDark: colorScheme == .dark)
            autoSelectInitialWorkspace()
        }
        .onChange(of: session.workspaces) { _, _ in
            autoSelectInitialWorkspace()
        }
        .onChange(of: scenePhase) { _, phase in
            Task {
                await session.setSceneActive(phase != .background)
                if phase == .active, let wsID = selectedWorkspaceID,
                   case .file(let path) = activeTabByWorkspace[wsID],
                   let doc = openDocuments[wsID]?.first(where: { $0.path == path })
                {
                    await doc.refreshFromDisk()
                }
            }
        }
        .onChange(of: colorScheme) { _, next in
            Task { await session.setAppearance(session.preferences.appearance, systemIsDark: next == .dark) }
        }
        .onChange(of: session.lastTaskStarted) { _, started in
            guard let started else { return }
            selectedWorkspaceID = started.workspaceID
            activeTabByWorkspace[started.workspaceID] = .terminal(started.tabID)
            selectedTabByWorkspace[started.workspaceID] = started.tabID
            if sizeClass == .compact && !phonePath.contains(started.workspaceID) {
                phonePath = [started.workspaceID]
            }
            session.consumeTaskStarted()
        }
        .sheet(isPresented: $showPairingSheet) {
            NavigationStack {
                PairingView(
                    onPair: { target in
                        try await session.pair(target, deviceLabel: DeviceLabel.current())
                        showPairingSheet = false
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showPairingSheet = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showTasks) {
            if let ws = activeWorkspace {
                NavigationStack {
                    TasksListView(session: session, workspace: ws) {
                        showTasks = false
                    }
                    .navigationTitle("Tasks")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showTasks = false }
                        }
                    }
                }
            }
        }
        .sheet(item: taskPromptBinding) { prompt in
            TaskPromptSheet(prompt: prompt) { value in
                Task { await session.answerTaskPrompt(token: prompt.token, value: value) }
            }
        }
        .sheet(isPresented: $showFilesSheet) {
            if let ws = activeWorkspace {
                NavigationStack {
                    FileTreeView(
                        session: session,
                        workspace: ws,
                        activeFilePath: activeFilePath(for: ws.id),
                        onOpenFile: { path in
                            openFileTab(workspaceID: ws.id, path: path)
                            showFilesSheet = false
                        },
                        onSendPathToTerminal: { path in
                            sendPathToTerminal(path, workspaceID: ws.id)
                            showFilesSheet = false
                        },
                        onDeletedPath: { path in handleDeletedPath(path, workspaceID: ws.id) },
                        onRenamedPath: { from, to in handleRenamedPath(from: from, to: to, workspaceID: ws.id) }
                    )
                    .navigationTitle(ws.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showFilesSheet = false }
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "Save changes to \(pendingCloseDocument?.name ?? "")?",
            isPresented: Binding(
                get: { pendingCloseDocument != nil },
                set: { if !$0 { pendingCloseDocument = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let doc = pendingCloseDocument {
                Button("Save and Close") {
                    pendingCloseDocument = nil
                    Task {
                        if case .saved = await doc.save() {
                            closeFileTabImmediately(doc)
                        }
                    }
                }
                Button("Discard Changes", role: .destructive) {
                    pendingCloseDocument = nil
                    closeFileTabImmediately(doc)
                }
            }
            Button("Cancel", role: .cancel) { pendingCloseDocument = nil }
        }
        .overlay(alignment: .top) {
            if let toast = session.toastMessage {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
                    .onTapGesture { session.clearToast() }
                    .task(id: toast) {
                        try? await Task.sleep(for: .seconds(3))
                        session.clearToast()
                    }
            }
        }
    }

    private var ipadLayout: some View {
        HStack(spacing: 0) {
            if railCollapsed {
                collapsedRail
            } else {
                expandedSidebar
            }
            Divider()
            terminalStage(isPhone: false)
        }
        .inspector(isPresented: $showWorklist) {
            if let ws = activeWorkspace {
                NavigationStack {
                    WorklistView(session: session, workspace: ws)
                        .navigationTitle("Worklist")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showWorklist = false }
                            }
                        }
                }
            }
        }
    }

    private var expandedSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                hostMenu
                Spacer()
                Button {
                    toggleRail()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Collapse sidebar")
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            if activeWorkspace != nil {
                Picker("Sidebar", selection: $sidebarPage) {
                    Image(systemName: "square.grid.2x2")
                        .accessibilityLabel("Workspaces")
                        .tag(SidebarPage.workspaces)
                    Image(systemName: "folder")
                        .accessibilityLabel("Files")
                        .tag(SidebarPage.files)
                    Image(systemName: "sparkles")
                        .accessibilityLabel("AI")
                        .tag(SidebarPage.ai)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            if sidebarPage == .files, let ws = activeWorkspace {
                FileTreeView(
                    session: session,
                    workspace: ws,
                    activeFilePath: activeFilePath(for: ws.id),
                    onOpenFile: { path in openFileTab(workspaceID: ws.id, path: path) },
                    onSendPathToTerminal: { path in sendPathToTerminal(path, workspaceID: ws.id) },
                    onDeletedPath: { path in handleDeletedPath(path, workspaceID: ws.id) },
                    onRenamedPath: { from, to in handleRenamedPath(from: from, to: to, workspaceID: ws.id) }
                )
            } else if sidebarPage == .ai, let ws = activeWorkspace {
                AISidebarView(
                    session: session,
                    workspace: ws,
                    onOpenFile: { path in openFileTab(workspaceID: ws.id, path: path) },
                    onInsertCommand: { cmd in insertCommandInTerminal(cmd, workspaceID: ws.id) }
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(openWorkspaces) { ws in
                            workspaceSidebarRow(ws)
                        }
                        if !recentWorkspaces.isEmpty {
                            Divider()
                                .padding(.vertical, 8)
                                .padding(.horizontal, 6)
                            Button {
                                showRecent.toggle()
                            } label: {
                                HStack {
                                    Text("Recent")
                                    Spacer()
                                    Text("\(recentWorkspaces.count)")
                                    Image(systemName: showRecent ? "chevron.down" : "chevron.right")
                                        .font(.caption2)
                                }
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)
                            if showRecent {
                                ForEach(recentWorkspaces) { ws in
                                    workspaceSidebarRow(ws)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .refreshable { try? await session.refreshWorkspaces() }
            }
        }
        .frame(width: 236)
        .background(Color(.secondarySystemBackground))
    }

    private var collapsedRail: some View {
        VStack(spacing: 10) {
            Button {
                toggleRail()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .frame(width: 36, height: 32)
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
            .accessibilityLabel("Expand sidebar")

            if activeWorkspace != nil {
                Button {
                    sidebarPage = .files
                    toggleRail()
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .frame(width: 36, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Browse files")

                Button {
                    sidebarPage = .ai
                    toggleRail()
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .frame(width: 36, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("AI skills and rules")
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    ForEach(openWorkspaces) { ws in
                        railTile(for: ws)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .frame(width: 56)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12))
    }

    private func railTile(for ws: Workspace) -> some View {
        let isSelected = ws.id == selectedWorkspaceID
        return Button {
            selectWorkspace(ws.id)
        } label: {
            ZStack(alignment: .topTrailing) {
                WorkspaceIconView(
                    session: session,
                    workspace: ws,
                    size: 36,
                    cornerRadius: 10,
                    isSelected: isSelected,
                    darkRail: true
                )
                if let dot = ws.dot {
                    Circle()
                        .fill(dot == .attention ? Color.orange : Color.accentColor)
                        .frame(width: 8, height: 8)
                        .overlay(
                            Circle().stroke(Color(red: 0.08, green: 0.09, blue: 0.12), lineWidth: 1.5)
                        )
                        .offset(x: 2, y: -2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contextMenu {
            if ws.isOpen {
                Button("Close Workspace", role: .destructive) {
                    closeWorkspace(ws.id)
                }
            }
        }
        .accessibilityLabel(ws.name)
    }

    private func workspaceSidebarRow(_ ws: Workspace) -> some View {
        let isSelected = ws.id == selectedWorkspaceID
        return Button {
            selectWorkspace(ws.id)
        } label: {
            HStack(spacing: 8) {
                WorkspaceIconView(
                    session: session,
                    workspace: ws,
                    size: 24,
                    cornerRadius: 6,
                    isSelected: isSelected,
                    darkRail: false
                )
                Text(ws.name)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                ActivityDotView(dot: ws.dot)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contextMenu {
            if ws.isOpen {
                Button("Close Workspace", role: .destructive) {
                    closeWorkspace(ws.id)
                }
            }
        }
    }

    private var iphoneLayout: some View {
        NavigationStack(path: $phonePath) {
            List {
                ForEach(openWorkspaces) { ws in
                    Button {
                        selectWorkspace(ws.id)
                        phonePath = [ws.id]
                    } label: {
                        HStack(spacing: 10) {
                            WorkspaceIconView(
                                session: session,
                                workspace: ws,
                                size: 28,
                                cornerRadius: 7,
                                isSelected: false,
                                darkRail: false
                            )
                            Text(ws.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            if ws.terminalCount > 0 {
                                Text("\(ws.terminalCount)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ActivityDotView(dot: ws.dot)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Close", role: .destructive) {
                            closeWorkspace(ws.id)
                        }
                    }
                    .contextMenu {
                        Button("Close Workspace", role: .destructive) {
                            closeWorkspace(ws.id)
                        }
                    }
                }
                if !recentWorkspaces.isEmpty {
                    Section(isExpanded: $showRecent) {
                        ForEach(recentWorkspaces) { ws in
                            Button {
                                selectWorkspace(ws.id)
                                phonePath = [ws.id]
                            } label: {
                                Text(ws.name).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Recent (\(recentWorkspaces.count))")
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle(session.activeHost?.hostName ?? "Xenon")
            .refreshable { try? await session.refreshWorkspaces() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { connectionDot }
                ToolbarItem(placement: .topBarTrailing) { hostMenu }
            }
            .navigationDestination(for: WorkspaceID.self) { _ in
                terminalStage(isPhone: true)
                    .toolbar(.hidden, for: .navigationBar)
            }
        }
        .sheet(isPresented: $showWorklist) {
            if let ws = activeWorkspace {
                NavigationStack {
                    WorklistView(session: session, workspace: ws)
                        .navigationTitle("Worklist")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showWorklist = false }
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private func terminalStage(isPhone: Bool) -> some View {
        if let ws = activeWorkspace {
            TerminalSessionView(
                session: session,
                workspace: ws,
                selectedTab: Binding(
                    get: {
                        selectedTabByWorkspace[ws.id].map { TerminalSelection(workspaceID: ws.id, tabID: $0) }
                    },
                    set: { next in
                        if let next {
                            selectedTabByWorkspace[next.workspaceID] = next.tabID
                        } else {
                            selectedTabByWorkspace.removeValue(forKey: ws.id)
                        }
                    }
                ),
                openFiles: openDocuments[ws.id] ?? [],
                openWebTabs: openWebTabs[ws.id] ?? [],
                activeWorkspaceTab: Binding(
                    get: { activeTabByWorkspace[ws.id] },
                    set: { activeTabByWorkspace[ws.id] = $0 }
                ),
                isPhone: isPhone,
                onBack: { phonePath = [] },
                onToggleWorklist: { showWorklist.toggle() },
                onOpenTasks: { showTasks = true },
                onOpenFiles: {
                    if isPhone {
                        showFilesSheet = true
                    } else {
                        sidebarPage = .files
                        if railCollapsed { toggleRail() }
                    }
                },
                onOpenFilePath: { path in openFileTab(workspaceID: ws.id, path: path) },
                onOpenDocument: { doc in openExistingFileTab(doc) },
                onCloseFile: { doc in requestCloseFileTab(doc) },
                onOpenWeb: { input in openWebTab(workspaceID: ws.id, input: input) },
                onCloseWeb: { tab in closeWebTab(tab) }
            )
        } else {
            ContentUnavailableView(
                "Select a Workspace",
                systemImage: "terminal",
                description: Text("Choose a workspace to open its terminals.")
            )
        }
    }

    private var activeWorkspace: Workspace? {
        guard let id = selectedWorkspaceID else { return nil }
        return session.workspaces.first(where: { $0.id == id })
    }

    private var openWorkspaces: [Workspace] {
        session.workspaces.filter(\.isOpen)
    }

    private var recentWorkspaces: [Workspace] {
        session.workspaces.filter { !$0.isOpen }
    }

    private func toggleRail() {
        if reduceMotion {
            railCollapsed.toggle()
        } else {
            withAnimation(.easeInOut(duration: 0.18)) {
                railCollapsed.toggle()
            }
        }
    }

    private func autoSelectInitialWorkspace() {
        guard selectedWorkspaceID == nil else { return }
        if let saved = session.lastSavedSelection,
           session.workspaces.contains(where: { $0.id == saved.workspaceID })
        {
            selectWorkspace(saved.workspaceID, preferredTab: saved.tabID)
            if sizeClass == .compact && phonePath.isEmpty {
                phonePath = [saved.workspaceID]
            }
            return
        }
        guard let first = openWorkspaces.first else { return }
        selectWorkspace(first.id)
    }

    private func closeWorkspace(_ id: WorkspaceID) {
        Task {
            do {
                try await session.closeWorkspace(workspaceID: id)
                if selectedWorkspaceID == id {
                    if let next = openWorkspaces.first(where: { $0.id != id }) {
                        selectWorkspace(next.id)
                    } else {
                        selectedWorkspaceID = nil
                    }
                    if sizeClass == .compact {
                        phonePath = []
                    }
                }
            } catch {
                session.showToast(error.localizedDescription)
            }
        }
    }

    private func selectWorkspace(_ id: WorkspaceID, preferredTab: TabID? = nil) {
        selectedWorkspaceID = id
        if let preferredTab {
            selectedTabByWorkspace[id] = preferredTab
        }
        Task {
            let tabs = (try? await session.refreshTerminals(workspaceID: id)) ?? session.terminals(for: id)
            guard selectedWorkspaceID == id else { return }
            if let preferredTab, tabs.contains(where: { $0.tabID == preferredTab }) {
                selectedTabByWorkspace[id] = preferredTab
                return
            }
            if let remembered = selectedTabByWorkspace[id],
               tabs.contains(where: { $0.tabID == remembered })
            {
                return
            }
            if let first = tabs.first {
                selectedTabByWorkspace[id] = first.tabID
            } else {
                selectedTabByWorkspace.removeValue(forKey: id)
            }
        }
    }

    private func activeFilePath(for workspaceID: WorkspaceID) -> String? {
        guard case .file(let path) = activeTabByWorkspace[workspaceID] else { return nil }
        return path
    }

    private func openWebTab(workspaceID: WorkspaceID, input: String?) {
        let tab = WebTab(workspaceID: workspaceID, session: session, initialInput: input)
        var list = openWebTabs[workspaceID] ?? []
        list.append(tab)
        openWebTabs[workspaceID] = list
        activeTabByWorkspace[workspaceID] = .web(tab.id)
    }

    private func closeWebTab(_ tab: WebTab) {
        tab.teardown()
        var list = openWebTabs[tab.workspaceID] ?? []
        list.removeAll { $0.id == tab.id }
        openWebTabs[tab.workspaceID] = list
        if activeTabByWorkspace[tab.workspaceID] == .web(tab.id) {
            if let next = list.last {
                activeTabByWorkspace[tab.workspaceID] = .web(next.id)
            } else {
                activeTabByWorkspace.removeValue(forKey: tab.workspaceID)
            }
        }
    }

    private func openFileTab(workspaceID: WorkspaceID, path: String) {
        var docs = openDocuments[workspaceID] ?? []
        if !docs.contains(where: { $0.path == path }) {
            docs.append(session.openDocument(workspaceID: workspaceID, path: path))
            openDocuments[workspaceID] = docs
        }
        activeTabByWorkspace[workspaceID] = .file(path)
    }

    private func openExistingFileTab(_ doc: WorkspaceDocument) {
        var docs = openDocuments[doc.workspaceID] ?? []
        if !docs.contains(where: { $0.path == doc.path }) {
            docs.append(doc)
            openDocuments[doc.workspaceID] = docs
        }
        activeTabByWorkspace[doc.workspaceID] = .file(doc.path)
    }

    private func requestCloseFileTab(_ doc: WorkspaceDocument) {
        if doc.isDirty {
            pendingCloseDocument = doc
        } else {
            closeFileTabImmediately(doc)
        }
    }

    private func closeFileTabImmediately(_ doc: WorkspaceDocument) {
        var docs = openDocuments[doc.workspaceID] ?? []
        docs.removeAll { $0.path == doc.path }
        openDocuments[doc.workspaceID] = docs
        if activeTabByWorkspace[doc.workspaceID] == .file(doc.path) {
            if let next = docs.last {
                activeTabByWorkspace[doc.workspaceID] = .file(next.path)
            } else {
                activeTabByWorkspace.removeValue(forKey: doc.workspaceID)
            }
        }
    }

    private func sendPathToTerminal(_ path: String, workspaceID: WorkspaceID) {
        activeTabByWorkspace.removeValue(forKey: workspaceID)
        Task {
            await session.insertTerminalText(
                path + " ",
                in: workspaceID,
                preferredTabID: selectedTabByWorkspace[workspaceID]
            )
        }
    }

    private func insertCommandInTerminal(_ command: String, workspaceID: WorkspaceID) {
        activeTabByWorkspace.removeValue(forKey: workspaceID)
        Task {
            await session.insertTerminalText(
                command + " ",
                in: workspaceID,
                preferredTabID: selectedTabByWorkspace[workspaceID]
            )
        }
    }

    private func handleDeletedPath(_ path: String, workspaceID: WorkspaceID) {
        guard var docs = openDocuments[workspaceID] else { return }
        let prefix = path + "/"
        docs.removeAll { $0.path == path || $0.path.hasPrefix(prefix) }
        openDocuments[workspaceID] = docs
        if case .file(let active) = activeTabByWorkspace[workspaceID],
           active == path || active.hasPrefix(prefix)
        {
            if let next = docs.last {
                activeTabByWorkspace[workspaceID] = .file(next.path)
            } else {
                activeTabByWorkspace.removeValue(forKey: workspaceID)
            }
        }
    }

    private func handleRenamedPath(from: String, to: String, workspaceID: WorkspaceID) {
        guard var docs = openDocuments[workspaceID] else { return }
        if let idx = docs.firstIndex(where: { $0.path == from }) {
            docs[idx] = session.openDocument(workspaceID: workspaceID, path: to)
            openDocuments[workspaceID] = docs
            if activeTabByWorkspace[workspaceID] == .file(from) {
                activeTabByWorkspace[workspaceID] = .file(to)
            }
        }
    }

    private var hostMenu: some View {
        Menu {
            if session.hosts.count > 1 {
                Section("Hosts") {
                    ForEach(session.hosts) { host in
                        Button {
                            Task {
                                selectedWorkspaceID = nil
                                selectedTabByWorkspace = [:]
                                openDocuments = [:]
                                for list in openWebTabs.values {
                                    for tab in list { tab.teardown() }
                                }
                                openWebTabs = [:]
                                activeTabByWorkspace = [:]
                                await session.switchHost(host.id)
                            }
                        } label: {
                            Label(
                                host.hostName,
                                systemImage: host.id == session.activeHost?.id ? "checkmark.circle.fill" : "desktopcomputer"
                            )
                        }
                    }
                }
            }
            Button {
                showPairingSheet = true
            } label: {
                Label("Pair New Computer…", systemImage: "qrcode.viewfinder")
            }
            if let active = session.activeHost {
                Button(role: .destructive) {
                    Task { await session.removeHost(active.id) }
                } label: {
                    Label("Unpair \(active.hostName)", systemImage: "trash")
                }
            }
        } label: {
            HStack(spacing: 6) {
                connectionDot
                Text(session.activeHost?.hostName ?? "Xenon")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var taskPromptBinding: Binding<TaskPrompt?> {
        Binding(
            get: { session.activeTaskPrompt },
            set: { next in
                if next == nil, let prompt = session.activeTaskPrompt {
                    Task { await session.answerTaskPrompt(token: prompt.token, value: nil) }
                }
            }
        )
    }

    private var connectionDot: some View {
        let color: Color = switch session.connection {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .disconnected, .revoked, .serverStopped: .red
        }
        return Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel("Connection status")
    }
}

struct ActivityDotView: View {
    let dot: ActivityDot?

    var body: some View {
        if let dot {
            Circle()
                .fill(dot == .attention ? Color.orange : Color.accentColor)
                .frame(width: 7, height: 7)
                .accessibilityLabel(dot == .attention ? "Needs attention" : "Working")
        }
    }
}
