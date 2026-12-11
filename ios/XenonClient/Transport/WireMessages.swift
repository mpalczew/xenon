import Foundation

internal struct WirePairRequest: Encodable, Sendable {
    let code: String
    let label: String
}

internal struct WirePairResponse: Decodable, Sendable {
    let token: String
    let hostName: String
}

internal struct WireErrorResponse: Decodable, Sendable {
    let error: String?
    let msg: String?
}

internal struct WireUploadResponse: Decodable, Sendable {
    let path: String
}

internal struct WireWorkspace: Decodable, Sendable {
    let id: String
    let name: String
    let open: Bool?
    let root: String?
    let dot: String?
    let terminals: Int?

    func toDomain() -> Workspace {
        Workspace(
            id: WorkspaceID(id),
            name: name,
            isOpen: open ?? false,
            rootPath: root ?? "",
            dot: dot.flatMap(ActivityDot.init(rawValue:)),
            terminalCount: terminals ?? 0
        )
    }
}

internal struct WireTerminal: Decodable, Sendable {
    let tabId: UInt64
    let title: String?
    let cwd: String
    let dot: String?

    func toDomain() -> TerminalTab {
        TerminalTab(
            tabID: TabID(tabId),
            title: title,
            cwd: cwd,
            dot: dot.flatMap(ActivityDot.init(rawValue:))
        )
    }
}

internal struct WireTask: Decodable, Sendable {
    let label: String
    let detail: String?
    let command: String
    let `default`: Bool?
    let unsupported: String?

    func toDomain() -> WorkspaceTask {
        WorkspaceTask(
            label: label,
            detail: detail,
            command: command,
            isDefault: `default` ?? false,
            unsupportedReason: unsupported
        )
    }
}

internal struct WireWorklist: Decodable, Sendable {
    let groups: [WireWorklistGroup]
    let notice: String?
    let undo: UInt64?

    func toDomain() -> Worklist {
        Worklist(groups: groups.map { $0.toDomain() }, notice: notice, undoToken: undo)
    }
}

internal struct WireWorklistGroup: Decodable, Sendable {
    let place: String
    let label: String
    let items: [WireWorklistItem]

    func toDomain() -> WorklistGroup {
        WorklistGroup(
            place: WorklistGroupID(place),
            label: label,
            items: items.map { $0.toDomain() }
        )
    }
}

internal struct WireWorklistItem: Decodable, Sendable {
    let key: String
    let title: String
    let details: String?
    let done: Bool?
    let editable: Bool

    func toDomain() -> WorklistItem {
        let status: WorklistItem.Status = done.map { .task(done: $0) } ?? .note
        return WorklistItem(
            id: WorklistItemID(key),
            title: title,
            details: details ?? "",
            status: status,
            isEditable: editable
        )
    }
}

internal struct WireWorklistEdit: Encodable, Sendable {
    let op: String
    let item: String?
    let done: Bool?
    let place: String?
    let title: String?
    let token: UInt64?

    init(_ action: WorklistAction) {
        switch action {
        case .setDone(let itemID, let done):
            self.op = "setDone"
            self.item = itemID.rawValue
            self.done = done
            self.place = nil
            self.title = nil
            self.token = nil
        case .add(let place, let title):
            self.op = "add"
            self.item = nil
            self.done = nil
            self.place = place.rawValue
            self.title = title
            self.token = nil
        case .remove(let itemID):
            self.op = "remove"
            self.item = itemID.rawValue
            self.done = nil
            self.place = nil
            self.title = nil
            self.token = nil
        case .undo(let token):
            self.op = "undo"
            self.item = nil
            self.done = nil
            self.place = nil
            self.title = nil
            self.token = token
        }
    }
}

internal struct WireTheme: Decodable, Sendable {
    let bg: String
    let fg: String
    let cursor: String

    func toDomain() -> TerminalTheme {
        TerminalTheme(
            background: RGBColor(hex: bg) ?? TerminalTheme.defaultDark.background,
            foreground: RGBColor(hex: fg) ?? TerminalTheme.defaultDark.foreground,
            cursor: RGBColor(hex: cursor) ?? TerminalTheme.defaultDark.cursor
        )
    }
}

internal struct WireStyle: Decodable, Sendable {
    let fg: String?
    let bg: String?
    let f: UInt8?
    let h: String?

    func toDomain() -> RawTerminalStyle {
        let link = h.flatMap(Self.validatedURL)
        return RawTerminalStyle(
            foreground: fg.flatMap(RGBColor.init(hex:)),
            background: bg.flatMap(RGBColor.init(hex:)),
            flags: TerminalStyleFlags(rawValue: f ?? 0),
            hyperlink: link
        )
    }

    private static func validatedURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "file"
        else {
            return nil
        }
        return url
    }
}

internal struct WireCursor: Decodable, Sendable {
    let r: UInt16
    let c: UInt16
    let s: String

    func toDomain() -> TerminalCursor {
        let shape: TerminalCursor.Shape = switch s {
        case "bar": .bar
        case "underline": .underline
        default: .block
        }
        return TerminalCursor(row: r, col: c, shape: shape)
    }
}

internal struct WireSpan: Decodable, Sendable {
    let text: String
    let styleID: UInt32

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        text = try container.decode(String.self)
        styleID = try container.decode(UInt32.self)
    }
}

internal struct WireLine: Decodable, Sendable {
    let number: UInt64
    let spans: [WireSpan]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        number = try container.decode(UInt64.self)
        spans = try container.decode([WireSpan].self)
    }
}

internal struct WireTaskOption: Decodable, Sendable {
    let label: String
    let value: String
}

internal enum WireServerEvent: Sendable {
    case ready(theme: TerminalTheme, hostName: String, build: String)
    case theme(TerminalTheme)
    case styles([UInt32: RawTerminalStyle])
    case lines(LinesDelta)
    case dots(workspaces: [WorkspaceID: ActivityDot], workspaceID: WorkspaceID?, tabs: [TabID: ActivityDot])
    case closed(ClosedNotice)
    case taskInput(TaskPrompt)
    case taskStarted(TaskStarted)
    case error(String)
    case pong
    case unknown
}

internal struct WireServerEnvelope: Decodable, Sendable {
    let event: WireServerEvent

    private enum CodingKeys: String, CodingKey {
        case t, theme, hostName, build, add
        case epoch, full, cols, rows, alt, oldest, live, top, len, set, cursor, anchor
        case workspaces, workspace, tabs
        case reason, token, id, description, `default`, kind, options
        case workspaceId, label, tabId, msg
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tag = try c.decode(String.self, forKey: .t)
        switch tag {
        case "ready":
            let theme = try c.decode(WireTheme.self, forKey: .theme).toDomain()
            let hostName = try c.decode(String.self, forKey: .hostName)
            let build = try c.decode(String.self, forKey: .build)
            event = .ready(theme: theme, hostName: hostName, build: build)
        case "theme":
            let theme = try c.decode(WireTheme.self, forKey: .theme).toDomain()
            event = .theme(theme)
        case "styles":
            let raw = try c.decode([String: WireStyle].self, forKey: .add)
            var out: [UInt32: RawTerminalStyle] = [:]
            out.reserveCapacity(raw.count)
            for (k, v) in raw {
                if let id = UInt32(k) { out[id] = v.toDomain() }
            }
            event = .styles(out)
        case "lines":
            let wireLines = try c.decode([WireLine].self, forKey: .set)
            let mapped = wireLines.map { line in
                (line.number, line.spans.map { TerminalSpan(text: $0.text, styleID: $0.styleID) })
            }
            let delta = LinesDelta(
                epoch: try c.decode(UInt32.self, forKey: .epoch),
                isFull: try c.decode(Bool.self, forKey: .full),
                cols: Int(try c.decode(UInt16.self, forKey: .cols)),
                rows: Int(try c.decode(UInt16.self, forKey: .rows)),
                isAltScreen: try c.decode(Bool.self, forKey: .alt),
                oldest: try c.decode(UInt64.self, forKey: .oldest),
                live: try c.decode(UInt64.self, forKey: .live),
                top: try c.decode(UInt64.self, forKey: .top),
                len: Int(try c.decode(UInt32.self, forKey: .len)),
                set: mapped,
                cursor: try c.decodeIfPresent(WireCursor.self, forKey: .cursor)?.toDomain(),
                anchor: try c.decodeIfPresent(UInt64.self, forKey: .anchor)
            )
            event = .lines(delta)
        case "dots":
            let rawWs = try c.decode([String: String].self, forKey: .workspaces)
            var wsDots: [WorkspaceID: ActivityDot] = [:]
            for (k, v) in rawWs {
                if let d = ActivityDot(rawValue: v) { wsDots[WorkspaceID(k)] = d }
            }
            let wsID = try c.decodeIfPresent(String.self, forKey: .workspace).map(WorkspaceID.init)
            let rawTabs = try c.decode([String: String].self, forKey: .tabs)
            var tabDots: [TabID: ActivityDot] = [:]
            for (k, v) in rawTabs {
                if let tid = UInt64(k), let d = ActivityDot(rawValue: v) {
                    tabDots[TabID(tid)] = d
                }
            }
            event = .dots(workspaces: wsDots, workspaceID: wsID, tabs: tabDots)
        case "closed":
            let reason = try c.decode(String.self, forKey: .reason)
            let notice: ClosedNotice = switch reason {
            case "revoked": .revoked
            case "serverStopping": .serverStopping
            default: .tabClosed
            }
            event = .closed(notice)
        case "taskInput":
            let token = try c.decode(UInt64.self, forKey: .token)
            let fieldID = try c.decode(String.self, forKey: .id)
            let desc = try c.decode(String.self, forKey: .description)
            let def = try c.decodeIfPresent(String.self, forKey: .default)
            let kindRaw = try c.decode(String.self, forKey: .kind)
            let opts = (try c.decodeIfPresent([WireTaskOption].self, forKey: .options) ?? [])
                .map { TaskPrompt.Option(label: $0.label, value: $0.value) }
            let kind: TaskPrompt.Kind = switch kindRaw {
            case "password": .text(isSecret: true, defaultValue: def)
            case "pick": .pick(options: opts, defaultValue: def)
            default: .text(isSecret: false, defaultValue: def)
            }
            event = .taskInput(TaskPrompt(token: token, fieldID: fieldID, description: desc, kind: kind))
        case "taskStarted":
            let wsID = WorkspaceID(try c.decode(String.self, forKey: .workspaceId))
            let label = try c.decode(String.self, forKey: .label)
            let tabID = TabID(try c.decode(UInt64.self, forKey: .tabId))
            event = .taskStarted(TaskStarted(workspaceID: wsID, label: label, tabID: tabID))
        case "error":
            event = .error(try c.decode(String.self, forKey: .msg))
        case "pong":
            event = .pong
        default:
            event = .unknown
        }
    }
}

internal enum WireClientMsg: Encodable, Sendable {
    case hello(token: String)
    case attach(workspaceID: WorkspaceID, tabID: TabID)
    case detach
    case bandwidth(low: Bool)
    case appearance(String?)
    case text(String)
    case key(TerminalKey)
    case wheel(rows: Int32, col: UInt16, row: UInt16)
    case scroll(epoch: UInt32, top: UInt64, follow: Bool, lines: UInt16)
    case click(col: UInt16, row: UInt16)
    case fit(cols: UInt16, rows: UInt16)
    case ping
    case runTask(workspaceID: WorkspaceID, label: String)
    case taskInput(token: UInt64, value: String?)

    private enum CodingKeys: String, CodingKey {
        case t, token, workspaceId, tabId, lowBandwidth, appearance, data, key
        case rows, col, row, epoch, top, follow, lines, cols, label, value
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .hello(let token):
            try c.encode("hello", forKey: .t)
            try c.encode(token, forKey: .token)
        case .attach(let wsID, let tabID):
            try c.encode("attach", forKey: .t)
            try c.encode(wsID.rawValue, forKey: .workspaceId)
            try c.encode(tabID.rawValue, forKey: .tabId)
        case .detach:
            try c.encode("detach", forKey: .t)
        case .bandwidth(let low):
            try c.encode("bandwidth", forKey: .t)
            try c.encode(low, forKey: .lowBandwidth)
        case .appearance(let val):
            try c.encode("appearance", forKey: .t)
            try c.encode(val, forKey: .appearance)
        case .text(let data):
            try c.encode("text", forKey: .t)
            try c.encode(data, forKey: .data)
        case .key(let key):
            try c.encode("key", forKey: .t)
            try c.encode(key.rawValue, forKey: .key)
        case .wheel(let rows, let col, let row):
            try c.encode("wheel", forKey: .t)
            try c.encode(rows, forKey: .rows)
            try c.encode(col, forKey: .col)
            try c.encode(row, forKey: .row)
        case .scroll(let epoch, let top, let follow, let lines):
            try c.encode("scroll", forKey: .t)
            try c.encode(epoch, forKey: .epoch)
            try c.encode(top, forKey: .top)
            try c.encode(follow, forKey: .follow)
            try c.encode(lines, forKey: .lines)
        case .click(let col, let row):
            try c.encode("click", forKey: .t)
            try c.encode(col, forKey: .col)
            try c.encode(row, forKey: .row)
        case .fit(let cols, let rows):
            try c.encode("fit", forKey: .t)
            try c.encode(cols, forKey: .cols)
            try c.encode(rows, forKey: .rows)
        case .ping:
            try c.encode("ping", forKey: .t)
        case .runTask(let wsID, let label):
            try c.encode("runTask", forKey: .t)
            try c.encode(wsID.rawValue, forKey: .workspaceId)
            try c.encode(label, forKey: .label)
        case .taskInput(let token, let value):
            try c.encode("taskInput", forKey: .t)
            try c.encode(token, forKey: .token)
            try c.encodeIfPresent(value, forKey: .value)
        }
    }
}

internal struct WireFileEntry: Decodable, Sendable {
    let path: String
    let name: String
    let kind: String
    let bytes: UInt64?
    let hidden: Bool?
    let gitStatus: String?

    func toDomain() -> FileEntry {
        FileEntry(
            path: path,
            name: name,
            kind: kind == "directory" ? .directory : .file,
            byteCount: bytes,
            isHidden: hidden ?? false,
            gitStatus: gitStatus.flatMap(FileGitStatus.init(rawValue:))
        )
    }
}

internal struct WireFileList: Decodable, Sendable {
    let dir: String
    let entries: [WireFileEntry]
    let truncated: Bool?

    func toDomain() -> FileListing {
        FileListing(
            directory: dir,
            entries: entries.map { $0.toDomain() },
            isTruncated: truncated ?? false
        )
    }
}

internal struct WireFileDocument: Decodable, Sendable {
    let path: String
    let name: String
    let content: String
    let sha256: String
    let bytes: UInt64
    let modifiedMs: UInt64?
    let readonly: Bool?

    func toDomain(workspaceID: WorkspaceID) -> WorkspaceFile {
        WorkspaceFile(
            workspaceID: workspaceID,
            path: path,
            name: name,
            content: content,
            revision: FileRevision(sha256),
            byteCount: bytes,
            modifiedAt: modifiedMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) },
            isReadOnly: readonly ?? false
        )
    }
}

internal struct WireWritePrecondition: Encodable, Sendable {
    let mode: String
    let sha256: String?

    init(_ writeMode: InternalWriteMode) {
        switch writeMode {
        case .match(let rev):
            self.mode = "match"
            self.sha256 = rev.rawValue
        case .createNew:
            self.mode = "createNew"
            self.sha256 = nil
        case .force:
            self.mode = "force"
            self.sha256 = nil
        }
    }
}

internal struct WireWriteFileRequest: Encodable, Sendable {
    let path: String
    let content: String
    let precondition: WireWritePrecondition
}

internal struct WireWriteFileResponse: Decodable, Sendable {
    let path: String
    let sha256: String
    let bytes: UInt64
    let modifiedMs: UInt64?
}

internal struct WireFileConflict: Decodable, Sendable {
    let error: String?
    let reason: String
    let current: WireFileDocument?

    func toDomain(workspaceID: WorkspaceID) -> FileConflict {
        let mapped: FileConflict.Reason = switch reason {
        case "deletedOnDisk": .deletedOnDisk
        case "alreadyExists": .alreadyExists
        default: .modifiedOnDisk
        }
        return FileConflict(reason: mapped, diskFile: current?.toDomain(workspaceID: workspaceID))
    }
}

internal struct WireFileOpRequest: Encodable, Sendable {
    let op: String
    let path: String?
    let from: String?
    let to: String?

    init(_ operation: FileOperation) {
        switch operation {
        case .mkdir(let path):
            self.op = "mkdir"
            self.path = path
            self.from = nil
            self.to = nil
        case .rename(let from, let to):
            self.op = "rename"
            self.path = nil
            self.from = from
            self.to = to
        case .delete(let path):
            self.op = "delete"
            self.path = path
            self.from = nil
            self.to = nil
        }
    }
}

internal struct WireAIItem: Decodable, Sendable {
    let name: String
    let path: String
    let displayPath: String
    let description: String?
    let command: String?

    func toDomain() -> AIItem {
        AIItem(
            name: name,
            path: path,
            displayPath: displayPath,
            description: description,
            command: command
        )
    }
}

internal struct WireAIInventory: Decodable, Sendable {
    let skills: [WireAIItem]
    let instructions: [WireAIItem]
    let config: [WireAIItem]
    let globalSkills: [WireAIItem]

    func toDomain() -> AIInventory {
        AIInventory(
            skills: skills.map { $0.toDomain() },
            instructions: instructions.map { $0.toDomain() },
            config: config.map { $0.toDomain() },
            globalSkills: globalSkills.map { $0.toDomain() }
        )
    }
}
