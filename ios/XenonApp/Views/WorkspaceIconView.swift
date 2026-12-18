import SwiftUI
import UIKit
import WebKit
import XenonClient

@MainActor
@Observable
final class WorkspaceIconStore {
    static let shared = WorkspaceIconStore()

    private enum Entry {
        case loading
        case image(UIImage)
        case missing
    }

    private var cache: [String: Entry] = [:]

    func image(for key: String) -> UIImage? {
        if case .image(let img) = cache[key] {
            return img
        }
        return nil
    }

    func loadIfNeeded(session: XenonSession, workspaceID: WorkspaceID) async {
        let hostKey = session.activeHost?.id.rawValue.uuidString ?? "none"
        let key = "\(hostKey)::\(workspaceID.rawValue)"
        if cache[key] != nil {
            return
        }
        cache[key] = .loading
        guard let raw = try? await session.fetchWorkspaceIcon(workspaceID: workspaceID) else {
            cache[key] = .missing
            return
        }
        if let img = UIImage(data: raw.data) {
            cache[key] = .image(img)
            return
        }
        if raw.mimeType.lowercased().contains("svg"),
           let svg = String(data: raw.data, encoding: .utf8),
           let img = await SVGRasterizer.render(svg: svg, size: 72)
        {
            cache[key] = .image(img)
            return
        }
        cache[key] = .missing
    }
}

@MainActor
private final class SVGRasterizer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<UIImage?, Never>?

    static func render(svg: String, size: CGFloat) async -> UIImage? {
        let renderer = SVGRasterizer()
        return await renderer.run(svg: svg, size: size)
    }

    private func run(svg: String, size: CGFloat) async -> UIImage? {
        await withCheckedContinuation { cont in
            self.continuation = cont
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: size, height: size))
            wv.isOpaque = false
            wv.backgroundColor = .clear
            wv.scrollView.backgroundColor = .clear
            wv.navigationDelegate = self
            self.webView = wv
            let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            <style>html,body{margin:0;padding:0;width:100%;height:100%;background:transparent;overflow:hidden}
            svg{width:100%;height:100%;display:block}</style></head><body>\(svg)</body></html>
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
            let cont = self.continuation
            self.continuation = nil
            self.webView = nil
            cont?.resume(returning: image)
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
