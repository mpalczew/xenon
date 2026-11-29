import QuickLook
import SwiftUI
import UIKit

struct CodeEditorView: UIViewRepresentable {
    @Binding var text: String
    let loadGeneration: Int
    let isEditable: Bool
    let fontSize: CGFloat
    let wrapLines: Bool
    let findTrigger: Int
    let onSave: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> EditorTextView {
        let tv = EditorTextView(usingTextLayoutManager: true)
        tv.delegate = context.coordinator
        tv.backgroundColor = .systemBackground
        tv.textColor = .label
        tv.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.isFindInteractionEnabled = true
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 24, right: 12)
        tv.onSave = onSave
        applyWrap(wrapLines, to: tv)
        tv.text = text
        tv.undoManager?.removeAllActions()
        context.coordinator.lastGeneration = loadGeneration
        context.coordinator.lastFindTrigger = findTrigger
        return tv
    }

    func updateUIView(_ tv: EditorTextView, context: Context) {
        context.coordinator.parent = self
        tv.onSave = onSave
        tv.isEditable = isEditable

        let expectedFont = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        if tv.font != expectedFont {
            tv.font = expectedFont
        }
        applyWrap(wrapLines, to: tv)

        if context.coordinator.lastGeneration != loadGeneration {
            context.coordinator.isProgrammatic = true
            tv.text = text
            tv.undoManager?.removeAllActions()
            context.coordinator.isProgrammatic = false
            context.coordinator.lastGeneration = loadGeneration
        }

        if context.coordinator.lastFindTrigger != findTrigger {
            context.coordinator.lastFindTrigger = findTrigger
            tv.findInteraction?.presentFindNavigator(showingReplace: false)
        }
    }

    private func applyWrap(_ wrap: Bool, to tv: UITextView) {
        if tv.textContainer.widthTracksTextView != wrap {
            tv.textContainer.widthTracksTextView = wrap
            tv.textContainer.size = CGSize(
                width: wrap ? tv.bounds.width : CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            tv.isScrollEnabled = true
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeEditorView
        var lastGeneration: Int = -1
        var lastFindTrigger: Int = 0
        var isProgrammatic = false

        init(parent: CodeEditorView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isProgrammatic else { return }
            parent.text = textView.text ?? ""
        }
    }
}

final class EditorTextView: UITextView {
    var onSave: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        var cmds = super.keyCommands ?? []
        let save = UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(handleSave))
        save.discoverabilityTitle = "Save"
        cmds.append(save)

        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTab))
        tab.wantsPriorityOverSystemBehavior = true
        cmds.append(tab)
        return cmds
    }

    @objc private func handleSave() {
        onSave?()
    }

    @objc private func handleTab() {
        insertText("\t")
    }
}

struct QuickLookPreviewView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.url = url
            controller.reloadData()
        }
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}
