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

    private var rawWorkspaces: [Workspace] = []
    private var rawTerminals: [WorkspaceID: [TerminalTab]] = [:]
    private var workspaceDots: [WorkspaceID: ActivityDot] = [:]
    private var tabDotsWorkspace: WorkspaceID?
    private var tabDots: [TabID: ActivityDot] = [:]

    public private(set) var attachedSelection: TerminalSelection?
    public private(set) var terminal: TerminalSnapshot = TerminalSnapshot()
    public private(set) var activeTaskPrompt: TaskPrompt?
    public private(set) var lastTaskStarted: TaskStarted?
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
        do {
            try await transport.closeTerminal(endpoint: endpoint, token: token, workspaceID: workspaceID, tabID: tabID)
        } catch .server(let msg) where msg == "not found" {
            // Already exited on the host; still clean up locally.
        }
        rawTerminals[workspaceID]?.removeAll { $0.tabID == tabID }
        if attachedSelection == TerminalSelection(workspaceID: workspaceID, tabID: tabID) {
            await detach()
        }
        _ = try? await refreshTerminals(workspaceID: workspaceID)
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
        var styles = terminal.styles
        styles.reset(theme: styles.theme)
        terminal = TerminalSnapshot(buffer: TerminalBuffer(), styles: styles)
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
        case .openLink, .openPath:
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

    /// Attaches to the workspace's target terminal if not already attached, then sends text.
    public func insertTerminalText(
        _ text: String,
        in workspaceID: WorkspaceID,
        preferredTabID: TabID? = nil
    ) async {
        let tabs = terminals(for: workspaceID)
        let targetTabID = preferredTabID.flatMap { id in tabs.contains(where: { $0.tabID == id }) ? id : nil }
            ?? tabs.first?.tabID
        guard let targetTabID else { return }
        let target = TerminalSelection(workspaceID: workspaceID, tabID: targetTabID)
        if attachedSelection != target {
            await attach(workspaceID: workspaceID, tabID: targetTabID)
        }
        await transport.send(.text(text))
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

    public func setVimMode(_ enabled: Bool) {
        preferences.vimMode = enabled
        store.savePreferences(preferences)
    }

    public func runTask(workspaceID: WorkspaceID, label: String) async {
        await transport.send(.runTask(workspaceID: workspaceID, label: label))
    }

    public func answerTaskPrompt(token: UInt64, value: String?) async {
        activeTaskPrompt = nil
        await transport.send(.taskInput(token: token, value: value))
    }

    public func showToast(_ message: String) {
        toastMessage = message
    }

    public func clearToast() {
        toastMessage = nil
    }

    public func consumeTaskStarted() {
        lastTaskStarted = nil
    }

    public func listFiles(
        workspaceID: WorkspaceID,
        directory: String = "",
        includeHidden: Bool = false
    ) async throws(RemoteError) -> FileListing {
        let (endpoint, token) = try activeCredentials()
        return try await transport.fetchFiles(
            endpoint: endpoint,
            token: token,
            workspaceID: workspaceID,
            directory: directory,
            includeHidden: includeHidden
        )
    }

    public func searchFiles(
        workspaceID: WorkspaceID,
        query: String,
        includeHidden: Bool = false
    ) async throws(RemoteError) -> [FileEntry] {
        let (endpoint, token) = try activeCredentials()
        return try await transport.searchFiles(
            endpoint: endpoint,
            token: token,
            workspaceID: workspaceID,
            query: query,
            includeHidden: includeHidden
        )
    }

    public func openDocument(workspaceID: WorkspaceID, path: String) -> WorkspaceDocument {
        let hostID = activeHost?.id ?? HostID()
        return WorkspaceDocument(hostID: hostID, workspaceID: workspaceID, path: path, session: self)
    }

    public func openExistingDocument(workspaceID: WorkspaceID, path: String) async -> WorkspaceDocument? {
        guard let hostID = activeHost?.id else { return nil }
        do {
            let file = try await readFile(hostID: hostID, workspaceID: workspaceID, path: path)
            return WorkspaceDocument(
                hostID: hostID,
                workspaceID: workspaceID,
                path: path,
                session: self,
                initial: file
            )
        } catch .binaryFile {
            return WorkspaceDocument(hostID: hostID, workspaceID: workspaceID, path: path, session: self)
        } catch {
            return nil
        }
    }

    public func createFile(
        workspaceID: WorkspaceID,
        path: String,
        initialContent: String = ""
    ) async throws(RemoteError) -> WorkspaceDocument {
        guard let host = activeHost else { throw .notConnected }
        let (endpoint, token) = try activeCredentials()
        let res = try await transport.writeFile(
            endpoint: endpoint,
            token: token,
            workspaceID: workspaceID,
            path: path,
            content: initialContent,
            mode: .createNew
        )
        switch res {
        case .saved(let revision, let byteCount, let modifiedAt):
            let file = WorkspaceFile(
                workspaceID: workspaceID,
                path: path,
                name: (path as NSString).lastPathComponent,
                content: initialContent,
                revision: revision,
                byteCount: byteCount,
                modifiedAt: modifiedAt,
                isReadOnly: false
            )
            return WorkspaceDocument(
                hostID: host.id,
                workspaceID: workspaceID,
                path: path,
                session: self,
                initial: file
            )
        case .conflict:
            throw .server("File already exists.")
        }
    }

    public func performFileOp(
        workspaceID: WorkspaceID,
        operation: FileOperation
    ) async throws(RemoteError) {
        let (endpoint, token) = try activeCredentials()
        try await transport.performFileOp(
            endpoint: endpoint,
            token: token,
            workspaceID: workspaceID,
            operation: operation
        )
    }

    internal func readFile(
        hostID: HostID,
        workspaceID: WorkspaceID,
        path: String
    ) async throws(RemoteError) -> WorkspaceFile {
        guard activeHost?.id == hostID else { throw .notConnected }
        let (endpoint, token) = try activeCredentials()
        return try await transport.readFile(
            endpoint: endpoint,
            token: token,
            workspaceID: workspaceID,
            path: path
        )
    }

    public func fetchAI(workspaceID: WorkspaceID) async throws(RemoteError) -> AIInventory {
        let (endpoint, token) = try activeCredentials()
        return try await transport.fetchAI(endpoint: endpoint, token: token, workspaceID: workspaceID)
    }

    public func fetchRawFile(
        workspaceID: WorkspaceID,
        path: String
    ) async throws(RemoteError) -> RawHostFile {
        let (endpoint, token) = try activeCredentials()
        return try await transport.fetchRawFile(
            endpoint: endpoint,
            token: token,
            workspaceID: workspaceID,
            path: path
        )
    }

    public func fetchWorkspaceIcon(workspaceID: WorkspaceID) async throws(RemoteError) -> RawHostFile? {
        let (endpoint, token) = try activeCredentials()
        return try await transport.fetchWorkspaceIcon(
            endpoint: endpoint,
            token: token,
            workspaceID: workspaceID
        )
    }

    internal func downloadRawFile(
        hostID: HostID,
        workspaceID: WorkspaceID,
        path: String
    ) async throws(RemoteError) -> URL {
        guard activeHost?.id == hostID else { throw .notConnected }
        let (endpoint, token) = try activeCredentials()
        return try await transport.downloadRawFile(
            endpoint: endpoint,
            token: token,
            workspaceID: workspaceID,
            path: path
        )
    }

    internal func writeFile(
        hostID: HostID,
        workspaceID: WorkspaceID,
        path: String,
        content: String,
        mode: InternalWriteMode
    ) async throws(RemoteError) -> InternalWriteResult {
        guard activeHost?.id == hostID else { throw .notConnected }
        let (endpoint, token) = try activeCredentials()
        return try await transport.writeFile(
            endpoint: endpoint,
            token: token,
            workspaceID: workspaceID,
            path: path,
            content: content,
            mode: mode
        )
    }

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
        case .ready(let theme, let hostName, _):
            terminal = TerminalSnapshot(buffer: terminal.buffer, styles: StyleTable(theme: theme))
            updateActiveHostMetadata(hostName: hostName)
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
            terminal = TerminalSnapshot(buffer: terminal.buffer, styles: styles)
        case .styles(let added):
            var styles = terminal.styles
            styles.merge(added)
            terminal = TerminalSnapshot(buffer: terminal.buffer, styles: styles)
        case .lines(let delta):
            var buffer = terminal.buffer
            buffer.apply(delta)
            terminal = TerminalSnapshot(buffer: buffer, styles: terminal.styles)
        case .dots(let wsDots, let wsID, let tDots):
            workspaceDots = wsDots
            tabDotsWorkspace = wsID
            tabDots = tDots
        case .closed(let notice):
            switch notice {
            case .tabClosed:
                if let closed = attachedSelection {
                    rawTerminals[closed.workspaceID]?.removeAll { $0.tabID == closed.tabID }
                    attachedSelection = nil
                    terminal = TerminalSnapshot(buffer: TerminalBuffer(), styles: terminal.styles)
                    Task {
                        _ = try? await refreshTerminals(workspaceID: closed.workspaceID)
                        try? await refreshWorkspaces()
                    }
                }
            case .revoked:
                connection = .revoked
                if let id = activeHost?.id { store.deleteToken(for: id) }
            case .serverStopping:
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

    private func updateActiveHostMetadata(hostName: String) {
        guard var host = activeHost else { return }
        if !hostName.isEmpty { host.hostName = hostName }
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
