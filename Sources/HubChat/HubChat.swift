import UIKit
import WebKit

/// Launcher settings configured in the HubChat panel.
public struct HubChatSettings {
    public let color: UIColor
    public let isRight: Bool
    public let launcherText: String?
    public let launcherImage: URL?
    public let title: String?
    public let subtitle: String?

    /// Same contrast rule as widget.js.
    var onColor: UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: nil)
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
        return luminance > 0.45 ? UIColor(red: 11 / 255, green: 18 / 255, blue: 32 / 255, alpha: 1) : .white
    }

    init(json: [String: Any]) {
        func text(_ key: String) -> String? {
            guard let value = json[key] as? String, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return value
        }
        color = UIColor(hex: json["color"] as? String ?? "#2563eb")
        isRight = (json["position"] as? String) == "right"
        launcherText = text("launcher_text")
        launcherImage = text("launcher_image").flatMap(URL.init(string:))
        title = text("title")
        subtitle = text("subtitle")
    }
}

public extension Notification.Name {
    static let hubChatUnreadChanged = Notification.Name("HubChatUnreadChanged")
    static let hubChatSettingsLoaded = Notification.Name("HubChatSettingsLoaded")
}

/// Entry point: `HubChat.configure(widgetKey: "hc_...")` in AppDelegate, then
/// `HubChat.showLauncher(in: window)` or `HubChat.open()` from your own button.
public final class HubChat: NSObject {
    public static let shared = HubChat()

    public private(set) var widgetKey = ""
    public private(set) var baseURL = URL(string: "https://widget.hubchat.ir")!
    public private(set) var settings: HubChatSettings?
    public private(set) var unread = 0 { didSet { NotificationCenter.default.post(name: .hubChatUnreadChanged, object: self) } }
    public private(set) var isOpen = false

    /// Called for every widget event (ready, close, unread) with its payload.
    public var onEvent: ((String, [String: Any]) -> Void)?

    var widgetURL: URL { baseURL.appendingPathComponent("widget").appendingPathComponent(widgetKey) }

    /// Kept alive across opens so the conversation and unread events keep running.
    private(set) lazy var webView: WKWebView = makeWebView()
    private var loaded = false
    /// True once the page listens for messages; anything sent earlier would be lost.
    private var ready = false
    private lazy var pageDelegate = PageDelegate(self)
    private weak var presented: UIViewController?

    public static func configure(widgetKey: String, baseURL: URL? = nil) {
        shared.widgetKey = widgetKey
        if let baseURL { shared.baseURL = baseURL }
        shared.fetchSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { shared.load() }
    }

    /// Presents the chat panel full screen over the top-most view controller.
    public static func open(from viewController: UIViewController? = nil) {
        shared.load()
        guard shared.presented == nil, let host = viewController ?? UIApplication.shared.hubChatTopViewController else { return }
        let panel = HubChatViewController()
        panel.modalPresentationStyle = .fullScreen
        shared.presented = panel
        host.present(panel, animated: true)
    }

    public static func close() {
        shared.presented?.dismiss(animated: true)
    }

    /// Adds the floating launcher to a window or view.
    @discardableResult
    public static func showLauncher(in view: UIView, bottomOffset: CGFloat = 0) -> HubChatLauncherButton {
        let button = HubChatLauncherButton()
        button.install(in: view, bottomOffset: bottomOffset)
        return button
    }

    func load() {
        guard !loaded, !widgetKey.isEmpty else { return }
        loaded = true
        webView.load(URLRequest(url: widgetURL))
    }

    func didOpen() {
        isOpen = true
        unread = 0
        command("open")
    }

    func didClose() {
        isOpen = false
        presented = nil
        command("closed")
    }

    private var screen: [String: String]?

    /// Tells operators which app screen the user is on (shown next to the chat and in
    /// the panel's visit stats). Call it from viewDidAppear or your navigation coordinator.
    public static func setScreen(_ name: String, title: String? = nil) {
        let path = name.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !path.isEmpty else { return }
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        shared.screen = ["url": "app://screen/\(encoded)", "title": title ?? name]
        shared.sendScreen()
    }

    private var identity: [String: Any]?
    private var pendingLogout = false

    /// Identifies the logged-in user (name, mobile, email, national_code, …, "custom"
    /// and the server-made "signature"). See https://hubchat.ir/docs/widget-identify
    public static func identify(_ user: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(user) else { return }
        shared.identity = user
        shared.sendIdentity()
    }

    /// Call on sign-out: the chat of this user is cleared from the device.
    public static func logout() {
        shared.identity = nil
        shared.pendingLogout = true
        shared.sendIdentity()
    }

    private func sendIdentity() {
        guard ready else { return }
        if pendingLogout {
            pendingLogout = false
            webView.evaluateJavaScript("window.postMessage({source:'hubchat-loader',type:'logout'},'*');")
        }
        guard let identity,
              let data = try? JSONSerialization.data(withJSONObject: ["source": "hubchat-loader", "type": "identify", "user": identity]),
              let payload = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.postMessage(\(payload),'*');")
    }

    private func sendScreen() {
        guard ready, let screen,
              let data = try? JSONSerialization.data(withJSONObject: ["source": "hubchat-loader", "type": "page"].merging(screen) { $1 }),
              let payload = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.postMessage(\(payload),'*');")
    }

    private func command(_ type: String) {
        guard ready else { return }
        webView.evaluateJavaScript("window.postMessage({source:'hubchat-loader',type:'\(type)'},'*');")
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let bridge = "window.HubChatBridge={postMessage:function(m){window.webkit.messageHandlers.hubchat.postMessage(m);}};"
        configuration.userContentController.addUserScript(WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.add(WeakScriptHandler(self), name: "hubchat")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.957, green: 0.965, blue: 0.98, alpha: 1)
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = pageDelegate
        webView.uiDelegate = pageDelegate
        return webView
    }

    fileprivate func pageStarted() {
        ready = false
    }

    /// The page failed to load or iOS ended its process. An open panel reloads now, a closed one when it is opened.
    fileprivate func pageLost(reload: Bool) {
        ready = false
        loaded = false
        if reload, isOpen { load() }
    }

    fileprivate var isPageReady: Bool { ready }

    private func fetchSettings() {
        URLSession.shared.dataTask(with: widgetURL.appendingPathComponent("config")) { data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = json["settings"] as? [String: Any] else { return }
            DispatchQueue.main.async {
                self.settings = HubChatSettings(json: raw)
                NotificationCenter.default.post(name: .hubChatSettingsLoaded, object: self)
            }
        }.resume()
    }

    fileprivate func receive(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              message["source"] as? String == "hubchat",
              let type = message["type"] as? String else { return }

        switch type {
        case "close": HubChat.close()
        case "ready":
            ready = true
            sendScreen()
            sendIdentity()
            if isOpen { command("open") }
        case "unread": if !isOpen { unread = (message["count"] as? Int) ?? unread + 1 }
        default: break
        }
        onEvent?(type, message)
    }
}

/// Lives as long as the web view, which also runs while the panel is closed.
private final class PageDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    private weak var owner: HubChat?
    init(_ owner: HubChat) { self.owner = owner }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        owner?.pageStarted()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A link that opened outside the panel also ends here, with the chat page still in place.
        if owner?.isPageReady == false { owner?.pageLost(reload: false) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        owner?.pageLost(reload: true)
    }

    /// Links to other hosts (Telegram, phone, mail...) open outside the panel.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, action.navigationType == .linkActivated || action.targetFrame == nil, url.host != owner?.widgetURL.host {
            UIApplication.shared.open(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    /// window.open / target=_blank.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { UIApplication.shared.open(url) }
        return nil
    }
}

/// Avoids the retain cycle WKUserContentController creates with its handlers.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: HubChat?
    init(_ target: HubChat) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? String { target?.receive(body) }
    }
}

extension UIColor {
    convenience init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
        self.init(red: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

extension UIApplication {
    var hubChatTopViewController: UIViewController? {
        let window = connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first(where: \.isKeyWindow) }.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
