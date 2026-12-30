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
            // Atmospheric background so Liquid Glass surfaces refract cleanly
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.11, blue: 0.22),
                    Color(red: 0.10, green: 0.18, blue: 0.28),
                    Color(red: 0.05, green: 0.08, blue: 0.14)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            Circle()
                .fill(Color.cyan.opacity(0.22))
                .frame(width: 260, height: 260)
                .blur(radius: 70)
                .offset(x: -110, y: -260)

            Circle()
                .fill(Color.purple.opacity(0.20))
                .frame(width: 240, height: 240)
                .blur(radius: 75)
                .offset(x: 120, y: -140)

            VStack(spacing: 16) {
                headerBar
                inputCard
                queueSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
        .preferredColorScheme(.dark)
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
                Text("Albino")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.white)
                Text("7 nền tảng • No JIT • AVFoundation")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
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
        GlassEffectContainer(spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: detectedPlatform?.symbolName ?? "link")
                        .foregroundStyle(detectedPlatform?.accentColor ?? .white.opacity(0.75))
                        .frame(width: 24)

                    TextField("Dán link YouTube, TikTok, X, RedNote...", text: $inputText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .focused($isInputFocused)
                        .foregroundStyle(.white)
                        .onSubmit { triggerQuickDownload() }

                    if !inputText.isEmpty {
                        Button {
                            inputText = ""
                            inlineError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.white.opacity(0.6))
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
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))

                if let platform = detectedPlatform {
                    HStack(spacing: 6) {
                        Image(systemName: platform.symbolName)
                            .font(.caption)
                        Text("Nhận diện: \(platform.displayName)")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .glassEffect(.regular, in: .capsule)
                }

                if let error = inlineError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.95))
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
                    .tint(.cyan)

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
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
        }
    }

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Hàng đợi")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.9))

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
                        .foregroundStyle(.white.opacity(0.45))
                    Text("Chưa có mục tải nào")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Dán link ở trên hoặc dùng Share Sheet từ ứng dụng khác để gửi thẳng vào Albino.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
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
                RoundedRectangle(cornerRadius: 12)
                    .fill((task.platform?.accentColor ?? .gray).opacity(0.25))
                    .frame(width: 48, height: 48)
                Image(systemName: task.platform?.symbolName ?? "arrow.down.doc")
                    .font(.title3)
                    .foregroundStyle(task.platform?.accentColor ?? .white)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(task.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)

                Text(task.status.label)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                    .lineLimit(2)

                if case .downloading(let progress) = task.status {
                    ProgressView(value: progress)
                        .tint(.cyan)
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
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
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
        default: .white.opacity(0.72)
        }
    }
}
