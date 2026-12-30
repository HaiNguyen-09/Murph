import Foundation
import Combine

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults: UserDefaults

    @Published var maxConcurrentDownloads: Int {
        didSet { defaults.set(maxConcurrentDownloads, forKey: "maxConcurrentDownloads") }
    }

    @Published var ffmpegThreads: Int {
        didSet { defaults.set(ffmpegThreads, forKey: "ffmpegThreads") }
    }

    @Published var preferH264Compatible: Bool {
        didSet { defaults.set(preferH264Compatible, forKey: "preferH264Compatible") }
    }

    @Published var transcodeToPhotosMP4: Bool {
        didSet { defaults.set(transcodeToPhotosMP4, forKey: "transcodeToPhotosMP4") }
    }

    @Published var lowPowerModeSE: Bool {
        didSet { defaults.set(lowPowerModeSE, forKey: "lowPowerModeSE") }
    }

    @Published var autoSaveToPhotos: Bool {
        didSet { defaults.set(autoSaveToPhotos, forKey: "autoSaveToPhotos") }
    }

    @Published var extractorScriptURL: String {
        didSet { defaults.set(extractorScriptURL, forKey: "extractorScriptURL") }
    }

    static let appGroupID = "group.com.hainguyen.murph"
    static let sharedURLQueueKey = "pendingSharedURLs"

    private init() {
        self.defaults = UserDefaults(suiteName: Self.appGroupID) ?? .standard
        let savedConcurrent = defaults.integer(forKey: "maxConcurrentDownloads")
        self.maxConcurrentDownloads = savedConcurrent == 0 ? 1 : max(1, min(savedConcurrent, 3))

        let savedThreads = defaults.integer(forKey: "ffmpegThreads")
        self.ffmpegThreads = savedThreads == 0 ? 1 : max(1, min(savedThreads, 2))

        if defaults.object(forKey: "preferH264Compatible") == nil {
            self.preferH264Compatible = true
        } else {
            self.preferH264Compatible = defaults.bool(forKey: "preferH264Compatible")
        }
        if defaults.object(forKey: "transcodeToPhotosMP4") == nil {
            self.transcodeToPhotosMP4 = true
        } else {
            self.transcodeToPhotosMP4 = defaults.bool(forKey: "transcodeToPhotosMP4")
        }
        if defaults.object(forKey: "lowPowerModeSE") == nil {
            self.lowPowerModeSE = true
        } else {
            self.lowPowerModeSE = defaults.bool(forKey: "lowPowerModeSE")
        }
        if defaults.object(forKey: "autoSaveToPhotos") == nil {
            self.autoSaveToPhotos = true
        } else {
            self.autoSaveToPhotos = defaults.bool(forKey: "autoSaveToPhotos")
        }
        self.extractorScriptURL = defaults.string(forKey: "extractorScriptURL") ?? ""
    }

    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static func popPendingSharedURLs() -> [URL] {
        let store = sharedDefaults
        let rawList = store.stringArray(forKey: sharedURLQueueKey) ?? []
        if !rawList.isEmpty {
            store.removeObject(forKey: sharedURLQueueKey)
        }
        return rawList.compactMap { URL(string: $0) }
    }

    static func pushPendingSharedURL(_ url: URL) {
        let store = sharedDefaults
        var list = store.stringArray(forKey: sharedURLQueueKey) ?? []
        if !list.contains(url.absoluteString) {
            list.append(url.absoluteString)
            store.set(list, forKey: sharedURLQueueKey)
        }
    }
}
