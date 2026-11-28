import SwiftUI
import XenonClient

struct RootShellView: View {
    @State private var session: XenonSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedWorkspaceID: WorkspaceID?
    @State private var selectedTab: TerminalSelection?
    @State private var showPairingSheet = false
    @State private var showRecent = false
    @State private var showWorklistInspector = false

    init(store: HostStore) {
        _session = State(initialValue: XenonSession(store: store))
    }

    var body: some View {
        Group {
            if session.activeHost == nil || session.connection == .revoked {
                PairingView(
                    hasExistingHosts: !session.hosts.isEmpty,
                    onPair: { target in
                        try await session.pair(target, deviceLabel: DeviceLabel.current())
                    }
                )
            } else {
                mainNavigation
            }
        }
        .task {
            await session.start()
            await session.setAppearance(session.preferences.appearance, systemIsDark: colorScheme == .dark)
        }
        .onChange(of: scenePhase) { _, phase in
            Task { await session.setSceneActive(phase == .active) }
        }
        .onChange(of: colorScheme) { _, next in
            Task { await session.setAppearance(session.preferences.appearance, systemIsDark: next == .dark) }
        }
        .onChange(of: session.lastTaskStarted) { _, started in
            guard let started else { return }
            selectedWorkspaceID = started.workspaceID
            selectedTab = TerminalSelection(workspaceID: started.workspaceID, tabID: started.tabID)
            session.consumeTaskStarted()
        }
        .sheet(isPresented: $showPairingSheet) {
            NavigationStack {
                PairingView(
                    hasExistingHosts: true,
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
        .sheet(item: taskPromptBinding) { prompt in
            TaskPromptSheet(prompt: prompt) { value in
                Task { await session.answerTaskPrompt(token: prompt.token, value: value) }
            }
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

    @ViewBuilder
    private var mainNavigation: some View {
        NavigationSplitView {
            workspacesSidebar
        } content: {
            if let wsID = selectedWorkspaceID,
               let ws = session.workspaces.first(where: { $0.id == wsID })
            {
                WorkspaceDetailView(
                    session: session,
                    workspace: ws,
                    selectedTab: $selectedTab
                )
            } else {
                ContentUnavailableView(
                    "Select a Workspace",
                    systemImage: "terminal",
                    description: Text("Choose a workspace to view its terminals, worklist, and tasks.")
                )
            }
        } detail: {
            if let sel = selectedTab,
               let ws = session.workspaces.first(where: { $0.id == sel.workspaceID })
            {
                let tab = session.terminals(for: sel.workspaceID).first(where: { $0.tabID == sel.tabID })
                    ?? TerminalTab(tabID: sel.tabID, title: nil, cwd: ws.rootPath, dot: nil)
                TerminalSessionView(
                    session: session,
                    workspace: ws,
                    tab: tab,
                    showWorklistInspector: $showWorklistInspector,
                    onSelectTab: { next in selectedTab = next },
                    onClosed: { selectedTab = nil }
                )
                .inspector(isPresented: $showWorklistInspector) {
                    if sizeClass == .regular {
                        NavigationStack {
                            WorklistView(session: session, workspace: ws)
                                .navigationTitle("Worklist")
                                .navigationBarTitleDisplayMode(.inline)
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    "No Terminal Selected",
                    systemImage: "apple.terminal",
                    description: Text("Pick a terminal tab or start a new one.")
                )
            }
        }
    }

    private var workspacesSidebar: some View {
        let all = session.workspaces
        let attention = all.filter { $0.isOpen && $0.dot == .attention }
        let working = all.filter { $0.isOpen && $0.dot == .working }
        let open = all.filter { $0.isOpen && $0.dot == nil }
        let recent = all.filter { !$0.isOpen }

        return List(selection: $selectedWorkspaceID) {
            if !attention.isEmpty {
                Section("Needs You") {
                    ForEach(attention) { workspaceRow($0) }
                }
            }
            if !working.isEmpty {
                Section("Working") {
                    ForEach(working) { workspaceRow($0) }
                }
            }
            if !open.isEmpty {
                Section("Open") {
                    ForEach(open) { workspaceRow($0) }
                }
            }
            if !recent.isEmpty {
                Section(isExpanded: $showRecent) {
                    ForEach(recent) { workspaceRow($0) }
                } header: {
                    Text("Recent (\(recent.count))")
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle(session.activeHost?.hostName ?? "Xenon")
        .refreshable { try? await session.refreshWorkspaces() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                connectionDot
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if session.hosts.count > 1 {
                        Section("Hosts") {
                            ForEach(session.hosts) { host in
                                Button {
                                    Task { await session.switchHost(host.id) }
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
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private func workspaceRow(_ ws: Workspace) -> some View {
        NavigationLink(value: ws.id) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ws.name)
                        .font(.body.weight(ws.isOpen ? .medium : .regular))
                    if !ws.rootPath.isEmpty {
                        Text(ws.rootPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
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
            if ws.isOpen {
                Button("Close", role: .destructive) {
                    Task { try? await session.closeWorkspace(workspaceID: ws.id) }
                }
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
            .frame(width: 9, height: 9)
            .accessibilityLabel("Connection status")
    }
}

struct ActivityDotView: View {
    let dot: ActivityDot?

    var body: some View {
        if let dot {
            Circle()
                .fill(dot == .attention ? Color.orange : Color.accentColor)
                .frame(width: 8, height: 8)
                .accessibilityLabel(dot == .attention ? "Needs attention" : "Working")
        }
    }
}
