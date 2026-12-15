import Foundation
import Observation
import WebKit
import XenonClient

@MainActor
@Observable
final class WebTab: NSObject, Identifiable {
    let id = UUID()
    let workspaceID: WorkspaceID
    let webView: WKWebView

    private(set) var url: URL?
    private(set) var pageTitle: String?
    private(set) var isLoading = false
    private(set) var estimatedProgress: Double = 0
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var navigationError: String?

    var onOpenExternalURL: ((URL) -> Void)?

    private var pendingProgrammaticURL: URL?
    private var observations: [NSKeyValueObservation] = []
    private let schemeHandler: HostSchemeHandler

    var displayAddress: String { WebAddress.display(url) }

    var displayTitle: String {
        if let title = pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return WebAddress.shortLabel(for: url)
    }

    var safariURL: URL? {
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return nil
        }
        return url
    }

    var hostFilePath: String? {
        url.flatMap(WebAddress.hostFilePath(from:))
    }

    init(workspaceID: WorkspaceID, session: XenonSession, initialInput: String?) {
        self.workspaceID = workspaceID
        let handler = HostSchemeHandler(workspaceID: workspaceID, session: session)
        self.schemeHandler = handler

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.setURLSchemeHandler(handler, forURLScheme: WebAddress.hostScheme)
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        self.webView = wv

        super.init()

        wv.navigationDelegate = self
        wv.uiDelegate = self
        installObservers()

        if let initialInput {
            navigate(to: initialInput)
        }
    }

    @discardableResult
    func navigate(to input: String) -> Bool {
        guard let target = WebAddress.resolve(input) else { return false }
        navigationError = nil
        url = target.url
        if case .hostFile(let hostURL) = target {
            pendingProgrammaticURL = hostURL
        } else {
            pendingProgrammaticURL = nil
        }
        webView.load(URLRequest(url: target.url))
        return true
    }

    func reload() {
        let hadError = navigationError != nil
        navigationError = nil
        if let url, hadError || webView.url == nil {
            navigate(to: WebAddress.display(url))
        } else if webView.url != nil {
            webView.reload()
        }
    }

    func goBack() {
        navigationError = nil
        webView.goBack()
    }

    func goForward() {
        navigationError = nil
        webView.goForward()
    }

    func teardown() {
        schemeHandler.cancelAll()
        observations.removeAll()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
    }

    private func installObservers() {
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    if let next = wv.url {
                        self?.url = next
                    }
                }
            },
            webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in self?.pageTitle = wv.title }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in self?.isLoading = wv.isLoading }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in self?.estimatedProgress = wv.estimatedProgress }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in self?.canGoForward = wv.canGoForward }
            },
        ]
    }
}

extension WebTab: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard let dest = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = dest.scheme?.lowercased() ?? ""
        if scheme == WebAddress.hostScheme {
            let fromHost = navigationAction.sourceFrame.securityOrigin.protocol.lowercased() == WebAddress.hostScheme
            let isProgrammatic = pendingProgrammaticURL == dest
            let isHistory = navigationAction.navigationType == .backForward
                || navigationAction.navigationType == .reload
            if isProgrammatic {
                pendingProgrammaticURL = nil
            }
            decisionHandler(fromHost || isProgrammatic || isHistory ? .allow : .cancel)
            return
        }
        if navigationAction.targetFrame == nil, scheme == "http" || scheme == "https" {
            onOpenExternalURL?(dest)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationError = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let current = webView.url {
            url = current
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let current = webView.url {
            url = current
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        reportError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        reportError(error)
    }

    private func reportError(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled {
            return
        }
        navigationError = error.localizedDescription
    }
}

extension WebTab: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https"
        {
            onOpenExternalURL?(url)
        }
        return nil
    }
}

@MainActor
private final class HostSchemeHandler: NSObject, WKURLSchemeHandler {
    private let workspaceID: WorkspaceID
    private let session: XenonSession
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(workspaceID: WorkspaceID, session: XenonSession) {
        self.workspaceID = workspaceID
        self.session = session
    }

    func cancelAll() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let reqURL = urlSchemeTask.request.url,
              let path = WebAddress.hostFilePath(from: reqURL)
        else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        if let mainScheme = urlSchemeTask.request.mainDocumentURL?.scheme?.lowercased(),
           mainScheme != WebAddress.hostScheme
        {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }

        let key = ObjectIdentifier(urlSchemeTask)
        let wsID = workspaceID
        let session = self.session
        let task = Task { @MainActor [weak self] in
            do {
                let raw = try await session.fetchRawFile(workspaceID: wsID, path: path)
                guard let self, self.tasks.removeValue(forKey: key) != nil else { return }
                var contentType = raw.mimeType
                if let enc = raw.textEncodingName, !enc.isEmpty {
                    contentType += "; charset=\(enc)"
                }
                let response = HTTPURLResponse(
                    url: reqURL,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": contentType,
                        "Content-Length": "\(raw.data.count)",
                        "Cache-Control": "no-store",
                        "Access-Control-Allow-Origin": "*",
                    ]
                )!
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(raw.data)
                urlSchemeTask.didFinish()
            } catch {
                guard let self, self.tasks.removeValue(forKey: key) != nil else { return }
                urlSchemeTask.didFailWithError(error)
            }
        }
        tasks[key] = task
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        tasks.removeValue(forKey: key)?.cancel()
    }
}
