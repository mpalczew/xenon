import GameController
import PhotosUI
import SwiftUI
import UIKit
import XenonClient

struct TerminalSessionView: View {
    let session: XenonSession
    let workspace: Workspace
    let tab: TerminalTab
    @Binding var showWorklistInspector: Bool
    let onSelectTab: (TerminalSelection) -> Void
    let onClosed: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL

    @State private var inputMode: TerminalInputMode = GCKeyboard.coalesced != nil ? .direct : .field
    @State private var showQuickKeys = false
    @State private var draft = ""
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var isUploading = false
    @State private var isFollowing = true
    @State private var jumpToLiveToken = 0

    var body: some View {
        VStack(spacing: 0) {
            if let banner = session.reconnectBanner {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(banner).font(.footnote.weight(.medium))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.2))
            }

            if session.activeClosedNotice == .tabClosed {
                HStack {
                    Text("This terminal was closed.")
                        .font(.footnote)
                    Spacer()
                    Button("Back") { onClosed() }
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.18))
            }

            ZStack(alignment: .bottomTrailing) {
                TerminalSurfaceView(
                    snapshot: session.terminal,
                    inputMode: inputMode,
                    fontSize: CGFloat(session.preferences.fontSize),
                    jumpToLiveToken: jumpToLiveToken,
                    onEvent: { event in
                        if case .openLink(let url) = event {
                            openURL(url)
                        } else {
                            Task { await session.handle(event) }
                        }
                    },
                    onFollowChanged: { following in
                        isFollowing = following
                    },
                    onZoom: { delta in
                        if delta == 0 {
                            session.setFontSize(14)
                        } else {
                            session.setFontSize(session.preferences.fontSize + Double(delta))
                        }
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

            if showQuickKeys {
                QuickKeysStrip { event in
                    Task { await session.handle(event) }
                }
            }

            if inputMode == .field {
                composerBar
            }
        }
        .navigationTitle(tab.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    inputMode = inputMode == .field ? .direct : .field
                } label: {
                    Image(systemName: inputMode == .direct ? "keyboard.fill" : "text.cursor")
                }
                .accessibilityLabel(inputMode == .direct ? "Switch to composer field" : "Switch to direct typing")

                Button {
                    showQuickKeys.toggle()
                } label: {
                    Image(systemName: showQuickKeys ? "command.square.fill" : "command.square")
                }
                .accessibilityLabel("Toggle quick keys")

                if sizeClass == .regular {
                    Button {
                        showWorklistInspector.toggle()
                    } label: {
                        Image(systemName: "checklist")
                    }
                    .accessibilityLabel("Toggle worklist inspector")
                }

                Menu {
                    Button {
                        Task {
                            if let created = try? await session.createTerminal(workspaceID: workspace.id) {
                                onSelectTab(TerminalSelection(workspaceID: workspace.id, tabID: created.tabID))
                            }
                        }
                    } label: {
                        Label("New Terminal", systemImage: "plus.square")
                    }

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

                    Divider()

                    Button(role: .destructive) {
                        Task {
                            try? await session.closeTerminal(workspaceID: workspace.id, tabID: tab.tabID)
                            onClosed()
                        }
                    } label: {
                        Label("Close Terminal", systemImage: "xmark.square")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .task(id: TerminalSelection(workspaceID: workspace.id, tabID: tab.tabID)) {
            await session.attach(workspaceID: workspace.id, tabID: tab.tabID)
        }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task {
                isUploading = true
                defer { isUploading = false }
                if let raw = try? await item.loadTransferable(type: Data.self),
                   let path = try? await session.uploadImage(raw)
                {
                    draft = ComposerPath.insert(path, into: draft)
                }
            }
        }
    }

    private var composerBar: some View {
        HStack(spacing: 8) {
            if isUploading {
                ProgressView().controlSize(.small)
            } else {
                PhotosPicker(selection: $pickedPhoto, matching: .images) {
                    Image(systemName: "paperclip")
                        .font(.body.weight(.medium))
                }
            }

            TextField("Message the agent…", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { sendDraft() }

            Button {
                sendDraft()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
            }
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func sendDraft() {
        let text = draft
        draft = ""
        Task { await session.submitMessage(text) }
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
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }
}
