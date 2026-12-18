import SwiftUI
import UIKit
import WebKit
import XenonClient

@MainActor
@Observable
final class WorkspaceIconStore {
    static let shared = WorkspaceIconStore()

    private static let ttl: TimeInterval = 60

    private enum Entry {
        case image(UIImage, Date)
        case missing(Date)
    }

    private var cache: [String: Entry] = [:]
    private var inFlight: Set<String> = []

    func image(for key: String) -> UIImage? {
        if case .image(let img, _) = cache[key] {
            return img
        }
        return nil
    }

    func loadIfNeeded(session: XenonSession, workspaceID: WorkspaceID) async {
        let hostKey = session.activeHost?.id.rawValue.uuidString ?? "none"
        let key = "\(hostKey)::\(workspaceID.rawValue)"
        if inFlight.contains(key) {
            return
        }
        let now = Date()
        switch cache[key] {
        case .image(_, let at) where now.timeIntervalSince(at) < Self.ttl:
            return
        case .missing(let at) where now.timeIntervalSince(at) < Self.ttl:
            return
        default:
            break
        }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        let fetched: RawHostFile?
        do {
            fetched = try await session.fetchWorkspaceIcon(workspaceID: workspaceID)
        } catch {
            return
        }
        guard let raw = fetched else {
            cache[key] = .missing(Date())
            return
        }
        if let img = UIImage(data: raw.data) {
            cache[key] = .image(img, Date())
            return
        }
        if raw.mimeType.lowercased().contains("svg"),
           let img = await SVGRasterizer.render(svgData: raw.data, size: 72)
        {
            cache[key] = .image(img, Date())
            return
        }
        cache[key] = .missing(Date())
    }
}

@MainActor
private final class SVGRasterizer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<UIImage?, Never>?

    static func render(svgData: Data, size: CGFloat) async -> UIImage? {
        let renderer = SVGRasterizer()
        return await renderer.run(svgData: svgData, size: size)
    }

    private func run(svgData: Data, size: CGFloat) async -> UIImage? {
        await withCheckedContinuation { cont in
            self.continuation = cont
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: size, height: size), configuration: config)
            wv.isOpaque = false
            wv.backgroundColor = .clear
            wv.scrollView.backgroundColor = .clear
            wv.navigationDelegate = self
            self.webView = wv
            let b64 = svgData.base64EncodedString()
            let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            <style>html,body{margin:0;padding:0;width:100%;height:100%;background:transparent;overflow:hidden}
            img{width:100%;height:100%;display:block;object-fit:contain}</style></head>
            <body><img src="data:image/svg+xml;base64,\(b64)"></body></html>
            """
            wv.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        config.snapshotWidth = NSNumber(value: Double(webView.bounds.width))
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self else { return }
            self.finish(image)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish(nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(nil)
    }

    private func finish(_ image: UIImage?) {
        let cont = continuation
        continuation = nil
        webView = nil
        cont?.resume(returning: image)
    }
}

struct WorkspaceIconView: View {
    let session: XenonSession
    let workspace: Workspace
    let size: CGFloat
    let cornerRadius: CGFloat
    let isSelected: Bool
    let darkRail: Bool

    private var cacheKey: String {
        let hostKey = session.activeHost?.id.rawValue.uuidString ?? "none"
        return "\(hostKey)::\(workspace.id.rawValue)"
    }

    var body: some View {
        let img = WorkspaceIconStore.shared.image(for: cacheKey)
        Group {
            if let img {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay {
                        if darkRail && isSelected {
                            RoundedRectangle(cornerRadius: cornerRadius + 2, style: .continuous)
                                .stroke(Color.accentColor, lineWidth: 2)
                                .padding(-2)
                        }
                    }
            } else {
                Text(monogram(workspace.name))
                    .font(.system(size: size >= 32 ? 12 : 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(
                        darkRail
                            ? (isSelected ? Color.white : Color.white.opacity(0.8))
                            : Color.primary
                    )
                    .frame(width: size, height: size)
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(
                                darkRail
                                    ? (isSelected ? Color.accentColor : Color.white.opacity(0.08))
                                    : Color.primary.opacity(0.08)
                            )
                    )
            }
        }
        .task(id: cacheKey) {
            await WorkspaceIconStore.shared.loadIfNeeded(session: session, workspaceID: workspace.id)
        }
    }

    private func monogram(_ name: String) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.count >= 2 {
            return String(words[0].prefix(1) + words[1].prefix(1)).uppercased()
        }
        return String(name.prefix(2)).uppercased()
    }
}
