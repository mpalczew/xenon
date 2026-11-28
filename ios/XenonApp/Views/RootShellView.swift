import SwiftUI
import XenonClient

struct RootShellView: View {
    @State private var session: XenonSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedWorkspaceID: WorkspaceID?
    @State private var selectedTab: TerminalSelection?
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
                    hasExistingHosts: !session.hosts.isEmpty,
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
            Task { await session.setSceneActive(phase == .active) }
        }
        .onChange(of: colorScheme) { _, next in
            Task { await session.setAppearance(session.preferences.appearance, systemIsDark: next == .dark) }
        }
        .onChange(of: session.lastTaskStarted) { _, started in
            guard let started else { return }
            selectedWorkspaceID = started.workspaceID
            selectedTab = TerminalSelection(workspaceID: started.workspaceID, tabID: started.tabID)
            if sizeClass == .compact && !phonePath.contains(started.workspaceID) {
                phonePath = [started.workspaceID]
            }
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

    // MARK: - iPad 2-State Layout (Flat Workspaces Sidebar <-> 56pt Snazzy Rail)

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
            .padding(.bottom, 12)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(openWorkspacesSorted) { ws in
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
        .frame(width: 204)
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

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    ForEach(openWorkspacesSorted) { ws in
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
                Text(workspaceMonogram(ws.name))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.8))
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? Color.accentColor : Color.white.opacity(0.08))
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
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ws.name)
    }

    private func workspaceSidebarRow(_ ws: Workspace) -> some View {
        let isSelected = ws.id == selectedWorkspaceID
        return Button {
            selectWorkspace(ws.id)
        } label: {
            HStack(spacing: 8) {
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
                    .fill(isSelected ? Color.primary.opacity(0.08) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if ws.isOpen {
                Button("Close Workspace", role: .destructive) {
                    Task { try? await session.closeWorkspace(workspaceID: ws.id) }
                }
            }
        }
    }

    // MARK: - iPhone Compact Layout (Workspaces -> Direct Terminal + Tabs)

    private var iphoneLayout: some View {
        NavigationStack(path: $phonePath) {
            List {
                ForEach(openWorkspacesSorted) { ws in
                    Button {
                        selectWorkspace(ws.id)
                        phonePath = [ws.id]
                    } label: {
                        HStack {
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
                            Task { try? await session.closeWorkspace(workspaceID: ws.id) }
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

    // MARK: - Terminal Stage

    @ViewBuilder
    private func terminalStage(isPhone: Bool) -> some View {
        if let ws = activeWorkspace {
            TerminalSessionView(
                session: session,
                workspace: ws,
                selectedTab: $selectedTab,
                isPhone: isPhone,
                onBack: { phonePath = [] },
                onToggleWorklist: { showWorklist.toggle() },
                onOpenTasks: { showTasks = true }
            )
        } else {
            ContentUnavailableView(
                "Select a Workspace",
                systemImage: "terminal",
                description: Text("Choose a workspace to open its terminals.")
            )
        }
    }

    // MARK: - Helpers

    private var activeWorkspace: Workspace? {
        guard let id = selectedWorkspaceID else { return nil }
        return session.workspaces.first(where: { $0.id == id })
    }

    private var openWorkspacesSorted: [Workspace] {
        let open = session.workspaces.filter(\.isOpen)
        let attention = open.filter { $0.dot == .attention }
        let working = open.filter { $0.dot == .working }
        let idle = open.filter { $0.dot == nil }
        return attention + working + idle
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
        guard let first = openWorkspacesSorted.first else { return }
        selectWorkspace(first.id)
    }

    private func selectWorkspace(_ id: WorkspaceID, preferredTab: TabID? = nil) {
        selectedWorkspaceID = id
        Task {
            let tabs = (try? await session.refreshTerminals(workspaceID: id)) ?? session.terminals(for: id)
            guard selectedWorkspaceID == id else { return }
            if let preferredTab, tabs.contains(where: { $0.tabID == preferredTab }) {
                selectedTab = TerminalSelection(workspaceID: id, tabID: preferredTab)
                return
            }
            if let current = selectedTab,
               current.workspaceID == id,
               tabs.contains(where: { $0.tabID == current.tabID })
            {
                return
            }
            if let first = tabs.first {
                selectedTab = TerminalSelection(workspaceID: id, tabID: first.tabID)
            } else {
                selectedTab = nil
            }
        }
    }

    private func workspaceMonogram(_ name: String) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.count >= 2 {
            return String(words[0].prefix(1) + words[1].prefix(1)).uppercased()
        }
        return String(name.prefix(2)).uppercased()
    }

    private var hostMenu: some View {
        Menu {
            if session.hosts.count > 1 {
                Section("Hosts") {
                    ForEach(session.hosts) { host in
                        Button {
                            Task {
                                selectedWorkspaceID = nil
                                selectedTab = nil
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
