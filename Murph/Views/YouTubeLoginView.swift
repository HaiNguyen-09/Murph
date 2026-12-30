import SwiftUI
import WebKit

struct YouTubeLoginView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            YouTubeLoginWebView()
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Đăng nhập YouTube")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Lưu & Đóng") {
                            Task {
                                await YouTubeAuth.shared.syncFromWebView()
                                dismiss()
                            }
                        }
                    }
                }
        }
    }
}

private struct YouTubeLoginWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = ExtractorHTTP.defaultUserAgent
        if let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fm.youtube.com") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
