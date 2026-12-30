import Foundation
import WebKit

/// Headless WKWebView helper used as a no-JIT fallback for JS/login-gated sites (e.g. RedNote, Instagram, Facebook, TikTok).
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
        let webView = try await loadPage(url: url, mobileUserAgent: mobileUserAgent, timeout: timeout)
        defer { teardown(webView) }

        if waitAfterLoad > 0 {
            try? await Task.sleep(nanoseconds: UInt64(waitAfterLoad * 1_000_000_000))
        }
        return try await webView.evaluateJavaScript(javascript)
    }

    /// Loads a page and polls a JS snippet returning `{"ready": true/false, ...}` until hydrated or timed out.
    func loadAndPoll(
        url: URL,
        pollJavascript: String,
        mobileUserAgent: Bool = true,
        maxWait: TimeInterval = 10.0,
        pollInterval: TimeInterval = 0.45,
        timeout: TimeInterval = 22
    ) async throws -> String? {
        let webView = try await loadPage(url: url, mobileUserAgent: mobileUserAgent, timeout: timeout)
        defer { teardown(webView) }

        let deadline = Date().addingTimeInterval(maxWait)
        var lastResult: String?

        while Date() < deadline {
            if let str = try? await webView.evaluateJavaScript(pollJavascript) as? String {
                lastResult = str
                if let data = str.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (obj["ready"] as? Bool) == true {
                    return str
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
        return lastResult
    }

    private func loadPage(url: URL, mobileUserAgent: Bool, timeout: TimeInterval) async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.navigationDelegate = self
        if mobileUserAgent {
            webView.customUserAgent = ExtractorHTTP.defaultUserAgent
        } else {
            webView.customUserAgent = ExtractorHTTP.desktopUserAgent
        }
        self.activeWebView = webView

        do {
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
            return webView
        } catch {
            teardown(webView)
            throw error
        }
    }

    private func teardown(_ webView: WKWebView) {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        activeWebView = nil
        continuation = nil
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
