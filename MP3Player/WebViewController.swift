// Hosts the shared page (index.html from the Android repo) in a WKWebView and connects it to the app:
// the "native" message handler (Bridge), the mp3:// scheme for covers, and the edge swipe for "back".
// The contract between page and app is docs/BRIDGE.md in the Android repo (vendor/mp3player/docs/BRIDGE.md).
import UIKit
import WebKit
import MP3Core

final class WebViewController: UIViewController, WKNavigationDelegate, UIGestureRecognizerDelegate {
    private(set) var web: WKWebView!
    private let bridge: Bridge
    private var loaded = false
    private var pending: [String] = []          // callbacks sent before the page was ready

    init(bridge: Bridge) {
        self.bridge = bridge
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let config = WKWebViewConfiguration()
        let content = WKUserContentController()
        // set before the page script runs (BRIDGE.md, "Before the page loads")
        let boot = "window.__platform = 'ios'; window.__downloads = true; window.__customCovers = true; window.__coverBase = '\(CoverSchemeHandler.scheme)://cover/';"
        content.addUserScript(WKUserScript(source: boot, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addScriptMessageHandler(bridge, contentWorld: .page, name: "native")
        config.userContentController = content
        config.setURLSchemeHandler(CoverSchemeHandler(), forURLScheme: CoverSchemeHandler.scheme)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.contentInsetAdjustmentBehavior = .never   // the page uses env(safe-area-inset-*) itself
        web.scrollView.bounces = false
        web.allowsLinkPreview = false
        #if DEBUG
        if #available(iOS 16.4, *) { web.isInspectable = true }   // Safari → Develop → Simulator
        #endif
        view = web

        // iOS has no back button: a swipe from the left edge asks the page, like Android's back button
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeSwipe(_:)))
        edge.edges = .left
        edge.delegate = self
        web.addGestureRecognizer(edge)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        bridge.page = self
        // dark / light changed in the system: the page asks theme() again (BRIDGE.md, __theme)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (vc: WebViewController, _: UITraitCollection) in
            vc.call("__theme")
        }
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html") else {
            Logs.w("index.html missing from the app bundle")
            return
        }
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    // MARK: calling the page

    /// Runs a callback in the page, e.g. `call("__player", state)`. Arguments become JSON literals; the call is
    /// guarded (`window.__x && window.__x(...)`) like on Android. Safe from any thread.
    func call(_ function: String, _ args: Any...) {
        let list = args.map { json($0) }.joined(separator: ",")
        run("window.\(function)&&window.\(function)(\(list))")
    }

    func run(_ script: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.loaded { self.pending.append(script); return }
            self.web.evaluateJavaScript(script) { _, error in
                if let error { Logs.w("js \(script.prefix(60))", error) }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        let queued = pending
        pending = []
        queued.forEach(run)
    }

    /// The page's process was killed (memory pressure in the background): load it again.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Logs.w("web content process ended, reloading")
        loaded = false
        webView.reload()
    }

    /// Links in the page (Deezer, last.fm …) open in Safari, never inside the app.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, action.navigationType == .linkActivated,
           url.scheme == "https" || url.scheme == "http" {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: back

    @objc private func edgeSwipe(_ g: UIScreenEdgePanGestureRecognizer) {
        guard g.state == .ended, g.translation(in: view).x > 60 else { return }
        web.evaluateJavaScript("(window.__back ? window.__back() : false) === true", completionHandler: nil)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { statusBarStyle }
    var statusBarStyle: UIStatusBarStyle = .lightContent {
        didSet { setNeedsStatusBarAppearanceUpdate() }
    }
}
