import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var settings: AppSettings

    @State private var inputText: String = ""
    @State private var showSettings: Bool = false
    @State private var showAdvancedSheet: Bool = false
    @State private var advancedTargetURL: URL?
    @State private var inlineError: String?
    @FocusState private var isInputFocused: Bool

    private var parsedURL: URL? {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    private var detectedPlatform: Platform? {
        parsedURL.flatMap(Platform.detect(from:))
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                headerBar
                inputCard
                queueSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showAdvancedSheet) {
            if let url = advancedTargetURL {
                AdvancedOptionsSheet(sourceURL: url) { info, format, allImages in
                    downloadManager.enqueueCustomDownload(
                        mediaInfo: info,
                        selectedFormat: format,
                        downloadAllImages: allImages
                    )
                    inputText = ""
                }
            }
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Murph")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                Text("7 nền tảng • No JIT • AVFoundation")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Cài đặt")
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: detectedPlatform?.symbolName ?? "link")
                    .foregroundStyle(detectedPlatform?.accentColor ?? .secondary)
                    .frame(width: 24)

                TextField("Dán link YouTube, TikTok, X, RedNote...", text: $inputText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($isInputFocused)
                    .foregroundStyle(.primary)
                    .onSubmit { triggerQuickDownload() }

                if !inputText.isEmpty {
                    Button {
                        inputText = ""
                        inlineError = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    if let str = UIPasteboard.general.string {
                        inputText = str.trimmingCharacters(in: .whitespacesAndNewlines)
                        inlineError = nil
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.body.weight(.semibold))
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Dán link")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if let platform = detectedPlatform {
                HStack(spacing: 6) {
                    Image(systemName: platform.symbolName)
                        .font(.caption)
                    Text("Nhận diện: \(platform.displayName)")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
            }

            if let error = inlineError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 4)
            }

            HStack(spacing: 10) {
                Button {
                    triggerQuickDownload()
                } label: {
                    Label("Tải nhanh", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.glassProminent)

                Button {
                    triggerAdvancedOptions()
                } label: {
                    Label("Tùy chọn", systemImage: "slider.horizontal.3")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.glass)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Hàng đợi")
                    .font(.headline)
                    .foregroundStyle(.primary)

                Spacer()

                if downloadManager.tasks.contains(where: {
                    if case .completed = $0.status { return true }
                    return false
                }) {
                    Button("Dọn đã xong") {
                        downloadManager.clearCompleted()
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.glass)
                }
            }

            if downloadManager.tasks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text("Chưa có mục tải nào")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("Dán link ở trên hoặc dùng Share Sheet từ ứng dụng khác để gửi thẳng vào Murph.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.bottom, 16)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(downloadManager.tasks) { task in
                            DownloadRowView(task: task)
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func triggerQuickDownload() {
        isInputFocused = false
        guard let url = parsedURL else {
            inlineError = "Vui lòng dán một đường dẫn http/https hợp lệ."
            return
        }
        inlineError = nil
        downloadManager.enqueueQuickDownload(url: url)
        inputText = ""
    }

    private func triggerAdvancedOptions() {
        isInputFocused = false
        guard let url = parsedURL else {
            inlineError = "Vui lòng dán một đường dẫn http/https hợp lệ."
            return
        }
        inlineError = nil
        advancedTargetURL = url
        showAdvancedSheet = true
    }
}

private struct DownloadRowView: View {
    @EnvironmentObject private var downloadManager: DownloadManager
    let task: DownloadTaskItem

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill((task.platform?.accentColor ?? .gray).opacity(0.16))
                    .frame(width: 48, height: 48)
                Image(systemName: task.platform?.symbolName ?? "arrow.down.doc")
                    .font(.title3)
                    .foregroundStyle(task.platform?.accentColor ?? .primary)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(task.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Text(task.status.label)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                    .lineLimit(2)

                if case .downloading(let progress) = task.status {
                    ProgressView(value: progress)
                } else if case .extracting = task.status {
                    ProgressView()
                        .scaleEffect(0.75)
                } else if case .processing = task.status {
                    ProgressView()
                        .scaleEffect(0.75)
                }
            }

            Spacer(minLength: 4)

            if case .failed = task.status {
                Button {
                    downloadManager.retry(taskID: task.id)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body)
                }
                .buttonStyle(.glass)
            } else if let audioURL = task.savedAudioFileURL {
                ShareLink(item: audioURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body)
                }
                .buttonStyle(.glass)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contextMenu {
            Button(role: .destructive) {
                downloadManager.remove(taskID: task.id)
            } label: {
                Label("Xóa khỏi danh sách", systemImage: "trash")
            }
        }
    }

    private var statusColor: Color {
        switch task.status {
        case .completed: .green
        case .failed: .red
        default: .secondary
        }
    }
}
