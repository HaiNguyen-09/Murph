import SwiftUI

@main
struct AlbinoApp: App {
    @StateObject private var downloadManager = DownloadManager.shared
    @StateObject private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(downloadManager)
                .environmentObject(settings)
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        downloadManager.consumePendingSharedURLs()
                    }
                }
                .task {
                    await CookieStore.shared.syncFromWebView()
                    downloadManager.consumePendingSharedURLs()
                }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == "albino",
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let raw = components.queryItems?.first(where: { $0.name == "url" })?.value,
           let target = URL(string: raw) {
            downloadManager.enqueueQuickDownload(url: target)
        } else if url.scheme == "https" || url.scheme == "http" {
            downloadManager.enqueueQuickDownload(url: url)
        }
    }
}
