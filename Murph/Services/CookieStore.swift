import Foundation
import WebKit

@MainActor
final class CookieStore {
    static let shared = CookieStore()

    private init() {}

    func syncFromWebView() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        let shared = HTTPCookieStorage.shared
        for cookie in cookies {
            shared.setCookie(cookie)
        }
    }

    func cookies(for url: URL) -> [HTTPCookie] {
        HTTPCookieStorage.shared.cookies(for: url) ?? []
    }

    func cookieHeader(for url: URL) -> String? {
        let list = cookies(for: url)
        guard !list.isEmpty else { return nil }
        return list.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    func hasCookies(for platform: Platform) -> Bool {
        let all = HTTPCookieStorage.shared.cookies ?? []
        return all.contains { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return platform.cookieDomains.contains { target in
                domain == target || domain.hasSuffix(".\(target)")
            }
        }
    }

    func clearCookies(for platform: Platform) async {
        let targets = platform.cookieDomains
        let shared = HTTPCookieStorage.shared
        for cookie in shared.cookies ?? [] {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if targets.contains(where: { domain == $0 || domain.hasSuffix(".\($0)") }) {
                shared.deleteCookie(cookie)
            }
        }

        let store = WKWebsiteDataStore.default().httpCookieStore
        let webCookies = await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        for cookie in webCookies {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if targets.contains(where: { domain == $0 || domain.hasSuffix(".\($0)") }) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    store.delete(cookie) { continuation.resume() }
                }
            }
        }
    }
}
