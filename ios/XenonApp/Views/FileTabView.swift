import SwiftUI
import XenonClient

struct FileTabView: View {
    @Bindable var document: WorkspaceDocument
    let session: XenonSession
    let onClose: () -> Void

    @State private var showMarkdownPreview = false
    @State private var wrapLines = true
    @State private var findTrigger = 0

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
                if document.isMarkdown {
                    Button {
                        showMarkdownPreview.toggle()
                    } label: {
                        Image(systemName: showMarkdownPreview ? "pencil" : "eye")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(showMarkdownPreview ? Color.accentColor : .secondary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showMarkdownPreview ? "Edit Markdown" : "Preview Markdown")
                }

                if !showMarkdownPreview {
                    Button {
                        findTrigger += 1
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("f", modifiers: .command)
                    .accessibilityLabel("Find")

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
            if document.isMarkdown && showMarkdownPreview {
                ScrollView {
                    Text(renderedMarkdown(document.text))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(16)
                }
            } else {
                CodeEditorView(
                    text: $document.text,
                    loadGeneration: document.loadGeneration,
                    isEditable: !document.isReadOnly,
                    fontSize: CGFloat(session.preferences.fontSize),
                    wrapLines: wrapLines,
                    findTrigger: findTrigger,
                    onSave: { Task { await performSave(force: false) } }
                )
            }
        }
    }

    private func renderedMarkdown(_ source: String) -> AttributedString {
        (try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(source)
    }

    private func performSave(force: Bool) async {
        let result = force ? await document.overwriteDisk() : await document.save()
        switch result {
        case .saved:
            session.showToast("Saved \(document.name)")
        case .conflict:
            break
        case .failed(let msg):
            session.showToast("Couldn’t save: \(msg)")
        }
    }
}
