import Foundation
import Observation

@MainActor
@Observable
public final class XenonSession {
    private let store: HostStore
    private let transport = RemoteTransport()

    public private(set) var hosts: [HostProfile] = []
    public private(set) var activeHost: HostProfile?
    public private(set) var connection: ConnectionState = .disconnected
    public private(set) var preferences: ClientPreferences

    // Per-actor state merged at the read boundary:
    // HTTP writes `rawWorkspaces` / `rawTerminals`; WS writes `workspaceDots` / `tabDots`.
    private var rawWorkspaces: [Workspace] = []
    private var rawTerminals: [WorkspaceID: [TerminalTab]] = [:]
    private var workspaceDots: [WorkspaceID: ActivityDot] = [:]
    private var tabDotsWorkspace: WorkspaceID?
    private var tabDots: [TabID: ActivityDot] = [:]

    public private(set) var attachedSelection: TerminalSelection?
    public private(set) var terminal: TerminalSnapshot = TerminalSnapshot()
    public private(set) var activeTaskPrompt: TaskPrompt?
    public private(set) var lastTaskStarted: TaskStarted?
    public private(set) var activeClosedNotice: ClosedNotice?
    public private(set) var toastMessage: String?

    private var systemIsDark: Bool = true
    private var isSceneActive: Bool = true
    private var lastFit: TerminalSize?

    public init(store: HostStore) {
        self.store = store
        self.preferences = store.loadPreferences()
        self.hosts = store.loadHosts()
        let selectedID = store.loadSelectedHostID()
        self.activeHost = hosts.first(where: { $0.id == selectedID }) ?? hosts.first
    }

    public var workspaces: [Workspace] {
        rawWorkspaces.map { ws in
            ws.withDot(ws.isOpen ? workspaceDots[ws.id] : nil)
        }
    }

    public func terminals(for workspaceID: WorkspaceID) -> [TerminalTab] {
        let list = rawTerminals[workspaceID] ?? []
        guard tabDotsWorkspace == workspaceID else { return list }
        return list.map { $0.withDot(tabDots[$0.tabID]) }
    }

    public var reconnectBanner: String? {
        switch connection {
        case .reconnecting(let attempt):
            return attempt <= 1 ? "Reconnecting…" : "Reconnecting (attempt \(attempt))…"
        case .serverStopped:
            return "Xenon remote stopped on host."
        case .revoked:
            return "Device access was revoked. Pair again."
        default:
            return nil
        }
    }

    // MARK: - Lifecycle & Hosts

    public func start() async {
        guard let host = activeHost else { return }
        await connect(to: host)
    }

    public func setSceneActive(_ active: Bool) async {
        guard active != isSceneActive else { return }
        isSceneActive = active
        if active {
            if let host = activeHost {
                await connect(to: host)
            }
        } else {
            await transport.disconnect()
            connection = .disconnected
        }
    }

    public func pair(_ target: PairingTarget, deviceLabel: String) async throws(RemoteError) {
        let result = try await transport.pair(target: target, deviceLabel: deviceLabel)
        var list = store.loadHosts()
        let profile: HostProfile
        if let idx = list.firstIndex(where: { $0.endpoint == target.endpoint }) {
            list[idx].hostName = result.hostName
            list[idx].lastUsedAt = Date()
            profile = list[idx]
        } else {
            profile = HostProfile(hostName: result.hostName, endpoint: target.endpoint)
            list.insert(profile, at: 0)
        }
        store.saveToken(result.token, for: profile.id)
        store.saveHosts(list)
        store.saveSelectedHostID(profile.id)
        hosts = list.sorted { $0.lastUsedAt > $1.lastUsedAt }
        activeHost = profile
        await connect(to: profile)
    }

    public func switchHost(_ id: HostID) async {
        guard let host = hosts.first(where: { $0.id == id }) else { return }
        activeHost = host
        store.saveSelectedHostID(host.id)
        attachedSelection = nil
        rawWorkspaces = []
        rawTerminals = [:]
        workspaceDots = [:]
        tabDots = [:]
        terminal = TerminalSnapshot()
        await connect(to: host)
    }

    public func removeHost(_ id: HostID) async {
        store.deleteToken(for: id)
        hosts.removeAll { $0.id == id }
        store.saveHosts(hosts)
        if activeHost?.id == id {
            await transport.disconnect()
            activeHost = hosts.first
            store.saveSelectedHostID(activeHost?.id)
            connection = .disconnected
            if let next = activeHost {
                await connect(to: next)
            }
        }
    }

    private func connect(to host: HostProfile) async {
        guard let token = store.loadToken(for: host.id) else {
            connection = .revoked
            return
        }
        await transport.connect(endpoint: host.endpoint, token: token) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleTransportEvent(event)
            }
        }
        try? await refreshWorkspaces()
    }

    // MARK: - REST

    public func refreshWorkspaces() async throws(RemoteError) {
        let (endpoint, token) = try activeCredentials()
        rawWorkspaces = try await transport.fetchWorkspaces(endpoint: endpoint, token: token)
    }

    @discardableResult
    public func refreshTerminals(workspaceID: WorkspaceID) async throws(RemoteError) -> [TerminalTab] {
        let (endpoint, token) = try activeCredentials()
        let tabs = try await transport.fetchTerminals(endpoint: endpoint, token: token, workspaceID: workspaceID)
        rawTerminals[workspaceID] = tabs
        return tabs
    }

    public func createTerminal(workspaceID: WorkspaceID) async throws(RemoteError) -> TerminalTab {
        let (endpoint, token) = try activeCredentials()
        let tab = try await transport.createTerminal(endpoint: endpoint, token: token, workspaceID: workspaceID)
        var existing = rawTerminals[workspaceID] ?? []
        existing.append(tab)
        rawTerminals[workspaceID] = existing
        try? await refreshWorkspaces()
        return tab
    }

    public func closeTerminal(workspaceID: WorkspaceID, tabID: TabID) async throws(RemoteError) {
        let (endpoint, token) = try activeCredentials()
        try await transport.closeTerminal(endpoint: endpoint, token: token, workspaceID: workspaceID, tabID: tabID)
        rawTerminals[workspaceID]?.removeAll { $0.tabID == tabID }
        if attachedSelection == TerminalSelection(workspaceID: workspaceID, tabID: tabID) {
            await detach()
        }
        try? await refreshWorkspaces()
    }

    public func closeWorkspace(workspaceID: WorkspaceID) async throws(RemoteError) {
        let (endpoint, token) = try activeCredentials()
        try await transport.closeWorkspace(endpoint: endpoint, token: token, workspaceID: workspaceID)
        if attachedSelection?.workspaceID == workspaceID {
            await detach()
        }
        try? await refreshWorkspaces()
    }

    public func fetchTasks(workspaceID: WorkspaceID) async throws(RemoteError) -> [WorkspaceTask] {
        let (endpoint, token) = try activeCredentials()
        return try await transport.fetchTasks(endpoint: endpoint, token: token, workspaceID: workspaceID)
    }

    public func fetchWorklist(workspaceID: WorkspaceID) async throws(RemoteError) -> Worklist {
        let (endpoint, token) = try activeCredentials()
        return try await transport.fetchWorklist(endpoint: endpoint, token: token, workspaceID: workspaceID)
    }

    public func editWorklist(workspaceID: WorkspaceID, action: WorklistAction) async throws(RemoteError) -> Worklist {
        let (endpoint, token) = try activeCredentials()
        return try await transport.editWorklist(endpoint: endpoint, token: token, workspaceID: workspaceID, action: action)
    }

    public func uploadImage(_ rawData: Data) async throws(RemoteError) -> String {
        let (endpoint, token) = try activeCredentials()
        return try await transport.uploadImage(endpoint: endpoint, token: token, rawData: rawData)
    }

    // MARK: - Terminal & Task Actions

    public var lastSavedSelection: TerminalSelection? {
        guard let hostID = activeHost?.id else { return nil }
        return store.loadLastSelection(for: hostID)
    }

    public func attach(workspaceID: WorkspaceID, tabID: TabID) async {
        let selection = TerminalSelection(workspaceID: workspaceID, tabID: tabID)
        attachedSelection = selection
        if let hostID = activeHost?.id {
            store.saveLastSelection(selection, for: hostID)
        }
        activeClosedNotice = nil
        var buf = TerminalBuffer()
        buf.clear()
        var styles = terminal.styles
        styles.reset(theme: styles.theme)
        terminal = TerminalSnapshot(buffer: buf, styles: styles, lastFrameAt: nil)
        await transport.send(.attach(workspaceID: workspaceID, tabID: tabID))
        if let lastFit {
            await transport.send(.fit(cols: lastFit.cols, rows: lastFit.rows))
        }
    }

    public func detach() async {
        attachedSelection = nil
        await transport.send(.detach)
    }

    public func handle(_ event: TerminalSurfaceEvent) async {
        switch event {
        case .fit(let size):
            lastFit = size
            await transport.send(.fit(cols: size.cols, rows: size.rows))
        case .scroll(let report):
            await transport.send(.scroll(
                epoch: report.epoch,
                top: report.topLine,
                follow: report.follow,
                lines: report.visibleLines
            ))
        case .text(let data):
            await transport.send(.text(data))
        case .key(let key):
            await transport.send(.key(key))
        case .click(let cell):
            await transport.send(.click(col: cell.col, row: cell.row))
        case .altWheel(let wheel):
            await transport.send(.wheel(rows: wheel.rows, col: wheel.cell.col, row: wheel.cell.row))
        case .openLink:
            break
        }
    }

    /// Waits 150ms between text and Enter so paste-detecting TUI agents (Codex, Claude) don't swallow Enter.
    public func submitMessage(_ text: String) async {
        if !text.isEmpty {
            await transport.send(.text(text))
            try? await Task.sleep(for: .milliseconds(150))
        }
        await transport.send(.key(.enter))
    }

    public func setLowBandwidth(_ enabled: Bool) async {
        preferences.lowBandwidth = enabled
        store.savePreferences(preferences)
        await transport.send(.bandwidth(low: enabled))
    }

    public func setAppearance(_ mode: AppearanceMode, systemIsDark: Bool) async {
        self.systemIsDark = systemIsDark
        preferences.appearance = mode
        store.savePreferences(preferences)
        await transport.send(.appearance(wireAppearance(for: mode, systemIsDark: systemIsDark)))
    }

    public func setFontSize(_ size: Double) {
        preferences.fontSize = min(28, max(9, size))
        store.savePreferences(preferences)
    }

    public func setInputMode(_ mode: TerminalInputMode) {
        preferences.inputMode = mode
        store.savePreferences(preferences)
    }

    public func runTask(workspaceID: WorkspaceID, label: String) async {
        await transport.send(.runTask(workspaceID: workspaceID, label: label))
    }

    public func answerTaskPrompt(token: UInt64, value: String?) async {
        activeTaskPrompt = nil
        await transport.send(.taskInput(token: token, value: value))
    }

    public func clearToast() {
        toastMessage = nil
    }

    public func consumeTaskStarted() {
        lastTaskStarted = nil
    }

    // MARK: - Incoming Transport Events

    private func handleTransportEvent(_ event: TransportEvent) {
        switch event {
        case .state(let next):
            connection = next
            if next == .revoked, let id = activeHost?.id {
                store.deleteToken(for: id)
            }
        case .server(let msg):
            handleServerEvent(msg)
        }
    }

    private func handleServerEvent(_ msg: WireServerEvent) {
        switch msg {
        case .ready(let theme, let hostName, let build):
            var styles = StyleTable(theme: theme)
            styles.reset(theme: theme)
            terminal = TerminalSnapshot(buffer: terminal.buffer, styles: styles, lastFrameAt: terminal.lastFrameAt)
            updateActiveHostMetadata(hostName: hostName, build: build)
            Task {
                await transport.send(.bandwidth(low: preferences.lowBandwidth))
                await transport.send(.appearance(wireAppearance(for: preferences.appearance, systemIsDark: systemIsDark)))
                if let attachedSelection {
                    await transport.send(.attach(workspaceID: attachedSelection.workspaceID, tabID: attachedSelection.tabID))
                    if let lastFit {
                        await transport.send(.fit(cols: lastFit.cols, rows: lastFit.rows))
                    }
                }
                try? await refreshWorkspaces()
            }
        case .theme(let theme):
            var styles = terminal.styles
            styles.updateTheme(theme)
            terminal = TerminalSnapshot(buffer: terminal.buffer, styles: styles, lastFrameAt: terminal.lastFrameAt)
        case .styles(let added):
            var styles = terminal.styles
            styles.merge(added)
            terminal = TerminalSnapshot(buffer: terminal.buffer, styles: styles, lastFrameAt: terminal.lastFrameAt)
        case .lines(let delta):
            var buffer = terminal.buffer
            buffer.apply(delta)
            terminal = TerminalSnapshot(buffer: buffer, styles: terminal.styles, lastFrameAt: Date())
        case .dots(let wsDots, let wsID, let tDots):
            workspaceDots = wsDots
            tabDotsWorkspace = wsID
            tabDots = tDots
        case .closed(let notice):
            activeClosedNotice = notice
            if notice == .revoked {
                connection = .revoked
                if let id = activeHost?.id { store.deleteToken(for: id) }
            } else if notice == .serverStopping {
                connection = .serverStopped
            }
        case .taskInput(let prompt):
            activeTaskPrompt = prompt
        case .taskStarted(let started):
            lastTaskStarted = started
        case .error(let msg):
            toastMessage = msg
        case .pong, .unknown:
            break
        }
    }

    private func updateActiveHostMetadata(hostName: String, build: String) {
        guard var host = activeHost else { return }
        if !hostName.isEmpty { host.hostName = hostName }
        host.serverBuild = build
        host.lastUsedAt = Date()
        activeHost = host
        if let idx = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[idx] = host
            store.saveHosts(hosts)
        }
    }

    private func activeCredentials() throws(RemoteError) -> (HostEndpoint, String) {
        guard let host = activeHost else { throw .notConnected }
        guard let token = store.loadToken(for: host.id) else { throw .unauthorized }
        return (host.endpoint, token)
    }

    private func wireAppearance(for mode: AppearanceMode, systemIsDark: Bool) -> String? {
        switch mode {
        case .host: nil
        case .dark: "dark"
        case .light: "light"
        case .system: systemIsDark ? "dark" : "light"
        }
    }
}
