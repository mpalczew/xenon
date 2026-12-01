import QuickLook
import SwiftUI
import UIKit
import WebKit

struct EditorConfig: Equatable, Sendable {
    var path: String
    var isEditable: Bool
    var fontSize: CGFloat
    var wrapLines: Bool
    var vimMode: Bool
    var proseMode: Bool
    var isDark: Bool

    var jsPayload: [String: Any] {
        [
            "path": path,
            "isEditable": isEditable,
            "fontSize": Double(fontSize),
            "wrapLines": wrapLines,
            "vimMode": vimMode,
            "proseMode": proseMode,
            "isDark": isDark,
        ]
    }
}

struct EditorTrigger: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case find
        case escape
        case vimKey(String)
    }

    private(set) var sequence: Int = 0
    private(set) var action: Action = .find

    mutating func fire(_ action: Action) {
        self.action = action
        sequence &+= 1
    }
}

struct CodeEditorView: UIViewRepresentable {
    @Binding var text: String
    let documentID: String
    let loadGeneration: Int
    let config: EditorConfig
    let trigger: EditorTrigger
    let onSave: () -> Void
    let onClose: (_ force: Bool) -> Void
    let onSaveAndClose: () -> Void
    let onOpenURL: (URL) -> Void

    @MainActor
    private static var warmPool: [EditorWebView] = []

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> EditorWebView {
        let webView: EditorWebView
        if let reused = Self.warmPool.popLast() {
            webView = reused
        } else {
            webView = EditorWebView.makeConfigured()
        }
        webView.scriptHandler.target = context.coordinator
        webView.navigationDelegate = context.coordinator
        wireCallbacks(on: webView, coordinator: context.coordinator)
        context.coordinator.webView = webView
        context.coordinator.lastTriggerSeq = trigger.sequence
        if webView.isReady {
            context.coordinator.sync(webView)
        }
        return webView
    }

    func updateUIView(_ webView: EditorWebView, context: Context) {
        context.coordinator.parent = self
        wireCallbacks(on: webView, coordinator: context.coordinator)
        if webView.isReady {
            context.coordinator.sync(webView)
        }
    }

    static func dismantleUIView(_ webView: EditorWebView, coordinator: Coordinator) {
        webView.scriptHandler.target = nil
        webView.navigationDelegate = nil
        webView.onEscape = nil
        coordinator.webView = nil
        if warmPool.isEmpty {
            warmPool.append(webView)
        }
    }

    private func wireCallbacks(on webView: EditorWebView, coordinator: Coordinator) {
        webView.onEscape = { [weak coordinator] in
            coordinator?.sendAction(.escape)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private struct BufferKey: Equatable {
            let documentID: String
            let generation: Int
        }

        var parent: CodeEditorView
        weak var webView: EditorWebView?
        var lastTriggerSeq: Int = 0
        private var loadedBuffer: BufferKey?
        private var appliedConfig: EditorConfig?

        init(parent: CodeEditorView) {
            self.parent = parent
        }

        func sync(_ webView: EditorWebView) {
            let key = BufferKey(documentID: parent.documentID, generation: parent.loadGeneration)
            if loadedBuffer != key {
                loadedBuffer = key
                appliedConfig = parent.config
                eval(
                    webView,
                    "window.__xenon.open(docID, generation, text, config)",
                    args: [
                        "docID": parent.documentID,
                        "generation": parent.loadGeneration,
                        "text": parent.text,
                        "config": parent.config.jsPayload,
                    ]
                )
            } else if appliedConfig != parent.config {
                appliedConfig = parent.config
                eval(webView, "window.__xenon.configure(config)", args: ["config": parent.config.jsPayload])
            }

            if lastTriggerSeq != parent.trigger.sequence {
                lastTriggerSeq = parent.trigger.sequence
                sendAction(parent.trigger.action)
            }
        }

        func sendAction(_ action: EditorTrigger.Action) {
            guard let webView, webView.isReady else { return }
            switch action {
            case .find:
                eval(webView, "window.__xenon.find()")
            case .escape:
                eval(webView, "window.__xenon.escape()")
            case .vimKey(let key):
                eval(webView, "window.__xenon.vimKey(key)", args: ["key": key])
            }
        }

        private func eval(_ webView: EditorWebView, _ js: String, args: [String: Any] = [:]) {
            webView.callAsyncJavaScript(js, arguments: args, in: nil, in: .page, completionHandler: nil)
        }

        func didReceive(_ message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String
            else { return }

            switch type {
            case "ready":
                guard let webView else { return }
                webView.isReady = true
                loadedBuffer = nil
                appliedConfig = nil
                sync(webView)

            case "change":
                guard let docID = body["docID"] as? String,
                      let generation = body["generation"] as? Int,
                      let text = body["text"] as? String,
                      docID == parent.documentID,
                      generation == parent.loadGeneration
                else { return }
                if parent.text != text {
                    parent.text = text
                }

            case "save":
                guard let docID = body["docID"] as? String,
                      let generation = body["generation"] as? Int,
                      let text = body["text"] as? String,
                      docID == parent.documentID,
                      generation == parent.loadGeneration
                else { return }
                if parent.text != text {
                    parent.text = text
                }
                parent.onSave()

            case "close":
                guard let docID = body["docID"] as? String,
                      docID == parent.documentID
                else { return }
                let force = (body["force"] as? Bool) ?? false
                parent.onClose(force)

            case "saveAndClose":
                guard let docID = body["docID"] as? String,
                      let generation = body["generation"] as? Int,
                      let text = body["text"] as? String,
                      docID == parent.documentID,
                      generation == parent.loadGeneration
                else { return }
                if parent.text != text {
                    parent.text = text
                }
                parent.onSaveAndClose()

            case "openURL":
                if let raw = body["url"] as? String,
                   let url = URL(string: raw),
                   let scheme = url.scheme?.lowercased(),
                   scheme == "http" || scheme == "https"
                {
                    parent.onOpenURL(url)
                }

            default:
                break
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if let url = navigationAction.request.url, url.isFileURL {
                decisionHandler(.allow)
                return
            }
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https"
            {
                parent.onOpenURL(url)
            }
            decisionHandler(.cancel)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard let editorView = webView as? EditorWebView else { return }
            editorView.isReady = false
            loadedBuffer = nil
            appliedConfig = nil
            editorView.reload()
        }
    }
}

@MainActor
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: CodeEditorView.Coordinator?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.didReceive(message)
    }
}

@MainActor
final class EditorWebView: WKWebView {
    let scriptHandler: WeakScriptHandler
    var isReady: Bool = false
    var onEscape: (() -> Void)?

    private init(configuration: WKWebViewConfiguration, scriptHandler: WeakScriptHandler) {
        self.scriptHandler = scriptHandler
        super.init(frame: .zero, configuration: configuration)
        isOpaque = false
        backgroundColor = .clear
        scrollView.isScrollEnabled = false
        scrollView.bounces = false
        scrollView.contentInsetAdjustmentBehavior = .never
        if let url = Bundle.main.url(forResource: "editor", withExtension: "html") {
            loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func makeConfigured() -> EditorWebView {
        let handler = WeakScriptHandler()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.userContentController.add(handler, name: "editor")
        return EditorWebView(configuration: config, scriptHandler: handler)
    }

    override var keyCommands: [UIKeyCommand]? {
        var cmds = super.keyCommands ?? []
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape))
        esc.wantsPriorityOverSystemBehavior = true
        cmds.append(esc)
        return cmds
    }

    @objc private func handleEscape() {
        onEscape?()
    }
}

struct HTMLPreviewView: UIViewRepresentable {
    let html: String
    let onOpenURL: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpenURL: onOpenURL)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        context.coordinator.lastHTML = html
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onOpenURL = onOpenURL
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var onOpenURL: (URL) -> Void
        var lastHTML: String = ""

        init(onOpenURL: @escaping (URL) -> Void) {
            self.onOpenURL = onOpenURL
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https"
            {
                onOpenURL(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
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
