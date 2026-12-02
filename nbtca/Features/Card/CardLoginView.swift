import SwiftUI
import WebKit
import AuthenticationServices

struct CardLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var browserSession
    let completed: () -> Void
    @State private var useSystem: Bool
    @State private var reload = UUID()
    @State private var error: String?
    @State private var loading = true
    @State private var showHelp = false
    @State private var authorizing = false

    init(preferWeb: Bool = false, completed: @escaping () -> Void) {
        _useSystem = State(initialValue: !preferWeb && Logto.browserSignInEnabled && AuthStore.shared.session?.usedSystemBrowser != false)
        self.completed = completed
    }

    var body: some View {
        NavigationStack {
            Group {
                if useSystem { systemAuthorization }
                else { webAuthorization }
            }.navigationTitle("Card 授权").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(authorizing) }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("登录帮助", systemImage: "questionmark.circle") { showHelp = true }
                    }
                }
                .alert("Card 登录帮助", isPresented: $showHelp) {
                    Button("返回登录", role: .cancel) {}
                } message: {
                    Text("请在 Card 官方登录页完成验证。如果通行密钥不可用，可以选择账号已绑定的其他验证方式。")
                }
                .interactiveDismissDisabled(authorizing)
                .task { if useSystem { await authorizeInSystemBrowser() } }
        }.presentationSizing(.page)
    }

    private var systemAuthorization: some View {
        Group {
            if authorizing {
                ProgressView("正在授权 Card…")
            } else {
                ContentUnavailableView {
                    Label("Card 授权", systemImage: "person.badge.key")
                } description: {
                    if let error { Text(error) }
                } actions: {
                    Button("打开系统授权") { Task { await authorizeInSystemBrowser() } }
                        .buttonStyle(.borderedProminent)
                    Button("改用 App 内授权") {
                        error = nil
                        useSystem = false
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var webAuthorization: some View {
        VStack(spacing: 0) {
            if loading { ProgressView().padding(8) }
            if let error {
                Text(error).font(.callout).foregroundStyle(.secondary).padding()
                Button("重试") { self.error = nil; reload = UUID() }
            }
            CardAuthorizationBrowser(reload: reload, loading: $loading, failure: { error = $0 }, completed: {
                Task {
                    do { try await CardClient.shared.didLogin(); finish() }
                    catch { self.error = error.localizedDescription }
                }
            })
        }
    }

    private func authorizeInSystemBrowser() async {
        guard !authorizing else { return }
        authorizing = true
        error = nil
        defer { authorizing = false }
        let client = CardClient.shared
        let revision = client.loginRevision
        let account = AuthStore.shared.user
        do {
            let grant = try await CardOAuth.authorize { url in
                try await browserSession.authenticate(using: url, callback: .customScheme(CardOAuth.callbackScheme),
                                                       preferredBrowserSession: .shared, additionalHeaderFields: [:])
            }
            try await client.acceptOAuth(grant, expectedLogin: revision, account: account)
            finish()
        } catch is CancellationError {
        } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
        } catch let failure as CardError {
            error = failure.localizedDescription
        } catch {
            self.error = "Card 系统授权未完成，请重试。"
        }
    }

    private func finish() { completed(); dismiss() }
}

private struct CardAuthorizationBrowser: UIViewRepresentable {
    let reload: UUID
    @Binding var loading: Bool
    let failure: (String) -> Void
    let completed: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration(); config.websiteDataStore = CardClient.shared.dataStore
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.navigationDelegate = context.coordinator; browser.uiDelegate = context.coordinator
        return browser
    }
    func updateUIView(_ browser: WKWebView, context: Context) {
        context.coordinator.parent = self
        guard context.coordinator.reload != reload else { return }
        context.coordinator.reload = reload; context.coordinator.finished = false
        Task { @MainActor in
            await CardClient.shared.waitForLogout()
            await CardClient.shared.restore()
            guard context.coordinator.active, context.coordinator.reload == reload else { return }
            browser.load(URLRequest(url: CardRoute.url("/login?next=%2Fe")!))
        }
    }
    static func dismantleUIView(_ browser: WKWebView, coordinator: Coordinator) {
        coordinator.active = false; browser.stopLoading(); browser.navigationDelegate = nil; browser.uiDelegate = nil
    }
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: CardAuthorizationBrowser
        var reload: UUID?, finished = false, active = true
        init(parent: CardAuthorizationBrowser) { self.parent = parent }
        func webView(_ browser: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard active, let url = action.request.url, url.scheme == "https", url.user == nil, url.password == nil else { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        func webView(_ browser: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { if active { parent.loading = true } }
        func webView(_ browser: WKWebView, didFinish navigation: WKNavigation!) {
            guard active else { return }; parent.loading = false
            guard isLandingPage(browser.url) else { return }
            browser.evaluateJavaScript("!!document.querySelector('nav a.me[href=\"/me\"]:not(.signin)')") { [weak self, weak browser] result, _ in
                guard let self, self.active, !self.finished, result as? Bool == true,
                      self.isLandingPage(browser?.url) else { return }
                self.finished = true; self.parent.completed()
            }
        }
        private func isLandingPage(_ url: URL?) -> Bool {
            guard let url else { return false }
            return url.scheme == "https" && url.host == "card.nbtca.space" && (url.port == nil || url.port == 443)
                && url.user == nil && url.password == nil && url.path == "/e"
        }
        func webView(_ browser: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
        func webView(_ browser: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
        func webViewWebContentProcessDidTerminate(_ browser: WKWebView) { if active { parent.loading = false; parent.failure("授权页面无法连接，请重试") } }
        private func fail(_ error: Error) {
            guard active, (error as NSError).code != NSURLErrorCancelled else { return }
            parent.loading = false; parent.failure("授权页面无法连接，请重试")
        }
        func webView(_ browser: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.targetFrame == nil, action.request.url?.scheme == "https" { browser.load(action.request) }; return nil
        }
    }
}
