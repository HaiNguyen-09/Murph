import Foundation
import SwiftUI

enum Platform: String, CaseIterable, Identifiable, Codable {
    case youtube
    case tiktok
    case x
    case rednote
    case soundcloud
    case instagram
    case facebook

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .youtube: "YouTube"
        case .tiktok: "TikTok"
        case .x: "X (Twitter)"
        case .rednote: "RedNote"
        case .soundcloud: "SoundCloud"
        case .instagram: "Instagram"
        case .facebook: "Facebook"
        }
    }

    var symbolName: String {
        switch self {
        case .youtube: "play.rectangle.fill"
        case .tiktok: "music.note.tv.fill"
        case .x: "bubble.left.and.text.bubble.right.fill"
        case .rednote: "book.pages.fill"
        case .soundcloud: "waveform"
        case .instagram: "camera.fill"
        case .facebook: "person.2.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .youtube: .red
        case .tiktok: .pink
        case .x: .primary
        case .rednote: Color(red: 1.0, green: 0.14, blue: 0.26)
        case .soundcloud: .orange
        case .instagram: .purple
        case .facebook: .blue
        }
    }

    var loginURL: URL {
        switch self {
        case .youtube: URL(string: "https://m.youtube.com")!
        case .tiktok: URL(string: "https://www.tiktok.com/login")!
        case .x: URL(string: "https://x.com/i/flow/login")!
        case .rednote: URL(string: "https://www.rednote.com/login")!
        case .soundcloud: URL(string: "https://soundcloud.com/signin")!
        case .instagram: URL(string: "https://www.instagram.com/accounts/login/")!
        case .facebook: URL(string: "https://m.facebook.com/login")!
        }
    }

    var cookieDomains: [String] {
        switch self {
        case .youtube: ["youtube.com", "google.com"]
        case .tiktok: ["tiktok.com"]
        case .x: ["x.com", "twitter.com"]
        case .rednote: ["rednote.com", "xiaohongshu.com", "xhslink.com"]
        case .soundcloud: ["soundcloud.com"]
        case .instagram: ["instagram.com"]
        case .facebook: ["facebook.com", "fb.com", "fb.watch"]
        }
    }

    static func detect(from url: URL) -> Platform? {
        guard let host = url.host?.lowercased() else { return nil }
        for platform in Platform.allCases {
            if platform.cookieDomains.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
                return platform
            }
        }
        if host.contains("youtu.be") { return .youtube }
        if host.contains("twimg.com") { return .x }
        return nil
    }
}
