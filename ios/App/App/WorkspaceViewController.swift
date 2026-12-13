import Capacitor
import UIKit
import WebKit

// 保留 Capacitor 的同源静态资源处理，只接管需要工作区身份的图片。
private final class WorkspaceAssetHandler: NSObject, WKURLSchemeHandler {
    let assets: WKURLSchemeHandler
    let media: WorkspaceMedia
    private var loading: [ObjectIdentifier: String] = [:]

    init(assets: WKURLSchemeHandler, media: WorkspaceMedia) {
        self.assets = assets
        self.media = media
    }

    private func mediaPath(_ task: WKURLSchemeTask) -> String? {
        guard task.request.httpMethod == "GET", let url = task.request.url,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.host == "localhost", WorkspaceMedia.isMediaPath(parts.percentEncodedPath) else { return nil }
        return parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let path = mediaPath(task), let url = task.request.url else {
            assets.webView(webView, start: task)
            return
        }
        let key = ObjectIdentifier(task)
        let id = UUID().uuidString
        loading[key] = id
        let media = self.media
        media.http.queue.async {
            media.load(path, id: id) { result in
                DispatchQueue.main.async {
                    guard self.loading.removeValue(forKey: key) == id else { return }
                    switch result {
                    case .success(let image):
                        let headers = ["Content-Type": image.mime, "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff",
                                       "Content-Security-Policy": "default-src 'none'; sandbox"]
                        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers) {
                            task.didReceive(response)
                            task.didReceive(image.data)
                            task.didFinish()
                        } else { task.didFailWithError(URLError(.badServerResponse)) }
                    case .failure(let error):
                        task.didFailWithError(error)
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        if let id = loading.removeValue(forKey: ObjectIdentifier(task)) {
            let http = media.http
            http.queue.async { http.cancel(id) }
        } else if mediaPath(task) == nil {
            assets.webView(webView, stop: task)
        }
    }
}

private final class WorkspaceWebConfiguration: WKWebViewConfiguration {
    var media: WorkspaceMedia?

    override func setURLSchemeHandler(_ handler: WKURLSchemeHandler?, forURLScheme scheme: String) {
        if let handler, handler is WebViewAssetHandler, let media {
            super.setURLSchemeHandler(WorkspaceAssetHandler(assets: handler, media: media), forURLScheme: scheme)
        } else {
            super.setURLSchemeHandler(handler, forURLScheme: scheme)
        }
    }
}

final class WorkspaceViewController: CAPBridgeViewController {
    private let workspace = NativeWorkspacePlugin()
    private var graphActive = false
    private var previousOrientation: UIInterfaceOrientationMask = .portrait

    override func webViewConfiguration(for instanceConfiguration: InstanceConfiguration) -> WKWebViewConfiguration {
        let defaults = super.webViewConfiguration(for: instanceConfiguration)
        let config = WorkspaceWebConfiguration()
        config.media = workspace.media
        config.websiteDataStore = defaults.websiteDataStore
        config.preferences = defaults.preferences
        // 允许用户手势缩放，同时避免小字号输入框被系统自动放大。
        config.ignoresViewportScaleLimits = true
        config.defaultWebpagePreferences = defaults.defaultWebpagePreferences
        config.applicationNameForUserAgent = defaults.applicationNameForUserAgent
        config.allowsInlineMediaPlayback = defaults.allowsInlineMediaPlayback
        config.mediaTypesRequiringUserActionForPlayback = defaults.mediaTypesRequiringUserActionForPlayback
        config.limitsNavigationsToAppBoundDomains = defaults.limitsNavigationsToAppBoundDomains
        return config
    }

    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(workspace)
        let viewport = WKUserScript(source: """
            const viewport = document.querySelector('meta[name="viewport"]');
            if (viewport) viewport.content += ', maximum-scale=1';
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
        webView?.configuration.userContentController.addUserScript(viewport)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let webView else { return }
        let container = UIView()
        container.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.082, green: 0.125, blue: 0.122, alpha: 1)
                : UIColor(red: 0.965, green: 0.961, blue: 0.945, alpha: 1)
        }
        view = container
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        // 页面负责避让安全区，键盘弹出时才缩短网页视口。
        container.keyboardLayoutGuide.usesBottomSafeArea = false
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.keyboardLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor), webView.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { graphActive ? .landscape : super.supportedInterfaceOrientations }
    override var prefersStatusBarHidden: Bool { graphActive || super.prefersStatusBarHidden }

    func setGraphPresentation(_ active: Bool) {
        guard graphActive != active, let scene = view.window?.windowScene else { return }
        if active {
            let orientation = scene.interfaceOrientation
            previousOrientation = orientation == .unknown ? .portrait : UIInterfaceOrientationMask(rawValue: 1 << orientation.rawValue)
        }
        graphActive = active
        setNeedsUpdateOfSupportedInterfaceOrientations()
        setNeedsStatusBarAppearanceUpdate()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: active ? .landscape : previousOrientation))
    }
}
