import Foundation
import WebKit

/// Headless WKWebView helper used as a no-JIT fallback for JS/login-gated sites (e.g. RedNote, Instagram, Facebook).
@MainActor
final class WebViewExtractor: NSObject, WKNavigationDelegate {
    static let shared = WebViewExtractor()

    private var activeWebView: WKWebView?
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?

    private override init() {
        super.init()
    }

    func loadAndEvaluate(
        url: URL,
        javascript: String,
        mobileUserAgent: Bool = true,
        waitAfterLoad: TimeInterval = 1.6,
        timeout: TimeInterval = 20
    ) async throws -> Any? {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.navigationDelegate = self
        if mobileUserAgent {
            webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"
        }
        self.activeWebView = webView

        defer {
            self.timeoutTask?.cancel()
            self.timeoutTask = nil
            webView.stopLoading()
            webView.navigationDelegate = nil
            self.activeWebView = nil
            self.continuation = nil
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            webView.load(request)

            self.timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if let pending = self.continuation {
                    self.continuation = nil
                    pending.resume(throwing: ExtractorError.network("Hết thời gian tải trang qua WKWebView."))
                }
            }
        }

        if waitAfterLoad > 0 {
            try? await Task.sleep(nanoseconds: UInt64(waitAfterLoad * 1_000_000_000))
        }

        let result = try await webView.evaluateJavaScript(javascript)
        return result
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        timeoutTask?.cancel()
        if let pending = continuation {
            continuation = nil
            pending.resume()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        timeoutTask?.cancel()
        if let pending = continuation {
            continuation = nil
            pending.resume(throwing: error)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        timeoutTask?.cancel()
        if let pending = continuation {
            continuation = nil
            pending.resume(throwing: error)
        }
    }
}
