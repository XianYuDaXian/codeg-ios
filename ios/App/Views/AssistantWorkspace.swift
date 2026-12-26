import SwiftUI
import WebKit

// Offline, no credentials or network. Both renderers are built from the WebUI components.
struct AssistantRenderer: UIViewRepresentable {
    static let offlineStore = WKWebsiteDataStore.nonPersistent()
    let payload: [String: Any]
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Self.offlineStore
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        if let url = Bundle.main.url(forResource: "AssistantRenderer", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url)
        }
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {
        var value = payload
        value["dark"] = scheme == .dark
        let next = value as NSDictionary
        guard !next.isEqual(context.coordinator.value) else { return }
        context.coordinator.value = next
        context.coordinator.draw(web)
    }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var ready = false
        var value = NSDictionary()
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            draw(webView)
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            webView.reload()
        }
        func draw(_ web: WKWebView) {
            guard ready else { return }
            web.callAsyncJavaScript("window.renderAssistant(value)", arguments: ["value": value], in: nil, in: .page, completionHandler: nil)
        }
    }
}

struct AssistantFace: View {
    let avatar: PABotAvatar
    let name: String
    let star: Bool
    let size: CGFloat
    let live: PABotLive?
    var working = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            let look = live?.look(at: tick.date) ?? (working ? "working" : "idle")
            let dot = live?.attention == "needs_you" ? "waiting" : ((live?.unread ?? 0) > 0 ? "unread" : "")
            AssistantRenderer(payload: ["avatar": avatar.renderProps, "look": look, "name": name,
                                        "star": star, "dot": dot, "size": size])
                .frame(width: size * 1.5, height: size * 1.65)
                .allowsHitTesting(false).accessibilityHidden(true)
        }.frame(width: size, height: size)
    }
}

extension PABotAvatar {
    var renderProps: [String: String] {
        var props = ["kind": kind, "color": color ?? "black", "shape": shape ?? "ring"]
        props["emoji"] = emoji ?? glyph
        if let dataUrl, dataUrl.hasPrefix("data:image/") { props["data_url"] = dataUrl }
        return props
    }
}

enum AssistantPage: String, Identifiable, CaseIterable {
    case chat, roster, identity, persona, notify, advanced, communication, projects, proactive, automation, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chat: return "完整助手"
        case .roster: return "管理所有助手"
        case .identity: return "身份与大脑"
        case .persona: return "人设与记忆"
        case .notify: return "通知"
        case .advanced: return "高级"
        case .communication: return "沟通"
        case .projects: return "你的项目"
        case .proactive: return "主动与通知"
        case .automation: return "派活与自动"
        case .about: return "了解你"
        }
    }
    func url(base: String, bot: Int?) -> URL? {
        guard var parts = URLComponents(string: base), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.host != nil, parts.user == nil, parts.password == nil else { return nil }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        parts.path += "/mobile"
        parts.fragment = nil
        var query = [URLQueryItem(name: "tab", value: "assistant")]
        if self != .roster {
            query.append(URLQueryItem(name: "v", value: "bot"))
            if let bot, bot > 0 { query.append(URLQueryItem(name: "id", value: String(bot))) }
            if self != .chat { query.append(URLQueryItem(name: "pa", value: rawValue)) }
        }
        parts.queryItems = query
        return parts.url
    }
}

struct AssistantMenu: View {
    @Binding var page: AssistantPage?
    var body: some View {
        Menu {
            Section("当前助手") {
                ForEach([AssistantPage.identity, .persona, .notify, .advanced]) { target in
                    Button(target.title) { page = target }
                }
            }
            Section("所有助手共用") {
                ForEach([AssistantPage.communication, .projects, .proactive, .automation, .about]) { target in
                    Button(target.title) { page = target }
                }
            }
            Button("管理所有助手", systemImage: "person.2") { page = .roster }
            Button("完整助手", systemImage: "rectangle.expand.vertical") { page = .chat }
        } label: {
            Image(systemName: "slider.horizontal.3").font(.system(size: 17)).frame(width: 36, height: 40)
        }.accessibilityLabel("助手设置与管理")
    }
}

struct AssistantWorkspace: View {
    let page: AssistantPage
    let bot: Int?
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    @State private var retry = 0
    @State private var loading = true

    var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    ContentUnavailableView { Label("助手加载失败", systemImage: "wifi.exclamationmark") }
                    description: { Text(failure) } actions: {
                        Button("重试") { self.failure = nil; loading = true; retry += 1 }
                    }
                } else if let client = model.apiClient, let url = page.url(base: client.baseURL, bot: bot) {
                    AssistantWorkspaceWeb(url: url, client: client, loading: $loading, failure: $failure)
                        .id(retry).overlay { if loading { ProgressView() } }
                } else { ContentUnavailableView("尚未连接服务器", systemImage: "wifi.slash") }
            }
            .navigationTitle(page.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .onChange(of: model.activeServerId) { _, _ in dismiss() }
    }
}

private struct AssistantWorkspaceWeb: UIViewRepresentable {
    let url: URL
    let client: CodegClient
    @Binding var loading: Bool
    @Binding var failure: String?
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = client.assistantWebStore
        // Only the selected server's top frame gets the existing login. Never put credentials in the URL.
        let origin = url.absoluteString
        let args = (try? JSONEncoder().encode([origin, client.token])) ?? Data()
        let script = """
        (() => {
          const [base, token] = \(String(decoding: args, as: UTF8.self));
          if (location.origin !== new URL(base).origin || !token) return;
          if (!localStorage.getItem('codeg_token')) localStorage.setItem('codeg_token', token);
          localStorage.setItem('codeg:ui-mode', 'mobile');
        })()
        """
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: AssistantWorkspaceWeb
        init(_ parent: AssistantWorkspaceWeb) { self.parent = parent }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let destination = action.request.url, destination.scheme == parent.url.scheme,
                  destination.host == parent.url.host, destination.port == parent.url.port else {
                decisionHandler(.cancel); return
            }
            if action.targetFrame == nil { webView.load(action.request); decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
        func fail(_ error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            parent.failure = error.localizedDescription
        }
    }
}
