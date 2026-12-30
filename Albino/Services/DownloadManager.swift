import Foundation
import Combine

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published var tasks: [DownloadTaskItem] = []

    private var activeWorkers: Int = 0
    private let settings = AppSettings.shared

    private init() {}

    func enqueueQuickDownload(url: URL) {
        let task = DownloadTaskItem(sourceURL: url)
        tasks.insert(task, at: 0)
        pumpQueue()
    }

    func enqueueCustomDownload(
        mediaInfo: MediaInfo,
        selectedFormat: MediaFormat?,
        downloadAllImages: Bool = false
    ) {
        let task = DownloadTaskItem(
            sourceURL: mediaInfo.sourceURL,
            platform: mediaInfo.platform,
            title: mediaInfo.title,
            thumbnailURL: mediaInfo.thumbnailURL,
            selectedFormat: selectedFormat,
            downloadAllImages: downloadAllImages
        )
        tasks.insert(task, at: 0)
        pumpQueue()
    }

    func retry(taskID: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[index].status = .queued
        pumpQueue()
    }

    func remove(taskID: UUID) {
        tasks.removeAll { $0.id == taskID }
    }

    func clearCompleted() {
        tasks.removeAll {
            if case .completed = $0.status { return true }
            return false
        }
    }

    func consumePendingSharedURLs() {
        let urls = AppSettings.popPendingSharedURLs()
        for url in urls {
            enqueueQuickDownload(url: url)
        }
    }

    private func pumpQueue() {
        let maxConcurrent = settings.lowPowerModeSE ? 1 : settings.maxConcurrentDownloads
        while activeWorkers < maxConcurrent,
              let nextIndex = tasks.lastIndex(where: { $0.status == .queued }) {
            let item = tasks[nextIndex]
            tasks[nextIndex].status = .extracting
            activeWorkers += 1

            let priority: TaskPriority = settings.lowPowerModeSE ? .utility : .userInitiated
            Task(priority: priority) { [weak self] in
                await self?.process(taskItem: item)
                await MainActor.run {
                    guard let self else { return }
                    self.activeWorkers = max(0, self.activeWorkers - 1)
                    self.pumpQueue()
                }
            }
        }
    }

    private func updateStatus(id: UUID, _ status: DownloadStatus) {
        if let idx = tasks.firstIndex(where: { $0.id == id }) {
            tasks[idx].status = status
        }
    }

    private func updateMetadata(id: UUID, info: MediaInfo) {
        if let idx = tasks.firstIndex(where: { $0.id == id }) {
            tasks[idx].title = info.title
            tasks[idx].thumbnailURL = info.thumbnailURL
        }
    }

    private func setSavedAudio(id: UUID, url: URL) {
        if let idx = tasks.firstIndex(where: { $0.id == id }) {
            tasks[idx].savedAudioFileURL = url
        }
    }

    private func process(taskItem: DownloadTaskItem) async {
        let id = taskItem.id
        var tempFiles: [URL] = []
        defer {
            for file in tempFiles {
                try? FileManager.default.removeItem(at: file)
            }
        }

        do {
            await CookieStore.shared.syncFromWebView()

            let info: MediaInfo
            let chosenFormat: MediaFormat?
            var galleryImages: [MediaFormat] = []

            if let preset = taskItem.selectedFormat {
                info = MediaInfo(
                    sourceURL: taskItem.sourceURL,
                    platform: taskItem.platform ?? .youtube,
                    title: taskItem.title,
                    thumbnailURL: taskItem.thumbnailURL,
                    formats: [preset]
                )
                chosenFormat = preset
            } else if taskItem.downloadAllImages {
                info = try await ExtractorRouter.shared.extract(url: taskItem.sourceURL)
                updateMetadata(id: id, info: info)
                galleryImages = info.images
                chosenFormat = nil
            } else {
                info = try await ExtractorRouter.shared.extract(url: taskItem.sourceURL)
                updateMetadata(id: id, info: info)
                if info.isGalleryOnly {
                    galleryImages = info.images
                    chosenFormat = nil
                } else {
                    chosenFormat = info.preferredQuickFormat(preferH264: settings.preferH264Compatible)
                }
            }

            if !galleryImages.isEmpty {
                let total = galleryImages.count
                for (index, img) in galleryImages.enumerated() {
                    let progress = Double(index) / Double(max(total, 1))
                    updateStatus(id: id, .downloading(progress: progress))
                    let localFile = try await downloadFile(from: img.url, headers: img.headers, suggestedExt: img.fileExtension) { frac in
                        let combined = (Double(index) + frac) / Double(max(total, 1))
                        Task { @MainActor in
                            self.updateStatus(id: id, .downloading(progress: combined))
                        }
                    }
                    tempFiles.append(localFile)
                    updateStatus(id: id, .processing(stage: "Đang lưu ảnh \(index + 1)/\(total)..."))
                    try await MediaProcessor.shared.saveImageToPhotos(at: localFile)
                }
                updateStatus(id: id, .completed(summary: "Đã lưu \(total) ảnh vào Ảnh"))
                return
            }

            guard let format = chosenFormat else {
                throw ExtractorError.noMediaFound
            }

            let outputURL: URL
            if format.isHLS {
                updateStatus(id: id, .processing(stage: "Đang tải luồng HLS..."))
                outputURL = try await MediaProcessor.shared.exportHLS(
                    url: format.url,
                    headers: format.headers,
                    audioOnly: format.kind == .audio
                )
                tempFiles.append(outputURL)
            } else if let audioURL = format.audioURL {
                updateStatus(id: id, .downloading(progress: 0.0))
                let videoFile = try await downloadFile(from: format.url, headers: format.headers, suggestedExt: format.fileExtension) { frac in
                    Task { @MainActor in
                        self.updateStatus(id: id, .downloading(progress: frac * 0.72))
                    }
                }
                tempFiles.append(videoFile)

                let audioFile = try await downloadFile(from: audioURL, headers: format.headers, suggestedExt: "m4a") { frac in
                    Task { @MainActor in
                        self.updateStatus(id: id, .downloading(progress: 0.72 + frac * 0.25))
                    }
                }
                tempFiles.append(audioFile)

                updateStatus(id: id, .processing(stage: "Đang ghép video & âm thanh..."))
                outputURL = try await MediaProcessor.shared.muxVideoAndAudio(videoURL: videoFile, audioURL: audioFile)
                tempFiles.append(outputURL)
            } else {
                outputURL = try await downloadFile(from: format.url, headers: format.headers, suggestedExt: format.fileExtension) { frac in
                    Task { @MainActor in
                        self.updateStatus(id: id, .downloading(progress: frac))
                    }
                }
                tempFiles.append(outputURL)
            }

            switch format.kind {
            case .video:
                updateStatus(id: id, .processing(stage: "Đang lưu vào Ảnh..."))
                try await MediaProcessor.shared.saveVideoToPhotos(at: outputURL)
                updateStatus(id: id, .completed(summary: "Đã lưu video vào Ảnh"))
            case .image:
                updateStatus(id: id, .processing(stage: "Đang lưu vào Ảnh..."))
                try await MediaProcessor.shared.saveImageToPhotos(at: outputURL)
                updateStatus(id: id, .completed(summary: "Đã lưu ảnh vào Ảnh"))
            case .audio:
                updateStatus(id: id, .processing(stage: "Đang lưu vào Tệp..."))
                let finalExt = format.isHLS ? "m4a" : format.fileExtension
                let savedURL = try MediaProcessor.shared.saveAudioToFiles(
                    at: outputURL,
                    title: info.title,
                    fileExtension: finalExt
                )
                setSavedAudio(id: id, url: savedURL)
                updateStatus(id: id, .completed(summary: "Đã lưu audio vào Tệp/Albino Audio"))
            }
        } catch {
            updateStatus(id: id, .failed(message: error.localizedDescription))
        }
    }

    private func downloadFile(
        from url: URL,
        headers: [String: String],
        suggestedExt: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue(ExtractorHTTP.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        if let cookie = await CookieStore.shared.cookieHeader(for: url) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let delegate = ProgressDownloadDelegate(onProgress: onProgress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (tempLocation, response) = try await session.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ExtractorError.network("Lỗi tải xuống HTTP \(http.statusCode).")
        }

        let ext = suggestedExt.isEmpty ? (url.pathExtension.isEmpty ? "bin" : url.pathExtension) : suggestedExt
        let destination = MediaProcessor.tempDirectory.appendingPathComponent("dl_\(UUID().uuidString).\(ext)")
        try FileManager.default.moveItem(at: tempLocation, to: destination)
        return destination
    }
}

private final class ProgressDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        onProgress(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        onProgress(1.0)
    }
}
