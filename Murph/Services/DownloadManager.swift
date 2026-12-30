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

            AppLogger.info("Queue", "Xử lý URL: \(taskItem.sourceURL.absoluteString)")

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
                AppLogger.ok("Queue", "Trích xuất xong: '\(info.title)' (\(info.formats.count) stream, \(info.images.count) ảnh)")
                if info.isGalleryOnly {
                    galleryImages = info.images
                    chosenFormat = nil
                } else {
                    chosenFormat = info.preferredQuickFormat(preferH264: settings.preferH264Compatible)
                }
            }

            // Sequential low-RAM gallery download (gallery-dl engine)
            if !galleryImages.isEmpty {
                let result = await GalleryEngine.shared.downloadGallery(
                    images: galleryImages,
                    downloadFile: { url, headers, ext, progress in
                        try await self.downloadFile(from: url, headers: headers, suggestedExt: ext, onProgress: progress)
                    },
                    onProgress: { progress, label in
                        Task { @MainActor in
                            self.updateStatus(id: id, .processing(stage: "\(label) (\(Int((progress * 100).rounded()))%)"))
                        }
                    }
                )
                if result.savedCount == 0 {
                    throw ExtractorError.noMediaFound
                }
                if result.failedCount > 0 {
                    updateStatus(id: id, .completed(summary: "Đã lưu \(result.savedCount) ảnh (bỏ qua \(result.failedCount) ảnh lỗi)"))
                } else {
                    updateStatus(id: id, .completed(summary: "Đã lưu \(result.savedCount) ảnh vào Ảnh"))
                }
                return
            }

            guard let format = chosenFormat else {
                throw ExtractorError.noMediaFound
            }

            var outputURL: URL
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
                        self.updateStatus(id: id, .downloading(progress: frac * 0.70))
                    }
                }
                tempFiles.append(videoFile)

                let audioExt = format.fileExtension.lowercased() == "webm" ? "webm" : "m4a"
                let audioFile = try await downloadFile(from: audioURL, headers: format.headers, suggestedExt: audioExt) { frac in
                    Task { @MainActor in
                        self.updateStatus(id: id, .downloading(progress: 0.70 + frac * 0.25))
                    }
                }
                tempFiles.append(audioFile)

                if format.isNativeAppleCodec && audioExt == "m4a" {
                    updateStatus(id: id, .processing(stage: "Đang ghép video & âm thanh (AVFoundation)..."))
                    if let avMuxed = try? await MediaProcessor.shared.muxVideoAndAudio(videoURL: videoFile, audioURL: audioFile) {
                        outputURL = avMuxed
                    } else {
                        updateStatus(id: id, .processing(stage: "Đang ghép bằng FFmpeg (-threads \(settings.ffmpegThreads))..."))
                        outputURL = try await FFmpegEngine.shared.muxVideoAndAudio(
                            videoURL: videoFile,
                            audioURL: audioFile,
                            forceCompatibleMP4: settings.transcodeToPhotosMP4
                        )
                    }
                } else {
                    updateStatus(id: id, .processing(stage: "Đang ghép/chuyển bằng FFmpeg (-threads \(settings.ffmpegThreads))..."))
                    outputURL = try await FFmpegEngine.shared.muxVideoAndAudio(
                        videoURL: videoFile,
                        audioURL: audioFile,
                        forceCompatibleMP4: settings.transcodeToPhotosMP4
                    )
                }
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
                if !format.isNativeAppleCodec && settings.transcodeToPhotosMP4 {
                    updateStatus(id: id, .processing(stage: "Đang chuyển sang MP4 (VideoToolbox)..."))
                    let converted = try await FFmpegEngine.shared.transcodeVideoToMP4(inputURL: outputURL)
                    tempFiles.append(converted)
                    outputURL = converted
                }
                updateStatus(id: id, .processing(stage: "Đang lưu vào Ảnh..."))
                try await MediaProcessor.shared.saveVideoToPhotos(at: outputURL)
                updateStatus(id: id, .completed(summary: "Đã lưu video vào Ảnh"))

            case .image:
                updateStatus(id: id, .processing(stage: "Đang lưu vào Ảnh..."))
                try await MediaProcessor.shared.saveImageToPhotos(at: outputURL)
                updateStatus(id: id, .completed(summary: "Đã lưu ảnh vào Ảnh"))

            case .audio:
                var coverTempURL: URL?
                if let thumbURL = info.thumbnailURL {
                    coverTempURL = try? await downloadFile(from: thumbURL, headers: format.headers, suggestedExt: "jpg") { _ in }
                    if let coverTempURL {
                        tempFiles.append(coverTempURL)
                    }
                }
                updateStatus(id: id, .processing(stage: "Đang đóng gói audio & ảnh bìa (FFmpeg)..."))
                let finalExt = format.fileExtension.lowercased() == "mp3" ? "mp3" : "m4a"
                let finalizedURL: URL
                if let ffAudio = try? await FFmpegEngine.shared.finalizeAudio(
                    inputURL: outputURL,
                    coverImageURL: coverTempURL,
                    title: info.title,
                    artist: info.author,
                    targetExtension: finalExt
                ) {
                    tempFiles.append(ffAudio)
                    finalizedURL = ffAudio
                } else {
                    finalizedURL = outputURL
                }

                updateStatus(id: id, .processing(stage: "Đang lưu vào Tệp..."))
                let savedURL = try MediaProcessor.shared.saveAudioToFiles(
                    at: finalizedURL,
                    title: info.title,
                    fileExtension: finalExt
                )
                setSavedAudio(id: id, url: savedURL)
                updateStatus(id: id, .completed(summary: "Đã lưu audio vào Tệp/Murph Audio"))
            }
        } catch {
            AppLogger.error("Queue", "Thất bại '\(taskItem.title)': \(error.localizedDescription)")
            updateStatus(id: id, .failed(message: error.localizedDescription))
        }
    }

    private func downloadFile(
        from url: URL,
        headers: [String: String],
        suggestedExt: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let host = url.host?.lowercased() ?? ""
        let isGoogleVideo = host.contains("googlevideo.com")

        // Attempt 1: normal GET; Attempt 2 (if HTTP 403): retry with Range header & minimal headers.
        for attempt in 1...2 {
            var request = URLRequest(url: url, timeoutInterval: 60)
            request.setValue(ExtractorHTTP.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            // Never leak web cookies onto googlevideo.com CDN URLs (instant HTTP 403 for IOS/ANDROID_VR clients).
            if !isGoogleVideo, let cookie = await CookieStore.shared.cookieHeader(for: url) {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if attempt == 2 {
                request.setValue("bytes=0-", forHTTPHeaderField: "Range")
            }

            let delegate = ProgressDownloadDelegate(onProgress: onProgress)
            let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }

            let (tempLocation, response) = try await session.download(for: request)
            if let http = response as? HTTPURLResponse {
                if !(200..<300).contains(http.statusCode) {
                    AppLogger.warn("HTTP", "Lần \(attempt) tải \(host) trả HTTP \(http.statusCode)")
                    if http.statusCode == 403 && attempt == 1 {
                        continue
                    }
                    throw ExtractorError.network("Lỗi tải xuống HTTP \(http.statusCode).")
                }
            }

            let ext = suggestedExt.isEmpty ? (url.pathExtension.isEmpty ? "bin" : url.pathExtension) : suggestedExt
            let destination = MediaProcessor.tempDirectory.appendingPathComponent("dl_\(UUID().uuidString).\(ext)")
            try FileManager.default.moveItem(at: tempLocation, to: destination)
            return destination
        }

        throw ExtractorError.network("Lỗi tải xuống HTTP 403.")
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
