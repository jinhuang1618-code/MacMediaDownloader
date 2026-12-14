import SwiftUI

struct ResolutionPickerSheet: View {
    @Bindable var viewModel: DownloaderViewModel
    @Bindable var state: ResolutionPickerState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if state.isLoading {
                loadingHeader
            } else if let inspection = state.inspection {
                mediaPreviewHeader(inspection)
            } else {
                fallbackErrorHeader
            }

            Divider()

            subtitleSelectorBar

            if state.isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取 720p 及以上可选分辨率...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 170)
            } else if let inspection = state.inspection {
                inspectedOptionsList(inspection)
            } else {
                presetFallbackList
            }

            Divider()

            HStack {
                if state.errorMessage != nil {
                    Button {
                        let url = state.urlString
                        viewModel.cancelResolutionPicker()
                        viewModel.openWebExtractor(initialURL: url)
                    } label: {
                        Label("在内置浏览器打开", systemImage: "globe")
                    }
                }

                Spacer()

                Button("取消") {
                    viewModel.cancelResolutionPicker()
                }
                .keyboardShortcut(.escape, modifiers: [])

                if state.isLoading {
                    Button("不等了，直接最高画质下载") {
                        viewModel.startPresetDownload(from: state, format: .bestVideo)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(18)
        .frame(width: 560)
        .background(.ultraThinMaterial)
    }

    private var loadingHeader: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary)
                .frame(width: 112, height: 63)
                .overlay {
                    ProgressView().controlSize(.small)
                }

            VStack(alignment: .leading, spacing: 4) {
                Text("正在解析视频信息")
                    .font(.headline)
                Text(state.urlString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func mediaPreviewHeader(_ inspection: MediaInspectionResult) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ThumbnailView(url: inspection.thumbnailURL, width: 116, height: 65)

            VStack(alignment: .leading, spacing: 5) {
                Text(inspection.title)
                    .font(.headline)
                    .lineLimit(2)

                HStack(spacing: 10) {
                    if !inspection.uploader.isEmpty {
                        Label(inspection.uploader, systemImage: "person")
                    }
                    if !inspection.durationText.isEmpty {
                        Label(inspection.durationText, systemImage: "clock")
                    }
                    if !inspection.subtitleLanguages.isEmpty {
                        Label("\(inspection.subtitleLanguages.count) 种字幕", systemImage: "captions.bubble")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var fallbackErrorHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("未能提前读取分辨率列表")
                .font(.headline)
            Text(state.errorMessage ?? "你可以直接选用下方预设清晰度开始下载，或用内置浏览器打开。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private var subtitleSelectorBar: some View {
        HStack {
            Text("字幕选项")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("字幕选项", selection: $state.selectedSubtitle) {
                ForEach(SubtitleOption.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private func inspectedOptionsList(_ inspection: MediaInspectionResult) -> some View {
        ScrollView {
            VStack(spacing: 6) {
                if inspection.videoFormats.isEmpty {
                    resolutionRow(
                        title: "最高画质 (MP4)",
                        subtitle: "自动混流最佳视频与音频",
                        badge: "自动"
                    ) {
                        viewModel.startPresetDownload(from: state, format: .bestVideo)
                    }
                } else {
                    ForEach(inspection.videoFormats) { choice in
                        resolutionRow(
                            title: choice.displayName,
                            subtitle: choice.note.isEmpty ? choice.resolution : choice.note,
                            badge: choice.height >= 2160 ? "4K" : (choice.height >= 1440 ? "2K" : (choice.height >= 1080 ? "FHD" : "HD"))
                        ) {
                            viewModel.startInspectedFormat(from: state, choice: choice)
                        }
                    }
                }

                Divider()
                    .padding(.vertical, 4)

                resolutionRow(
                    title: "仅音频 (M4A)",
                    subtitle: "提取高质量 M4A 音频",
                    badge: "音频"
                ) {
                    viewModel.startPresetDownload(from: state, format: .audioM4A)
                }

                resolutionRow(
                    title: "仅音频 (MP3)",
                    subtitle: "转码为通用 MP3 音频",
                    badge: "音频"
                ) {
                    viewModel.startPresetDownload(from: state, format: .audioMP3)
                }
            }
            .padding(.vertical, 2)
        }
        .frame(maxHeight: 280)
    }

    private var presetFallbackList: some View {
        VStack(spacing: 6) {
            ForEach(DownloadFormat.allCases) { format in
                resolutionRow(
                    title: format.rawValue,
                    subtitle: format.isAudioOnly ? "仅提取音频轨道" : "按预设限制自动选择最佳流",
                    badge: format.isAudioOnly ? "音频" : "视频"
                ) {
                    viewModel.startPresetDownload(from: state, format: format)
                }
            }
        }
    }

    private func resolutionRow(
        title: String,
        subtitle: String,
        badge: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(badge)
                    .font(.caption2.weight(.bold))
                    .frame(width: 38)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }
}

struct ThumbnailView: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    case .failure:
                        placeholder
                    case .empty:
                        placeholder
                            .overlay {
                                ProgressView().controlSize(.mini)
                            }
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.white.opacity(0.06))
            .overlay {
                Image(systemName: "play.rectangle.fill")
                    .foregroundStyle(.secondary)
            }
    }
}
