# Xenon iOS & iPadOS native remote client

Status: implemented (2026-11-28, shipped on internal TestFlight). Sketches:
zero-dependency CoreText + Swift core (A) and platform-native TextKit 2 + `formula-ios`
(B).

## Problem

Xenon's mobile remote is a single embedded web page
(`crates/xenon_phone/src/remote/page.html`) served over plain HTTP on the user's
tailnet. On iPhone and iPad, Safari and Home Screen PWA limits create friction that
JavaScript cannot cleanly fix:

- **Viewport and `Fit` races:** iOS 26 Home Screen web apps misreport `visualViewport`
  height during navigation and keyboard transitions, producing the active iPadOS
  Direct-mode bug where terminals collapse to `8 × 168` (`docs/status.md`,
  `.xenon/worklist.md`).
- **Hardware keyboard limits:** Safari intercepts iPad Magic Keyboard chords (`Esc`,
  `Tab`, `Shift+Tab`, `Ctrl+A..Z`) and drops focus from the hidden `<textarea>` on
  reconnect.
- **Missing native workflows:** `localStorage` locks the PWA to one host URL, QR
  scanning isn't integrated, iPhone HEIC photos aren't normalized for Linux agents, and
  iPadOS has no native split view, worklist inspector, or multi-window support.
- **Constraints from grounding:**
  - `crates/xenon_phone` speaks plain HTTP + WebSocket over Tailscale only (no TLS, no
    push), accepts native WebSocket clients without an `Origin` header (`ws.rs:106`),
    accepts both 6-digit codes and QR `#secret` fragments on `POST /pair`
    (`pairing.rs:39`), and strictly drops unknown `ClientMsg` variants (`ws.rs:221`).
    `page.html` must keep working unchanged.
  - Builds in `~/src/xenon` via Bazel (`--config=linux_ios` on Linux using
    `~/.cache/ios-sdk` and `ld64.lld-22`, Mac `air` only for Apple Swift macros and
    `actool`), Swift 6, warnings-as-errors, `minimum_os_version = "26.0"`, `families =
    ["iphone", "ipad"]`, signed with `rcodesign`, and uploaded to internal TestFlight
    for `michalp@gmail.com` (Team `FS3CWH8867`).
  - Xenon's rules: prefer platform primitives over custom code (less code is better); no
    tests.

## Usage (caller's view)

`XenonClient` is a pure Swift 6 module (Foundation + Security + Network + ImageIO; zero
UIKit/SwiftUI). Callers talk to one `@MainActor @Observable` `XenonSession` in domain
types; all wire JSON, WebSocket reconnects, Keychain tokens, WCAG 4.5:1 contrast
lifting, and HEIC normalization stay private inside it. `XenonApp` is a thin adaptive
SwiftUI shell hosting a single `TerminalSurfaceView` backed by TextKit 2 (`UITextView`).

### Call site 1 — App bootstrap, multi-window scenes, and QR/code pairing

```swift
import SwiftUI
import XenonClient

@main
struct XenonApp: App {
    private let store = HostStore.live(keychainService: "io.nimbusdev.xenon")

    var body: some Scene {
        WindowGroup {
            RootShellView(store: store)
        }
    }
}

struct RootShellView: View {
    @State private var session: XenonSession
    @Environment(\.scenePhase) private var scenePhase

    init(store: HostStore) {
        _session = State(initialValue: XenonSession(store: store))
    }

    var body: some View {
        Group {
            if session.activeHost != nil {
                WorkspaceSplitView(session: session)
            } else {
                PairingView(onPair: { target in try await session.pair(target) })
            }
        }
        .task { await session.start() }
        .onChange(of: scenePhase) { _, phase in
            Task { await session.setSceneActive(phase == .active) }
        }
    }
}
```

### Call site 2 — Terminal session, TextKit 2 surface, composer, and image attach

```swift
import PhotosUI
import SwiftUI
import XenonClient

struct TerminalSessionView: View {
    let session: XenonSession
    let workspace: Workspace
    let tab: TerminalTab

    @State private var inputMode: TerminalInputMode = .adaptiveDefault
    @State private var draft = ""
    @State private var pickedPhoto: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 0) {
            if let banner = session.reconnectBanner {
                ReconnectBanner(text: banner)
            }
            TerminalSurfaceView(
                snapshot: session.terminal,
                inputMode: inputMode,
                fontSize: session.fontSize,
                onEvent: { event in Task { await session.handle(event) } }
            )
            if inputMode == .field {
                ComposerBar(
                    text: $draft,
                    pickedPhoto: $pickedPhoto,
                    onSend: {
                        let text = draft
                        draft = ""
                        Task { await session.submitMessage(text) } // 150ms delay before Enter
                    }
                )
            }
        }
        .task(id: TerminalSelection(workspaceID: workspace.id, tabID: tab.id)) {
            await session.attach(workspaceID: workspace.id, tabID: tab.id)
        }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task {
                if let raw = try? await item.loadTransferable(type: Data.self),
                   let path = try? await session.uploadImage(raw) {
                    draft = ComposerPath.insert(path, into: draft)
                }
            }
        }
    }
}
```

### Call site 3 — Worklist edit and workspace task with modal input

```swift
// Worklist toggle (returns updated Worklist with undo token on remove)
try? await session.editWorklist(
    workspaceID: workspace.id,
    action: .setDone(itemID: item.id, done: !done)
)

// Run a task: server TaskInput prompts populate `session.activeTaskPrompt`;
// TaskStarted updates `session.lastTaskStarted` so the UI opens the new tab.
await session.runTask(workspaceID: workspace.id, label: task.label)
```

### Module map

```text
MODULE.bazel / .bazelrc / .bazelignore  # Bazel + rules_swift + rules_apple + linux_ios (ignores crates/, target/)
build_defs/
  BUILD.bazel                           # :linux_ios config_setting, AppDefaults.plist
  ios.bzl                               # xenon_ios_app (<name>, <name>_linux)
  bundle_plist.bzl / ios_profiles.bzl   # version/build expansion + provisioning profiles
  linux_ios/*                           # adapted from ironscale; remote_actool.py fixed for iphone+ipad
bin/
  check                                 # unified Rust + iOS gate (runs iOS build via Mac `air` from Linux)
scripts/
  ios/testflight                        # build + sign on `air` -> upload to TestFlight -> verify group
ios/
  BUILD.bazel                           # XenonClient, XenonAppCode, XenonInfo, xenon_ios_app(name="Xenon")
  XenonClient/                          # Pure Swift 6 (NO UIKit, NO SwiftUI, zero 3rd-party packages)
    Domain/
      HostModels.swift                  # HostID, HostEndpoint, HostProfile, PairingTarget
      WorkspaceModels.swift             # Workspace, TerminalTab, ActivityDot, WorkspaceTask, TaskPrompt, Worklist
      TerminalBuffer.swift              # Contiguous [TerminalRow] window, StyleTable, ContrastLifter, TerminalSnapshot
      TerminalInput.swift               # TerminalKey, TerminalSize, ScrollReport, TerminalSurfaceEvent, SendPlan
    Storage/
      HostStore.swift                   # Non-secret [HostProfile] in UserDefaults + Keychain bearer tokens
    Transport/                          # internal only — ZERO wire types escape XenonClient
      WireMessages.swift                # internal Codable DTOs matching crates/xenon_phone/src/remote/protocol.rs
      RemoteTransport.swift             # internal actor: URLSession REST, WS + backoff/ping, ImageNormalizer
    XenonSession.swift                  # @MainActor @Observable single facade + read-boundary Dots merge
  XenonApp/                             # Thin SwiftUI + UIKit shell
    XenonApp.swift                      # @main WindowGroup (multi-scene on iPad) + Cmd shortcuts
    Info.plist / Xenon.entitlements     # NSAllowsArbitraryLoads=true, Camera, Multi-scene, Team FS3CWH8867
    Views/
      RootShellView.swift               # Pairing gate + calm 2-state iPad sidebar/56pt rail & iPhone stack
      PairingView.swift                 # VisionKit DataScannerViewController QR + 6-digit manual entry
      WorklistAndTasksViews.swift       # Worklist inspector/sheet + Tasks sheet & TaskPromptSheet
      TerminalSessionView.swift         # ComposerBar, PhotosPicker, QuickKeysBar, Live pill, options menu
    Terminal/
      TerminalSurfaceView.swift         # UIViewRepresentable wrapping TextKit 2 UITextView + CursorOverlayView
      TerminalScrollState.swift         # UI-owned origin/follow/rebase state (never written by XenonClient)
      DirectKeyInputView.swift          # UIKeyInput + UIKeyCommand hardware keyboard responder (native key repeat)
```

### Core types and signatures

```swift
// XenonClient/Domain — pure Swift 6, Sendable

public struct HostEndpoint: Hashable, Codable, Sendable {
    public let baseURL: URL // invariant: http://<host>:<port>, path stripped
    public init?(rawInput: String, defaultPort: Int = 17890) { fatalError("not implemented") }
}

public enum PairingTarget: Sendable, Equatable {
    case qrLink(endpoint: HostEndpoint, secret: String)
    case manual(endpoint: HostEndpoint, sixDigits: String)
    public static func parse(qrOrCode: String, manualHost: String?) throws -> PairingTarget {
        fatalError("not implemented")
    }
}

public struct RGBColor: Hashable, Sendable {
    public let r: UInt8, g: UInt8, b: UInt8
    public init?(hex: String) { fatalError("not implemented") }
    /// WCAG 2.1 contrast lift to >= 4.5:1 against `background` (12-step binary search).
    public func lifted(against background: RGBColor, minContrast: Double = 4.5) -> RGBColor {
        fatalError("not implemented")
    }
}

/// Authoritative server line window. Invariant: `rows.count == heldRange.count`.
/// Inside `heldRange`, empty spans = blank line; outside `heldRange`, nil = unloaded history.
public struct TerminalBuffer: Sendable, Equatable {
    public private(set) var epoch: UInt32 = 0
    public private(set) var cols: Int = 0
    public private(set) var rowsCount: Int = 0
    public private(set) var isAltScreen: Bool = false
    public private(set) var oldestLine: UInt64 = 0
    public private(set) var liveLine: UInt64 = 0
    public private(set) var heldRange: Range<UInt64> = 0..<0
    public private(set) var cursor: TerminalCursor?
    public private(set) var lastAnchor: UInt64?
    private var rows: ContiguousArray<TerminalRow> = [] // each row carries monotonic `revision: UInt64`

    public subscript(line: UInt64) -> TerminalRow? {
        guard heldRange.contains(line) else { return nil }
        return rows[Int(line - heldRange.lowerBound)]
    }
    internal mutating func apply(_ update: LinesDelta) -> Bool { fatalError("not implemented") }
}

public struct TerminalSnapshot: Sendable, Equatable {
    public let buffer: TerminalBuffer
    public let styles: StyleTable // pre-lifted ResolvedStyle by styleID + monotonic `generation`
    public let lastFrameAt: Date?
}

public enum TerminalSurfaceEvent: Sendable {
    case fit(TerminalSize)
    case scroll(ScrollReport)
    case text(String)
    case key(TerminalKey)
    case click(CellPosition)
    case altWheel(AltWheelDelta)
    case openLink(URL)
}

@MainActor
@Observable
public final class XenonSession {
    // Per-actor state merged at read boundary:
    // HTTP writes `rawWorkspaces`/`rawTerminals`; WS writes `workspaceDots`/`tabDots`.
    private var rawWorkspaces: [Workspace] = []
    private var rawTerminals: [WorkspaceID: [TerminalTab]] = [:]
    private var workspaceDots: [WorkspaceID: ActivityDot] = [:]
    private var tabDots: (workspaceID: WorkspaceID?, dots: [TabID: ActivityDot]) = (nil, [:])

    public var workspaces: [Workspace] { /* overlay workspaceDots onto rawWorkspaces */ fatalError("not implemented") }
    public func terminals(for id: WorkspaceID) -> [TerminalTab] { /* overlay tabDots */ fatalError("not implemented") }

    public private(set) var activeHost: HostProfile?
    public private(set) var connection: ConnectionState = .disconnected
    public private(set) var terminal: TerminalSnapshot
    public private(set) var activeTaskPrompt: TaskPrompt?
    public private(set) var lastTaskStarted: TaskStarted?

    public func start() async { fatalError("not implemented") }
    public func setSceneActive(_ active: Bool) async { fatalError("not implemented") }
    public func pair(_ target: PairingTarget) async throws { fatalError("not implemented") }
    public func switchHost(_ id: HostID) async { fatalError("not implemented") }
    public func attach(workspaceID: WorkspaceID, tabID: TabID) async { fatalError("not implemented") }
    public func handle(_ event: TerminalSurfaceEvent) async { fatalError("not implemented") }
    public func submitMessage(_ text: String) async { fatalError("not implemented") } // 150ms delay before Enter
    public func uploadImage(_ rawData: Data) async throws -> String { fatalError("not implemented") }
    public func refreshWorkspaces() async throws { fatalError("not implemented") }
    public func createTerminal(workspaceID: WorkspaceID) async throws -> TerminalTab { fatalError("not implemented") }
    public func closeTerminal(workspaceID: WorkspaceID, tabID: TabID) async throws { fatalError("not implemented") }
    public func closeWorkspace(workspaceID: WorkspaceID) async throws { fatalError("not implemented") }
    public func fetchTasks(workspaceID: WorkspaceID) async throws -> [WorkspaceTask] { fatalError("not implemented") }
    public func runTask(workspaceID: WorkspaceID, label: String) async { fatalError("not implemented") }
    public func answerTaskPrompt(token: UInt64, value: String?) async { fatalError("not implemented") }
    public func fetchWorklist(workspaceID: WorkspaceID) async throws -> Worklist { fatalError("not implemented") }
    public func editWorklist(workspaceID: WorkspaceID, action: WorklistAction) async throws -> Worklist {
        fatalError("not implemented")
    }
}
```

## Shape

- **Zero wire changes for v1:** Speaks `crates/xenon_phone`'s existing HTTP + WebSocket
  protocol unchanged (`page.html` untouched). `RemoteTransport` chunks `Text` payloads
  at 16 KB (under `ws.rs`'s 64 KB `MAX_MESSAGE`), decodes unknown server enum variants
  safely so newer daemons never break older TestFlight builds, and closes the WebSocket
  on `scenePhase == .background` so the Linux desktop immediately reclaims PTY columns.
- **Zero third-party Swift dependencies:** Pure Apple platform frameworks (`Foundation`,
  `Network`, `Security`, `ImageIO`, `SwiftUI`, `UIKit`, `VisionKit`, `PhotosUI`). Drops
  `formula-ios` and `rules_swift_package_manager` so `MODULE.bazel` stays minimal and
  Linux cross-compilation stays fast.
- **Single deep `XenonSession` + private `RemoteTransport` actor:** Hides wire DTOs,
  WebSocket handshake/15s ping/0.5s–5s backoff, `NWPathMonitor` network-change
  reconnects, Keychain bearer tokens, WCAG 4.5:1 contrast lifting (computed once on
  `Styles`/`Theme`), and `CGImageSource` HEIC→JPEG/PNG normalization behind one
  observable surface.
- **Per-actor state merged at read boundary:** HTTP refreshes write `rawWorkspaces` and
  `rawTerminals`; WebSocket `Dots` frames write `workspaceDots` and `tabDots`; computed
  getters overlay live dots so an HTTP poll can never clobber a WebSocket status update.
- **TextKit 2 `UITextView` behind `TerminalSurfaceView`:**
  - `NSTextStorage` holds only the server's bounded window (`<= 8` screens, ~250–450
    rows); unheld scrollback lines `[origin ..< top)` and `[top + len ..< bottom)` are
    represented as `textContainerInset.top` and `.bottom` so `UIScrollView` scrollbars
    and momentum cover all history without thousands of blank lines.
  - `NSParagraphStyle` pins `minimumLineHeight == maximumLineHeight == lh` with
    `.byClipping`, giving exact `1 row == 1 lh` geometry. `CursorOverlayView` draws
    block/bar/underline at cell coordinates.
  - `TerminalScrollState` is owned exclusively by the UI view (never mutated by
    `XenonClient`) and resets on every tab switch or re-attach. `scrollViewDidScroll`
    (guarded by `isProgrammaticScroll` / bounds-resize suppression) drives `follow` and
    `Scroll` reports uniformly across touch, iPad trackpad, and mouse wheel. Renders
    defer only while `selectedRange.length > 0` (so native iOS text selection handles
    never jump); upward `heldRange` shifts render immediately in place.
  - `Fit` is measured from `bounds` constrained above `keyboardLayoutGuide`, skipped
    when off window or animating, and debounced 80ms — eliminating the iPadOS `8 × 168`
    Safari bug.
  - `DirectKeyInputView` (`UIKeyInput` + `pressesBegan`) handles hardware keyboard
    chords (`Esc`, `Tab`, `Shift+Tab`, `Shift+Enter`, `Ctrl+A..Z`, arrows,
    `PgUp`/`PgDn`, `Cmd` shortcuts) directly.
  - Because the renderer sits behind
    `TerminalSurfaceView(snapshot:inputMode:fontSize:onEvent:)`, swapping `UITextView`
    for CoreText later is a 1-file change with zero caller impact.
- **Adaptive iPad & iPhone shell:** `NavigationSplitView` on iPad (collapsible
  Workspaces + Terminals sidebar, full-width terminal, `.inspector` for Worklist,
  multi-window `WindowGroup` via one WebSocket per scene, automatic Direct mode when
  `GCKeyboard.coalesced != nil`), collapsing to `NavigationStack` on iPhone with Field
  composer, `PhotosPicker`/paste upload, and floating quick-keys bar.
- **Build & TestFlight:** Monorepo inside `~/src/xenon/ios/` with `.bazelignore` hiding
  `crates/` and `target/`. `build_defs/linux_ios` adapted from `ironscale` with
  `remote_actool.py` updated for `families = ["iphone", "ipad"]`. `Info.plist` sets
  `NSAllowsArbitraryLoads = true` (plain Tailscale HTTP/WS),
  `ITSAppUsesNonExemptEncryption = false`, and `UIApplicationSupportsMultipleScenes =
  true`.

## Synthesis decision

- **Base: Sketcher A's zero-dependency Swift 6 core and monorepo layout.** Keeping
  `MODULE.bazel` free of `rules_swift_package_manager` and `formula-ios` avoids a second
  package ecosystem in a Rust repo and removes `FormulaStore` + `HostClient`
  pass-through wiring in favor of one `@Observable` `XenonSession`.
- **Taken from Sketcher B:**
  - TextKit 2 `UITextView` terminal surface (free multi-line selection, Copy, OSC-8
    links, VoiceOver, Dynamic Type — ~200 lines instead of ~1,200 lines of custom
    CoreText, matching Xenon's "less code, prefer platform" rule).
  - VisionKit `DataScannerViewController` for QR pairing instead of hand-rolled
    `AVCaptureSession`.
  - Per-actor state merged at the read boundary for `rawWorkspaces`/`rawTerminals` vs WS
    `Dots`.
  - `ImageNormalizer` (HEIC→JPEG/PNG transcoding before `/api/uploads`) and 16 KB
    chunking on `ClientMsg::Text`.
  - Forward-compatible decoding of unknown server enum variants.
- **Taken from Sketcher A:**
  - `ContiguousArray<TerminalRow>` with per-row `revision`, and UI-owned
    `TerminalScrollState` (fixing B's split ownership of `origin` inside
    `TerminalBuffer`).
  - Single-event `TerminalSurfaceEvent` callback, iPad `.inspector` worklist, and
    `remote_actool.py` `iphone+ipad` fix.
- **Rejected:**
  - A's custom CoreText renderer + hand-rolled selection/link/accessibility stack (too
    much code for v1 when the server bounds the window to `<= 8` screens; kept as a
    clean 1-file fallback behind `TerminalSurfaceView`).
  - B's `formula-ios` dependency and split `HostRootView` event pump.

## Tradeoffs accepted

- We accept `UITextView`'s slight horizontal drift on lines with wide emoji/CJK relative
  to the cell-grid `CursorOverlayView` (same as `page.html`), in exchange for native iOS
  multi-line text selection, Copy, Share, OSC-8 links, and VoiceOver with ~1,000 fewer
  lines of code.
- We accept deferring `NSTextStorage` mutations while text is selected, in exchange for
  rock-solid selection handles.
- We accept `NSAllowsArbitraryLoads = true` in `Info.plist`, in exchange for speaking
  `xenon_phone`'s existing tailnet-only plain HTTP/WS without adding TLS or breaking
  `page.html`.
- We accept keeping the wire protocol unchanged (mapping `Home`/`End` via `Text` escape
  sequences rather than new `NamedKey`s), in exchange for working immediately against
  every running `xenon-phone.service`.
- We accept no automated tests (per `AGENTS.md`), relying on Swift 6 strict concurrency,
  `-warnings-as-errors`, import-boundary checks, and live verification on iPhone and
  iPad.

## Alternatives considered

- **Custom CoreText (`CTLine`) + `UIScrollView` (Sketcher A):** Exact glyph cell
  placement and non-freezing selection, but forces custom selection grabbers, loupes,
  copy/paste, link hit-testing, and accessibility. Lost on code size and platform
  leverage; still easy to swap in behind `TerminalSurfaceView` if TextKit 2 ever
  misbehaves.
- **`WKWebView` wrapper around `page.html`:** Minimal code, but retains every
  Safari/WebKit bug we are building a native app to escape (`8 × 168` `Fit` race,
  hardware keyboard limits, `<textarea>` focus drops).
- **`UICollectionView` of per-line cells:** Clean virtualization, but iOS cannot
  drag-select text across multiple collection view cells — unacceptable for copying
  agent output.

## Open questions and risks

- **Decided (2026-11-28):**
  - Bundle ID `io.nimbusdev.xenon` under Apple Team `FS3CWH8867` for internal TestFlight
    (`michalp@gmail.com`).
  - Monorepo in `~/src/xenon`: Cargo stays for `crates/`, Bazel for `ios/`
    (`.bazelignore` hides `crates/` and `target/`).
  - Plain Swift 6 `@Observable` (no `formula-ios`); keep server's 30 fps coalesced cap.
  - `bin/check` is the single unified check for both Rust and iOS: succinct pass lines,
    verbose output only on failure, no extra printing.
- **Risk — TextKit 2 prepend momentum on iOS 26:** Needs live verification on physical
  iPhone/iPad during fast upward scrollback flings; if TextKit 2 ever nudges
  `contentOffset` on prepend, deferring prepends until scroll settles (or swapping
  `TerminalSurfaceView`'s body to CoreText) is isolated to one file.

## Implementation notes

Shipped in `ios/` and uploaded to internal TestFlight via `scripts/ios/testflight`.
Notable refinements made during live iPad/iPhone testing:

- **iPad layout:** Replaced `NavigationSplitView` with a calm 2-state sidebar (full 240
  pt sidebar or 56 pt icon rail) and underline terminal tabs, matching desktop Xenon.
- **Hardware keyboard:** `DirectKeyInputView` uses `UIKeyCommand` with
  `wantsPriorityOverSystemBehavior = true` for native iPadOS OS key repeat on Backspace,
  arrows, Return, Tab, and Ctrl chords.
- **Persistence:** Remembers the user's input mode (Direct vs. Field) and reopens the
  last active workspace/terminal tab if still live.
- **Instant resize:** `xenon_term` hands PTY ownership to whichever device last sent
  input or switched tabs rather than waiting for a 30 s idle timeout.

## Terminal surface research & TextKit 1 switch (2026-12-11)

Scrolling up in long chat sessions on iPadOS caused text to visually repeat over and
over while desktop Xenon scrolled cleanly. Root cause: TextKit 2
(`UITextView(usingTextLayoutManager: true)`) + large dynamic `textContainerInset.top` +
mid-scroll `setAttributedString` desynced `NSTextViewportLayoutController` fragment
views.

Primary-source practitioner research comparing long-term iOS/iPadOS options:

- **Chosen — TextKit 1 (`UITextView(usingTextLayoutManager: false)`) + defer renders
  while `isDragging || isDecelerating`:** Minimal code, preserves native cross-line drag
  selection and `xenon_phone`'s server-rendered `Lines` protocol. Matches production
  practice in `kean/Pulse` (`WrappedTextView.swift` explicitly opts out of TextKit 2)
  and `simonbs/Runestone` (`TextView.swift` defers scroll-geometry updates during
  drag/deceleration). Multiple practitioners (`STTextView` Aug 2025, `Runestone`,
  `CodeEdit`, `AltStore`, `mjtsai.com` roundup through Oct 2026) report TextKit 2's
  viewport height estimation (`usageBoundsForTextContainer`) causes scroll jumping and
  fragment glitches on long/updating documents.
- **If VT emulation ever moves to iOS — `SwiftTerm` (`UIScrollView` + CoreText/Metal,
  MIT):** Production standard used by Secure ShellFish, La Terminal, and a-Shell
  (migrated off `WKWebView`+`hterm` in Dec 2025). Only ~20–60 lines of
  `UIViewRepresentable`, but expects raw PTY byte streams rather than `xenon_phone`'s
  server-rendered line windows.
- **Rejected — `UITableView` / `UICollectionView` / SwiftUI `List`:** Cannot drag-select
  across cells/rows (`Pulse` uses `List` only for whole-row selection and opens a
  TextKit 1 `UITextView` for character selection).
- **Rejected — `WKWebView` + `xterm.js` / `hterm`:** `xterm.js` maintainers (`#5377`,
  Jul 2025) state mobile touch/selection is non-existent; `Blink Shell` reported iOS 26
  blank remote compositing layers (`#2177`), ~35–45 line copy truncation (`#2278`), and
  scroll hangs (`#2267`); `a-Shell` migrated away from it.
- **Rejected — Custom `UIScrollView` + CoreText + `UITextInteraction` / `libghostty`:**
  Works well, but requires 2,800–3,500+ lines of UIKit scroll/selection/gesture plumbing
  (`Geistty`, `Rootshell`, `Runestone`) plus private-class workarounds
  (`UITextInteraction` lacks built-in edge autoscroll, `FB7637400`).
