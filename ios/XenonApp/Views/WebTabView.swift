import SwiftUI
import UIKit
import WebKit

struct WebTabView: View {
    @Bindable var tab: WebTab
    let onOpenInEditor: (String) -> Void
    let onClose: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var addressText = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            navigationBar
            progressLine
            Divider()

            ZStack {
                WebViewContainer(webView: tab.webView)
                    .ignoresSafeArea(.container, edges: .bottom)

                if let error = tab.navigationError {
                    ContentUnavailableView {
                        Label("Page Could Not Load", systemImage: "globe")
                    } description: {
                        Text(error)
                    } actions: {
                        if let current = tab.url {
                            Button("Retry") {
                                tab.navigate(to: WebAddress.display(current))
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
                } else if tab.url == nil && !tab.isLoading {
                    ContentUnavailableView {
                        Label("Web Tab", systemImage: "globe")
                    } description: {
                        Text("Enter a URL (defaults to https://) or a host file path like ~/…/mock.html.")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
                }
            }
        }
        .onAppear {
            tab.onOpenExternalURL = { openURL($0) }
            addressText = tab.displayAddress
            if tab.url == nil {
                addressFocused = true
            }
        }
        .onChange(of: tab.id) { _, _ in
            tab.onOpenExternalURL = { openURL($0) }
            addressText = tab.displayAddress
            if tab.url == nil {
                addressFocused = true
            }
        }
        .onChange(of: tab.displayAddress) { _, next in
            if !addressFocused {
                addressText = next
            }
        }
    }

    private var navigationBar: some View {
        HStack(spacing: 6) {
            Button {
                tab.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(tab.canGoBack ? .primary : .quaternary)
            .disabled(!tab.canGoBack)
            .keyboardShortcut("[", modifiers: .command)
            .accessibilityLabel("Back")

            Button {
                tab.goForward()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(tab.canGoForward ? .primary : .quaternary)
            .disabled(!tab.canGoForward)
            .keyboardShortcut("]", modifiers: .command)
            .accessibilityLabel("Forward")

            HStack(spacing: 6) {
                TextField("URL or host file path", text: $addressText)
                    .font(.callout.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit {
                        if tab.navigate(to: addressText) {
                            addressFocused = false
                        }
                    }

                if let safariURL = tab.safariURL {
                    Button {
                        openURL(safariURL)
                    } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open in Safari")
                } else if let hostPath = tab.hostFilePath {
                    Button {
                        onOpenInEditor(hostPath)
                    } label: {
                        Image(systemName: "doc.text")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open in Editor")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
            )

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("w", modifiers: .command)
            .accessibilityLabel("Close Web Tab")
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(Color(.secondarySystemBackground).opacity(0.5))
    }

    private var progressLine: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: tab.isLoading ? geo.size.width * max(0.05, tab.estimatedProgress) : 0, height: 2)
                .animation(.easeOut(duration: 0.18), value: tab.estimatedProgress)
        }
        .frame(height: 2)
    }
}

private struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        embed(webView, in: host)
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        if webView.superview !== host {
            embed(webView, in: host)
        }
    }

    private func embed(_ child: WKWebView, in host: UIView) {
        host.subviews.forEach { $0.removeFromSuperview() }
        child.removeFromSuperview()
        child.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            child.topAnchor.constraint(equalTo: host.topAnchor),
            child.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
    }
}
