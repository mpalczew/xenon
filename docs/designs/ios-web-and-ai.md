# iOS Web tab & AI sidebar boundary

## Problem

On iPadOS (13" iPad Pro) and iPhone, Xenon's client has two gaps compared to desktop:

1. **Minimal Web tab (like [web-tab.md](web-tab.md)):** Terminal `http`/`https` taps
   currently jump out to Safari, and there is no in-app Web tab for browsing web URLs or
   viewing local Linux HTML mocks (`file:///...`, `/...`, `~/...`, or relative
   `.html`/`.htm` paths) with back/forward, address bar progress, page title, and Open
   in Safari / Open in Editor.
2. **AI sidebar tab:** `xenon_store::scan_ai` is only wired to desktop GTK. Exposing it
   over `xenon_phone` into `ios/XenonClient` lets `ios/XenonApp` render the Hybrid A AI
   sidebar (Skills with title + full monospace path + `/cmd` insert, Instructions,
   Config, collapsible Global).

Constraints from grounding:

- `ios/BUILD.bazel` + `bin/check ios`: `XenonClient` is pure Swift 6 with zero
  `UIKit`/`SwiftUI`/`WebKit` imports; `XenonApp` owns SwiftUI/UIKit/`WKWebView`.
- `scripts/check-rust-shape`: every `.rs` file must stay `<= 500` lines, `<= 21` fn
  items, `<= 7` pub fns (`crates/xenon_phone/src/files/mod.rs` is currently 496 lines).
- Host files live on Linux behind Bearer-authenticated `crates/xenon_phone` (`GET
  /api/workspaces/:id/file?path=...&raw=1`, where `resolve_read` already supports
  workspace-relative, `/abs`, and `~/...` paths, and `write_file` requires
  workspace-relative paths for editable files).
- `WKWebView` forbids custom `WKURLSchemeHandler` for `http`/`https`/`file`, does not
  forward `Authorization` headers onto subresources, and `content_type_for` in
  `xenon_phone` currently returns `application/octet-stream` under
  `X-Content-Type-Options: nosniff` for `.html`/`.css`/`.js`.

## Usage (caller's view)

```swift
// 1. Terminal link tap & header globe button (TerminalSessionView.swift)
case .openLink(let url):
    if url.scheme == "http" || url.scheme == "https" {
        onOpenWeb(url.absoluteString)
    } else if url.isFileURL, WebAddress.isHTMLPath(TerminalLink.stripLineSuffix(url.path)) {
        onOpenWeb(url.absoluteString)
    } else if url.isFileURL {
        Task { await openTappedPath(url.path, cwd: tab.cwd, fallbackClick: nil) }
    } else {
        openURL(url)
    }

Button { onOpenWeb(nil) } label: { Image(systemName: "globe") }
    .keyboardShortcut("l", modifiers: [.command, .shift])
```

```swift
// 2. WebTab navigation & toolbar (WebTabView.swift)
// Bare input defaults to https://; file://, /..., ~/..., or local *.html loads from host.
tab.navigate(to: addressInput)

// Trailing action in address bar: Open in Safari for http(s), Open in Editor for host files.
if let safariURL = tab.safariURL {
    Button { openURL(safariURL) } label: { Image(systemName: "safari") }
} else if let hostPath = tab.hostFilePath {
    Button { onOpenInEditor(hostPath) } label: { Image(systemName: "doc.text") }
}
```

```swift
// 3. AI sidebar (AISidebarView.swift -> XenonSession)
let inventory = try await session.fetchAI(workspaceID: workspace.id)
onOpenFile(item.path)                                             // tap row -> FileTabView
if let cmd = item.command {
    Task { await session.insertTerminalText("\(cmd) ", in: workspace.id) } // tap /cmd -> PTY
}
```

## Shape

### Module map

```text
crates/xenon_phone/src/
  files/mod.rs               # stays <500 lines; delegates raw read to files/raw.rs
  files/raw.rs               # new: read_raw_file + content_type_for (html/css/js/json/txt/svg/fonts/images/pdf)
  host.rs                    # Phone::ai_inventory(&self, workspace_id) -> Result<AiInventoryWire, String>
  remote/protocol.rs         # AiItemWire, AiInventoryWire
  remote/server.rs           # GET /api/workspaces/:id/ai

ios/XenonClient/             # Pure Swift 6 (no UIKit/SwiftUI/WebKit)
  Domain/AIModels.swift      # AIItem, AIInventory, RawHostFile
  Domain/TerminalInput.swift # TerminalLink.urlRegex adds file://
  Transport/WireMessages.swift   # internal WireAIItem, WireAIInventory
  Transport/RemoteTransport.swift# fetchAI + shared fetchRawData backing downloadRawFile & fetchRawFile
  XenonSession.swift         # fetchAI(workspaceID:), fetchRawFile(workspaceID:path:), insertTerminalText(_:in:)

ios/XenonApp/
  Web/WebAddress.swift       # pure input parser (https:// default vs host file) + xenon-host:// URL codec
  Web/WebTab.swift           # @MainActor @Observable single owner of WKWebView + WKURLSchemeHandler + KVO
  Views/WebTabView.swift     # back/forward, address field w/ progress bar, Safari/Editor button, close (Cmd+W)
  Views/AISidebarView.swift  # Hybrid A sidebar (Skills w/ path + /cmd, Instructions, Config, collapsible Global)
  Views/TerminalSessionView.swift # tabStrip includes openWebTabs; trailingActions adds globe; .openLink routes to WebTab
  Views/RootShellView.swift  # unified WorkspaceTab (.terminal/.file/.web); 3-icon SidebarPage (.workspaces/.files/.ai)
```

### Core types & signatures

```rust
// crates/xenon_phone/src/remote/protocol.rs
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AiItemWire {
    pub name: String,
    /// Workspace-relative when inside canonical workspace root (editable in FileTabView),
    /// else `~/...` or `/...` (read-only in resolve_read).
    pub path: String,
    pub display_path: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
}

#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AiInventoryWire {
    pub skills: Vec<AiItemWire>,
    pub instructions: Vec<AiItemWire>,
    pub config: Vec<AiItemWire>,
    pub global_skills: Vec<AiItemWire>,
}
```

```swift
// ios/XenonClient/Domain/AIModels.swift
public struct AIItem: Identifiable, Hashable, Sendable {
    public var id: String { "\(displayPath):\(command ?? "")" }
    public let name: String
    public let path: String
    public let displayPath: String
    public let description: String?
    public let command: String?
}

public struct AIInventory: Hashable, Sendable {
    public let skills: [AIItem]
    public let instructions: [AIItem]
    public let config: [AIItem]
    public let globalSkills: [AIItem]
    public var isEmpty: Bool { skills.isEmpty && instructions.isEmpty && config.isEmpty && globalSkills.isEmpty }
}

public struct RawHostFile: Sendable {
    public let data: Data
    public let mimeType: String
    public let textEncodingName: String?
}

// ios/XenonClient/XenonSession.swift
public func fetchAI(workspaceID: WorkspaceID) async throws(RemoteError) -> AIInventory
public func fetchRawFile(workspaceID: WorkspaceID, path: String) async throws(RemoteError) -> RawHostFile
public func insertTerminalText(_ text: String, in workspaceID: WorkspaceID) async
```

```swift
// ios/XenonApp/Web/WebAddress.swift
enum WebAddress {
    enum Target: Equatable {
        case remote(URL)   // http or https; bare input defaults to https://
        case hostFile(URL) // xenon-host://{abs|home|ws}/...
    }

    static func isHTMLPath(_ path: String) -> Bool
    static func resolve(_ input: String, workspaceRoot: String) -> Target?
    static func display(_ url: URL?) -> String
    static func hostFilePath(from url: URL) -> String?
}

// ios/XenonApp/Web/WebTab.swift
@MainActor @Observable
final class WebTab: Identifiable {
    let id = UUID()
    let workspaceID: WorkspaceID
    let workspaceRoot: String
    let webView: WKWebView

    // Single writer: WKWebView KVO + WKNavigationDelegate
    private(set) var url: URL?
    private(set) var pageTitle: String?
    private(set) var isLoading = false
    private(set) var estimatedProgress: Double = 0
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var navigationError: String?

    var displayAddress: String { WebAddress.display(url) }
    var displayTitle: String { ... } // pageTitle -> filename(hostFile) -> host[:port] -> "New Tab"
    var safariURL: URL? { ... }      // url iff http or https
    var hostFilePath: String? { url.flatMap(WebAddress.hostFilePath) }

    init(workspaceID: WorkspaceID, workspaceRoot: String, session: XenonSession, initialInput: String?)
    func navigate(to input: String)
    func goBack()
    func goForward()
}
```

### Load-bearing invariants & boundaries

- **Single writer & single owner for Web tabs:** `WebTab` owns its `WKWebView` directly
  (stored in `RootShellView`'s `openWebTabs: [WorkspaceID: [WebTab]]`). Closing a tab
  releases the `WKWebView` automatically — no parallel registry to prune. `WKWebView`
  KVO is the sole writer of `url`, `pageTitle`, `isLoading`, `estimatedProgress`,
  `canGoBack`, `canGoForward`. Only the active tab is mounted in SwiftUI's view tree so
  hidden `WKWebView`s cannot steal iPadOS hardware keyboard focus from
  `DirectKeyInputView`.
- **Internal `xenon-host://` scheme over existing `file?raw=1`:** Maps `/abs` ->
  `xenon-host://abs/...`, `~/home` -> `xenon-host://home/...`, and relative
  `docs/mock.html` -> `xenon-host://ws/docs/mock.html`. `WebTab`'s private
  `WKURLSchemeHandler` fetches bytes via `session.fetchRawFile(workspaceID:path:)`,
  enabling relative CSS/JS/images, relative `<a href>`, `#fragment`, and native
  `WKBackForwardList`. `WebAddress.display` translates `xenon-host://` back to `/...`,
  `~/...`, or `docs/...` so the internal scheme never appears in the UI.
- **Security boundary:** `decidePolicyFor` allows `xenon-host://` navigation ONLY from a
  `xenon-host` origin or a one-shot `pendingProgrammaticURL` set by `WebTab.navigate`;
  `urlSchemeTask` rejects any request whose `mainDocumentURL` is `http`/`https`, and
  cancels/removes in-flight tasks in `webView(_:stop:)` before calling WebKit callbacks.
  `target="_blank"` on `http`/`https` opens in Safari.
- **Address parsing (`WebAddress.resolve`):** Checks explicit `://` before `:` so
  `localhost:3000` is not misparsed as scheme `"localhost"`. Bare inputs without scheme
  default to `https://` unless they start with `/`, `~/`, `./`, `../`, or are a local
  `.html`/`.htm` path.
- **Unified per-workspace tab selection:** `RootShellView` replaces
  `activeFilePathByWorkspace` with `activeTabByWorkspace: [WorkspaceID: WorkspaceTab]`
  (`.terminal(TabID)`, `.file(String)`, `.web(UUID)`) plus `lastTerminalByWorkspace`.
  Impossible dual-active states cannot occur.
- **Race-free `/cmd` insertion:** `session.insertTerminalText(_:in:)` attaches to the
  workspace's active/first terminal if needed before sending `.text(text)`.
- **3-icon iPad sidebar switcher:** `Picker` in the 236pt iPad sidebar switches to icons
  (`square.grid.2x2`, `folder`, `sparkles`) with accessibility labels so 3 segments
  never truncate, matching desktop Xenon.
- **Deliberate non-goals:** No reload button, find-in-page, web zoom, devtools, web tab
  persistence across app restarts, or URL deduplication (matching
  [web-tab.md](web-tab.md)). `HTMLPreviewView` in `FileTabView` stays as-is for live
  unsaved-buffer HTML editing.

## Synthesis decision

- **Base:** Candidate B — single-owner `WebTab` in `XenonApp`, zero
  `WebKit`/`xenon-host://` leakage in `XenonClient`, `files/raw.rs` keeping Rust files
  under the 500-line shape cap, and explicit `xenon-host://` origin isolation.
- **Taken from Candidate A:** `Open in Editor` button when viewing a host file in a Web
  tab; `xenon-host://{abs|home|ws}/...` authority encoding; explicit `://` scheme check
  for `host:port`; race-free `session.insertTerminalText(_:in:)`.
- **Rejected from Candidate A:** `WebTabRegistry` side map (split ownership requiring
  `retainOnly` sync) and putting UI-only `openDocuments`/`openWebTabs` lists into
  `XenonClient`.

## Tradeoffs accepted

- We accept a ~45-line `WKURLSchemeHandler` (`xenon-host://`) in `XenonApp`, in exchange
  for native `WKBackForwardList` and working relative CSS/JS/images/links in HTML mocks
  without breaking single-writer KVO.
- We accept ephemeral Web tabs (not persisted across app restarts), in exchange for zero
  changes to `HostStore` or `xenon_phone` session storage.
- We accept icon segments in the 236pt iPad sidebar switcher, in exchange for avoiding
  `"Worksp…"` truncation across 3 tabs.
- We accept requiring explicit `http://` for plain-HTTP local dev servers
  (`http://slopfarm:8080`), in exchange for bare domains always resolving to `https://`.

## Alternatives considered

- **`session.readFile` + `loadHTMLString(..., baseURL: nil)`:** Simpler, but sets
  `webView.url` to `about:blank` (breaking single-writer KVO and `WKBackForwardList`)
  and breaks relative CSS/JS/image assets in mocks.
- **Direct `WKWebView` loads against `http://<host>:17890/api/...?raw=1`:** WebKit
  strips custom `Authorization` headers on subresources and link navigations, and leaks
  internal API URLs into the address bar.
- **Local loopback HTTP proxy inside the iOS app:** Adds socket lifecycle and ATS
  complexity for no benefit over `WKURLSchemeHandler`.

## Open questions and risks

1. Should tapping a plain-text `.html` path in terminal output (e.g. `docs/mock.html`,
   without `file://`) open in a **Web tab** (with an `Open in Editor` button) or stay in
   **`FileTabView`** (which has the Code/Preview toggle)?
2. Should `http`/`https` link taps inside **`FileTabView`** (Markdown prose / HTML
   preview) also open in a Web tab instead of Safari?
3. **Risk:** Swift 6 strict concurrency (`-swift-version 6`) on `@MainActor`
   `WKURLSchemeHandler` + `NSKeyValueObservation` must be verified with `bin/check ios`
   during implementation.

## Next implementation step

Extract `crates/xenon_phone/src/files/raw.rs` (adding web MIME types) and implement the
iOS Web tab first (`XenonClient.fetchRawFile`, `WebAddress`, `WebTab`, `WebTabView`,
`RootShellView`/`TerminalSessionView` wiring), then deploy to TestFlight before mocking
the iOS AI tab.
