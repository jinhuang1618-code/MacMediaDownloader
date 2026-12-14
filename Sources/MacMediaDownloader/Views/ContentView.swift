import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var viewModel: DownloaderViewModel
    @State private var isDropTargeted = false
    @State private var expandedLogTaskIDs: Set<UUID> = []

    var body: some View {
        ZStack {
            FrostedWindowBackground(material: .hudWindow, blendingMode: .behindWindow)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                titleHeaderBar

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)

                if let clipURL = viewModel.detectedClipboardURL {
                    clipboardBanner(url: clipURL)
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                }

                if let error = viewModel.validationError {
                    HStack(spacing: 6) {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }

                mainStageArea

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)

                bottomBar
            }

            // Hidden global Cmd+V paste shortcut so pasting anywhere pops up resolution picker.
            Button("") {
                viewModel.pasteFromCommandV()
            }
            .keyboardShortcut("v", modifiers: .command)
            .frame(width: 0, height: 0)
            .opacity(0)
        }
        .frame(minWidth: 760, minHeight: 500)
        .overlay {
            if isDropTargeted {
                dropOverlay
            }
        }
        .onDrop(of: [.url, .utf8PlainText, .plainText], isTargeted: $isDropTargeted) { providers in
            viewModel.handleDroppedProviders(providers)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.handleAppDidBecomeActive()
        }
        .sheet(item: $viewModel.resolutionPickerState) { state in
            ResolutionPickerSheet(viewModel: viewModel, state: state)
        }
        .sheet(isPresented: $viewModel.showMultiLinkSheet) {
            MultiLinkInputSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showWebExtractor) {
            WebExtractorView(viewModel: viewModel, initialURL: viewModel.webExtractorInitialURL)
        }
        .sheet(isPresented: $viewModel.showUpdaterSheet) {
            updaterSheet
        }
        .sheet(item: $viewModel.leftoverPartialPrompt) { prompt in
            leftoverPartialSheet(prompt)
        }
    }

    private var titleHeaderBar: some View {
        ZStack {
            Text("MediaDownloader")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Spacer()

                statusDotPill(
                    title: "yt-dlp \(viewModel.updater.currentVersion)",
                    available: viewModel.binaries.hasYtDlp,
                    hint: viewModel.binaries.ytDlpPath ?? "未安装"
                )

                statusDotPill(
                    title: "ffmpeg",
                    available: viewModel.binaries.hasFFmpeg,
                    hint: viewModel.binaries.ffmpegPath ?? "未安装"
                )

                if viewModel.hasWebCookies {
                    HStack(spacing: 4) {
                        Toggle("网页Cookies", isOn: $viewModel.useWebCookies)
                            .toggleStyle(.checkbox)
                            .font(.caption2)
                        Button {
                            viewModel.clearWebCookies()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("清除已同步的网页 Cookies")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.06), in: Capsule())
                }
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 38)
    }

    private func clipboardBanner(url: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "link.badge.plus")
                .foregroundStyle(Color.accentColor)
                .font(.subheadline)

            VStack(alignment: .leading, spacing: 1) {
                Text("检测到剪贴板链接")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(url)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button {
                viewModel.downloadDetectedClipboardURL()
            } label: {
                Label("选择清晰度下载", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                viewModel.dismissClipboardBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("忽略此剪贴板链接")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var mainStageArea: some View {
        if viewModel.tasks.isEmpty {
            VStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(.white.opacity(0.07))
                        .frame(width: 84, height: 84)
                        .overlay(
                            RoundedRectangle(cornerRadius: 18)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                        )
                    Image(systemName: "arrow.down")
                        .font(.system(size: 36, weight: .bold))
                        .foregroundStyle(.secondary)
                }

                Text("把视频链接拖到这里，按 ⌘V 粘贴，或点左下角 + 添加")
                    .font(.headline)
                    .foregroundStyle(.primary.opacity(0.85))

                Text("自动检测剪贴板链接；点击下载后选择 720p 及以上分辨率即刻开始")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(viewModel.tasks) { task in
                        FullBleedTaskCard(
                            task: task,
                            isLogExpanded: expandedLogTaskIDs.contains(task.id),
                            onToggleLog: {
                                if expandedLogTaskIDs.contains(task.id) {
                                    expandedLogTaskIDs.remove(task.id)
                                } else {
                                    expandedLogTaskIDs.insert(task.id)
                                }
                            },
                            onPause: { viewModel.pause(task) },
                            onResume: { viewModel.resume(task) },
                            onCancel: { viewModel.cancel(task) },
                            onRetry: { viewModel.retry(task) },
                            onRemove: { viewModel.remove(task) },
                            onReveal: { viewModel.revealInFinder(task) },
                            onOpenWeb: { viewModel.openWebExtractor(initialURL: task.urlString) }
                        )
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.showMultiLinkSheet = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("手动添加链接（支持多条）")

            Button {
                viewModel.openWebExtractor()
            } label: {
                Image(systemName: "safari")
                    .font(.system(size: 14))
            }
            .buttonStyle(.borderless)
            .help("打开内置浏览器（登录或嗅探视频流）")

            Spacer()

            Text(viewModel.bottomStatusText)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                viewModel.startYtDlpUpdate()
            } label: {
                if viewModel.updater.isUpdating {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13))
                }
            }
            .buttonStyle(.borderless)
            .disabled(!viewModel.binaries.hasYtDlp || viewModel.updater.isUpdating)
            .help("应用内更新 yt-dlp")

            Button {
                viewModel.chooseOutputDirectory()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.system(size: 13))
                    Text(viewModel.outputDirectory?.lastPathComponent ?? "选择保存目录")
                        .font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .help(viewModel.outputDirectory.map { "下载目录: \($0.path)" } ?? "尚未选择下载目录（首次下载时会提示选择）")

            Button {
                viewModel.clearFinished()
            } label: {
                Image(systemName: "xmark.circle")
                    .font(.system(size: 13))
            }
            .buttonStyle(.borderless)
            .disabled(!viewModel.tasks.contains(where: { $0.status.isFinished }))
            .help("清除已结束任务")
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
    }

    private var updaterSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("更新 yt-dlp 解析核心")
                    .font(.headline)
                Spacer()
                Text("当前版本: \(viewModel.updater.currentVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let msg = viewModel.updater.lastStatusMessage {
                HStack(spacing: 8) {
                    if viewModel.updater.isUpdating {
                        ProgressView().controlSize(.small)
                    }
                    Text(msg)
                        .font(.subheadline)
                }
            }

            ScrollView {
                Text(viewModel.updater.updateLog.isEmpty ? "等待输出..." : viewModel.updater.updateLog)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 240)
            .padding(8)
            .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

            HStack {
                Spacer()
                Button("重新执行更新") {
                    viewModel.startYtDlpUpdate()
                }
                .disabled(viewModel.updater.isUpdating)

                Button("关闭") {
                    viewModel.showUpdaterSheet = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 560)
        .background(.ultraThinMaterial)
    }

    private func leftoverPartialSheet(_ prompt: LeftoverPartialPrompt) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "doc.badge.clock")
                    .font(.title2)
                    .foregroundStyle(Color.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("检测到上次未下载完成的文件")
                        .font(.headline)
                    Text("在「\(prompt.directory.lastPathComponent)」中发现 \(prompt.files.count) 个半截临时文件（共 \(prompt.totalSizeText)）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(prompt.files) { entry in
                        HStack {
                            Text(entry.fileName)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: 170)
            .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

            HStack {
                Spacer()
                Button("保留（用于断点续传）") {
                    viewModel.keepLeftoverPartialFiles()
                }

                Button("删除未完成文件", role: .destructive) {
                    viewModel.deleteLeftoverPartialFiles()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(18)
        .frame(width: 520)
        .background(.ultraThinMaterial)
    }

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: 14)
            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8]))
            .foregroundStyle(Color.accentColor)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                Label("松开以选择分辨率并下载", systemImage: "plus.circle.fill")
                    .font(.title3.weight(.medium))
            }
            .padding(12)
    }

    private func statusDotPill(title: String, available: Bool, hint: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(available ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.white.opacity(0.06), in: Capsule())
        .help(hint)
    }
}

private struct FullBleedTaskCard: View {
    let task: DownloadTask
    let isLogExpanded: Bool
    let onToggleLog: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onRemove: () -> Void
    let onReveal: () -> Void
    let onOpenWeb: () -> Void

    @State private var isHovered = false
    @State private var pulseActive = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                coverBackgroundLayer
                progressFillLayer
                cardContentLayer
            }
            .frame(height: 86)
            .clipped()

            if isLogExpanded && !task.logLines.isEmpty {
                Divider()
                    .overlay(Color.white.opacity(0.12))
                ScrollView {
                    Text(task.logLines.joined(separator: "\n"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 110)
                .padding(10)
                .background(Color.black.opacity(0.35))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.white.opacity(isHovered ? 0.24 : 0.14), lineWidth: 1)
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var coverBackgroundLayer: some View {
        GeometryReader { geo in
            ZStack {
                if let url = task.thumbnailURL {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                                .blur(radius: 1.8)
                                .opacity(0.65)
                        default:
                            fallbackBackdrop
                        }
                    }
                } else {
                    fallbackBackdrop
                }

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.62),
                        Color.black.opacity(0.45),
                        Color.black.opacity(0.55)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
    }

    private var fallbackBackdrop: some View {
        LinearGradient(
            colors: [
                Color.white.opacity(0.08),
                Color.white.opacity(0.03)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var progressFillLayer: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                if task.status == .downloading {
                    let fillWidth = max(0, min(geo.size.width, geo.size.width * task.progress))
                    ZStack(alignment: .trailing) {
                        LinearGradient(
                            colors: [
                                Color.accentColor.opacity(0.36),
                                Color.white.opacity(0.22)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        Rectangle()
                            .fill(Color.white.opacity(0.55))
                            .frame(width: 1.5)
                    }
                    .frame(width: fillWidth, height: geo.size.height)
                    .animation(.easeOut(duration: 0.2), value: task.progress)
                } else if task.status == .paused {
                    let fillWidth = max(0, min(geo.size.width, geo.size.width * task.progress))
                    ZStack(alignment: .trailing) {
                        Color.orange.opacity(0.24)
                        Rectangle()
                            .fill(Color.orange.opacity(0.55))
                            .frame(width: 1.5)
                    }
                    .frame(width: fillWidth, height: geo.size.height)
                } else if task.status == .preparing || task.status == .postProcessing {
                    Color.white.opacity(pulseActive ? 0.16 : 0.06)
                        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulseActive)
                        .onAppear { pulseActive = true }
                } else if task.status == .completed {
                    LinearGradient(
                        colors: [
                            Color.green.opacity(0.16),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                } else if case .failed = task.status {
                    Color.red.opacity(0.18)
                }
            }
        }
    }

    private var cardContentLayer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Text(task.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.55), radius: 2, x: 0, y: 1)
                    .lineLimit(1)

                Spacer()

                actionButtons
            }

            Spacer(minLength: 8)

            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(task.formatBadgeText)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.16), in: Capsule())

                        if task.subtitleOption != .none {
                            Text(task.subtitleOption.rawValue)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.38), in: Capsule())
                        }

                        if task.cookiesFilePath != nil {
                            Text("网页Cookies")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.32), in: Capsule())
                        }
                    }

                    Text(statusMetricsLine)
                        .font(.caption)
                        .foregroundStyle(statusTextColor)
                        .shadow(color: .black.opacity(0.5), radius: 1, x: 0, y: 1)
                        .lineLimit(1)
                }

                Spacer()

                if task.status == .downloading || (task.status == .paused && task.progress > 0) {
                    Text("\(Int((task.progress * 100).rounded()))%")
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(task.status == .paused ? 0.65 : 0.92))
                        .shadow(color: .black.opacity(0.55), radius: 2, x: 0, y: 1)
                } else if task.status.suggestsWebExtractor {
                    Button {
                        onOpenWeb()
                    } label: {
                        Label("内置浏览器打开", systemImage: "globe")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            if !task.logLines.isEmpty {
                Button {
                    onToggleLog()
                } label: {
                    Image(systemName: isLogExpanded ? "doc.text.fill" : "doc.text")
                }
                .buttonStyle(.borderless)
                .help(isLogExpanded ? "收起日志" : "查看日志")
            }

            if task.status.isActive {
                if task.status == .downloading || task.status == .preparing {
                    Button {
                        onPause()
                    } label: {
                        Image(systemName: "pause.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("暂停下载")
                }

                Button {
                    onCancel()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("取消下载")
            } else if task.status == .paused {
                Button {
                    onResume()
                } label: {
                    Image(systemName: "play.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("继续下载")

                Button {
                    onRemove()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("移除")
            } else {
                if case .completed = task.status {
                    Button {
                        onReveal()
                    } label: {
                        Image(systemName: "folder.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("在访达中显示")
                } else {
                    Button {
                        onRetry()
                    } label: {
                        Image(systemName: "arrow.clockwise.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("重试")
                }

                Button {
                    onRemove()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("移除")
            }
        }
        .foregroundStyle(.white.opacity(isHovered ? 0.95 : 0.72))
    }

    private var statusMetricsLine: String {
        switch task.status {
        case .downloading:
            var parts: [String] = ["正在下载"]
            let sizePair = [task.downloadedSize, task.totalSize].filter { !$0.isEmpty }.joined(separator: " / ")
            if !sizePair.isEmpty { parts.append(sizePair) }
            if !task.speed.isEmpty { parts.append(task.speed) }
            if !task.eta.isEmpty { parts.append("剩余 \(task.eta)") }
            return parts.joined(separator: " · ")
        default:
            return task.status.label
        }
    }

    private var statusTextColor: Color {
        switch task.status {
        case .completed: return Color.green.opacity(0.95)
        case .paused: return Color.orange.opacity(0.95)
        case .failed: return Color.red.opacity(0.95)
        default: return Color.white.opacity(0.84)
        }
    }
}
