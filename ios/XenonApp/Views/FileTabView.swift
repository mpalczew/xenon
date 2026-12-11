import GameController
import SwiftUI
import XenonClient

struct FileTabView: View {
    @Bindable var document: WorkspaceDocument
    let session: XenonSession
    let onOpenWebURL: (URL) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    @State private var showRawMarkdown = false
    @State private var showHTMLCode = false
    @State private var wrapLines = true
    @State private var editorTrigger = EditorTrigger()
    @State private var hasHardwareKeyboard = GCKeyboard.coalesced != nil

    private var vimMode: Bool {
        session.preferences.vimMode ?? hasHardwareKeyboard
    }

    private var proseMode: Bool {
        document.isMarkdown && !showRawMarkdown
    }

    private var editorIsDark: Bool {
        switch session.preferences.appearance {
        case .dark: true
        case .light: false
        case .system, .host: colorScheme == .dark
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            fileActionBar
            Divider()

            if let conflict = document.conflict {
                conflictBanner(conflict)
            }

            contentArea
        }
        .task(id: document.id) {
            if document.state == .idle {
                await document.load()
            } else {
                await document.refreshFromDisk()
            }
        }
    }

    private var fileActionBar: some View {
        HStack(spacing: 10) {
            Text(document.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if document.isReadOnly {
                Text("Read-only")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.16), in: Capsule())
            }

            Spacer(minLength: 4)

            if case .loaded = document.state {
                if document.isHTML {
                    Button {
                        showHTMLCode.toggle()
                    } label: {
                        Image(systemName: showHTMLCode ? "globe" : "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(showHTMLCode ? .secondary : Color.accentColor)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showHTMLCode ? "Preview HTML" : "Edit HTML")
                }

                if document.isMarkdown {
                    Button {
                        showRawMarkdown.toggle()
                    } label: {
                        Image(systemName: showRawMarkdown ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(showRawMarkdown ? .secondary : Color.accentColor)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showRawMarkdown ? "Prose Mode" : "Raw Markdown")
                }

                if !document.isReadOnly {
                    Button {
                        session.setVimMode(!vimMode)
                    } label: {
                        Text("VIM")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                vimMode ? Color.accentColor.opacity(0.18) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                            .foregroundStyle(vimMode ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(vimMode ? "Disable Vim Mode" : "Enable Vim Mode")
                }

                Button {
                    editorTrigger.fire(.find)
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel("Find")

                if !proseMode {
                    Button {
                        wrapLines.toggle()
                    } label: {
                        Image(systemName: "text.word.spacing")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(wrapLines ? Color.accentColor : .secondary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Toggle Word Wrap")
                }

                ShareLink(item: document.text, subject: Text(document.name)) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                if !document.isReadOnly {
                    Button {
                        Task { await performSave(force: false) }
                    } label: {
                        if document.isSaving {
                            ProgressView().controlSize(.mini)
                                .frame(width: 44, height: 26)
                        } else {
                            Text("Save")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    document.isDirty ? Color.accentColor : Color.secondary.opacity(0.18),
                                    in: Capsule()
                                )
                                .foregroundStyle(document.isDirty ? Color.white : Color.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!document.isDirty || document.isSaving)
                    .keyboardShortcut("s", modifiers: .command)
                }
            } else if case .preview(let url) = document.state {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }

            Button {
                Task { await document.reloadDiscardingChanges() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reload")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("w", modifiers: .command)
            .accessibilityLabel("Close File")
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Color(.secondarySystemBackground).opacity(0.5))
    }

    private func conflictBanner(_ conflict: FileConflict) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(conflict.reason == .deletedOnDisk ? "File was deleted on disk." : "File changed on disk.")
                .font(.footnote.weight(.medium))
            Spacer()
            if conflict.reason != .deletedOnDisk {
                Button("Reload") {
                    Task { await document.reloadDiscardingChanges() }
                }
                .font(.footnote.weight(.semibold))
            }
            Button("Overwrite") {
                Task { await performSave(force: true) }
            }
            .font(.footnote.weight(.semibold))
            .tint(.orange)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.16))
    }

    @ViewBuilder
    private var contentArea: some View {
        switch document.state {
        case .idle, .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Cannot Open File", systemImage: "doc.text")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { Task { await document.load() } }
            }
        case .preview(let url):
            QuickLookPreviewView(url: url)
                .ignoresSafeArea(.container, edges: .bottom)
        case .loaded:
            if document.isHTML && !showHTMLCode {
                HTMLPreviewView(html: document.text, onOpenURL: { routeLink($0) })
            } else {
                VStack(spacing: 0) {
                    CodeEditorView(
                        text: $document.text,
                        documentID: document.id,
                        loadGeneration: document.loadGeneration,
                        config: EditorConfig(
                            path: document.path,
                            isEditable: !document.isReadOnly,
                            fontSize: CGFloat(session.preferences.fontSize),
                            wrapLines: wrapLines || proseMode,
                            vimMode: vimMode,
                            proseMode: proseMode,
                            isDark: editorIsDark
                        ),
                        trigger: editorTrigger,
                        onSave: { Task { await performSave(force: false) } },
                        onClose: { force in
                            if force {
                                Task {
                                    await document.reloadDiscardingChanges()
                                    onClose()
                                }
                            } else if document.isDirty {
                                session.showToast("Unsaved changes (use :q! to discard or :wq to save).")
                            } else {
                                onClose()
                            }
                        },
                        onSaveAndClose: {
                            Task {
                                if await performSave(force: false) {
                                    onClose()
                                }
                            }
                        },
                        onOpenURL: { routeLink($0) }
                    )

                    if !document.isReadOnly && vimMode && !hasHardwareKeyboard {
                        vimQuickBar
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
                    hasHardwareKeyboard = GCKeyboard.coalesced != nil
                }
                .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
                    hasHardwareKeyboard = GCKeyboard.coalesced != nil
                }
            }
        }
    }

    private var vimQuickBar: some View {
        HStack(spacing: 8) {
            vimKeyButton("Esc") { editorTrigger.fire(.escape) }
            vimKeyButton("Tab") { editorTrigger.fire(.vimKey("\t")) }
            vimKeyButton(":") { editorTrigger.fire(.vimKey(":")) }
            vimKeyButton("/") { editorTrigger.fire(.vimKey("/")) }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func vimKeyButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .font(.caption.monospaced().weight(.medium))
            .buttonStyle(.bordered)
            .controlSize(.small)
    }

    private func routeLink(_ url: URL) {
        let scheme = url.scheme?.lowercased()
        if scheme == "http" || scheme == "https" {
            onOpenWebURL(url)
        } else {
            openURL(url)
        }
    }

    @discardableResult
    private func performSave(force: Bool) async -> Bool {
        let result = force ? await document.overwriteDisk() : await document.save()
        switch result {
        case .saved:
            session.showToast("Saved \(document.name)")
            return true
        case .conflict:
            return false
        case .failed(let msg):
            session.showToast("Couldn’t save: \(msg)")
            return false
        }
    }
}
