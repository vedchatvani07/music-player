import Cocoa
import ScreenSaver
import WebKit

@objc(MeloScreenSaverView)
final class MeloScreenSaverView: ScreenSaverView {
    private var webView: WKWebView?

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        setupView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        animationTimeInterval = 1.0 / 30.0
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = true
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")

        let view = WKWebView(frame: bounds, configuration: config)
        view.autoresizingMask = [.width, .height]
        view.setValue(false, forKey: "drawsBackground")
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor

        addSubview(view)
        self.webView = view
        loadScreensaverHTML()
    }

    private func loadScreensaverHTML() {
        let bundle = Bundle(for: MeloScreenSaverView.self)
        if let htmlURL = bundle.url(forResource: "index", withExtension: "html") {
            let dirURL = htmlURL.deletingLastPathComponent()
            webView?.loadFileURL(htmlURL, allowingReadAccessTo: dirURL)
        }
    }

    override func draw(_ rect: NSRect) {
        NSColor.black.setFill()
        rect.fill()
    }

    override func startAnimation() {
        super.startAnimation()
        webView?.evaluateJavaScript("window.__meloResume && window.__meloResume();", completionHandler: nil)
    }

    override func stopAnimation() {
        webView?.evaluateJavaScript("window.__meloPause && window.__meloPause();", completionHandler: nil)
        super.stopAnimation()
    }

    override var hasConfigureSheet: Bool {
        return false
    }

    override var configureSheet: NSWindow? {
        return nil
    }

    deinit {
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
    }
}
