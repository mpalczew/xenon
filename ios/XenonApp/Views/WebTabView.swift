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
                        if tab.url != nil {
                            Button("Retry") {
                                tab.reload()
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
            addressFocused = (tab.url == nil)
        }
        .onChange(of: tab.displayAddress) { _, next in
            if !addressFocused {
                addressText = next
            }
        }
        .onChange(of: addressFocused) { _, focused in
            if !focused {
                addressText = tab.displayAddress
            }
        }
    }

    private var navigationBar: some View {
        HStack(spacing: 6) {
            navButton(
                systemImage: "chevron.left",
                label: "Back",
                enabled: tab.canGoBack,
                shortcut: "["
            ) {
                tab.goBack()
            }

            navButton(
                systemImage: "chevron.right",
                label: "Forward",
                enabled: tab.canGoForward,
                shortcut: "]"
            ) {
                tab.goForward()
            }

            navButton(
                systemImage: "arrow.clockwise",
                label: "Reload",
                enabled: tab.url != nil,
                shortcut: "r"
            ) {
                tab.reload()
            }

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

    private func navButton(
        systemImage: String,
        label: String,
        enabled: Bool,
        shortcut: KeyEquivalent,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? Color.primary : Color.secondary)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .keyboardShortcut(shortcut, modifiers: .command)
        .accessibilityLabel(label)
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
