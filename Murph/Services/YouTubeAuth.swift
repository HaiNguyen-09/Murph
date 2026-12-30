import Foundation
import WebKit
import CryptoKit
import Combine

/// Dedicated optional YouTube-only session store (used only when guest access is blocked by YouTube anti-bot).
/// All other platforms remain 100% guest.
@MainActor
final class YouTubeAuth: ObservableObject {
    static let shared = YouTubeAuth()

    @Published private(set) var isSignedIn: Bool = false

    private let domains = ["youtube.com", "google.com"]

    private init() {
        refreshSignedInFlag()
    }

    func syncFromWebView() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await withCheckedContinuation { continuation in
            store.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        let shared = HTTPCookieStorage.shared
        for cookie in cookies {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if domains.contains(where: { domain == $0 || domain.hasSuffix(".\($0)") }) {
                shared.setCookie(cookie)
            }
        }
        refreshSignedInFlag()
    }

    func refreshSignedInFlag() {
        let cookies = relevantCookies()
        let authNames = Set(["SAPISID", "__Secure-3PAPISID", "LOGIN_INFO", "SID"])
        isSignedIn = cookies.contains { authNames.contains($0.name) }
    }

    func cookieHeader(for url: URL) -> String? {
        let list = HTTPCookieStorage.shared.cookies(for: url) ?? relevantCookies()
        guard !list.isEmpty else { return nil }
        return list.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    func sapisidHashAuthorization(origin: String = "https://www.youtube.com") -> String? {
        let cookies = relevantCookies()
        guard let sapisid = cookies.first(where: { $0.name == "SAPISID" })?.value
            ?? cookies.first(where: { $0.name == "__Secure-3PAPISID" })?.value else {
            return nil
        }
        let timestamp = Int(Date().timeIntervalSince1970)
        let input = "\(timestamp) \(sapisid) \(origin)"
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(timestamp)_\(hex)"
    }

    func signOut() async {
        let shared = HTTPCookieStorage.shared
        for cookie in relevantCookies() {
            shared.deleteCookie(cookie)
        }

        let store = WKWebsiteDataStore.default().httpCookieStore
        let webCookies = await withCheckedContinuation { continuation in
            store.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        for cookie in webCookies {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if domains.contains(where: { domain == $0 || domain.hasSuffix(".\($0)") }) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    store.delete(cookie) { continuation.resume() }
                }
            }
        }
        isSignedIn = false
        AppLogger.info("YouTube", "Đã đăng xuất tài khoản YouTube.")
    }

    private func relevantCookies() -> [HTTPCookie] {
        (HTTPCookieStorage.shared.cookies ?? []).filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return domains.contains(where: { domain == $0 || domain.hasSuffix(".\($0)") })
        }
    }
}
