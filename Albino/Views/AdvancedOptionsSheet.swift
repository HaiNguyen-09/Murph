import SwiftUI

struct AdvancedOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss

    let sourceURL: URL
    let onSelect: (MediaInfo, MediaFormat?, Bool) -> Void

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var mediaInfo: MediaInfo?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text("Đang phân tích định dạng...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = errorMessage {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button("Thử lại") {
                            Task { await loadInfo() }
                        }
                        .buttonStyle(.glassProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let info = mediaInfo {
                    List {
                        Section {
                            HStack(spacing: 12) {
                                Image(systemName: info.platform.symbolName)
                                    .font(.title2)
                                    .foregroundStyle(info.platform.accentColor)
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(info.title)
                                        .font(.headline)
                                        .lineLimit(3)
                                    if let author = info.author, !author.isEmpty {
                                        Text("\(info.platform.displayName) • \(author)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text(info.platform.displayName)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }

                        if !info.images.isEmpty {
                            Section("Ảnh (\(info.images.count))") {
                                Button {
                                    onSelect(info, nil, true)
                                    dismiss()
                                } label: {
                                    Label("Tải toàn bộ \(info.images.count) ảnh vào Ảnh", systemImage: "photo.stack.fill")
                                }
                            }
                        }

                        let videos = info.formats.filter { $0.kind == .video }
                        if !videos.isEmpty {
                            Section("Video (lưu vào Ảnh)") {
                                ForEach(videos) { format in
                                    Button {
                                        onSelect(info, format, false)
                                        dismiss()
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(format.label)
                                                    .foregroundStyle(.primary)
                                                if format.needsMuxing {
                                                    Text("DASH • Tự ghép audio (AVFoundation)")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                } else if format.isHLS {
                                                    Text("HLS • Xuất sang MP4")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            Spacer()
                                            Text(format.fileExtension.uppercased())
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }

                        let audios = info.formats.filter { $0.kind == .audio }
                        if !audios.isEmpty {
                            Section("Âm thanh (lưu vào Tệp / Albino Audio)") {
                                ForEach(audios) { format in
                                    Button {
                                        onSelect(info, format, false)
                                        dismiss()
                                    } label: {
                                        HStack {
                                            Text(format.label)
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            Text(format.fileExtension.uppercased())
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Tùy chọn nâng cao")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
            .task {
                await loadInfo()
            }
        }
    }

    private func loadInfo() async {
        isLoading = true
        errorMessage = nil
        do {
            await CookieStore.shared.syncFromWebView()
            let info = try await ExtractorRouter.shared.extract(url: sourceURL)
            mediaInfo = info
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
