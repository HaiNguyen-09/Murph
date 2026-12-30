import SwiftUI
import WebKit

struct WebLoginView: View {
    @Environment(\.dismiss) private var dismiss
    let platform: Platform

    var body: some View {
        NavigationStack {
            LoginWebViewRepresentable(url: platform.loginURL)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Đăng nhập \(platform.displayName)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Lưu & Đóng") {
                            Task {
                                await CookieStore.shared.syncFromWebView()
                                dismiss()
                            }
                        }
                    }
                }
        }
    }
}

private struct LoginWebViewRepresentable: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = ExtractorHTTP.defaultUserAgent
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
