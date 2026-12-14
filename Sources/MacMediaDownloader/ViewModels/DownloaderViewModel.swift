import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
@Observable
final class LeftoverPartialPrompt: Identifiable {
    let id = UUID()
    let directory: URL
    let files: [PartialFileEntry]

    var totalSizeText: String {
        PartialFileManager.formattedTotalSize(files)
    }

    init(directory: URL, files: [PartialFileEntry]) {
        self.directory = directory
        self.files = files
    }
}

@MainActor
@Observable
final class ResolutionPickerState: Identifiable {
    let id = UUID()
    let urlString: String
    var isLoading: Bool = true
    var inspection: MediaInspectionResult?
    var errorMessage: String?
    var selectedSubtitle: SubtitleOption

    init(urlString: String, defaultSubtitle: SubtitleOption = .none) {
        self.urlString = urlString
        self.selectedSubtitle = defaultSubtitle
    }
}

@MainActor
@Observable
final class DownloaderViewModel {
    var detectedClipboardURL: String?
    var selectedSubtitle: SubtitleOption = .none
    var outputDirectory: URL?
    var tasks: [DownloadTask] = []
    var binaries: BinaryLocations
    var copiedNotice: String?
    var validationError: String?

    var hasWebCookies: Bool
    var useWebCookies: Bool = true

    var resolutionPickerState: ResolutionPickerState?
    var showMultiLinkSheet: Bool = false
    var multiLinkText: String = ""
    var showWebExtractor: Bool = false
    var webExtractorInitialURL: String = "https://www.bilibili.com"
    var showUpdaterSheet: Bool = false
    var leftoverPartialPrompt: LeftoverPartialPrompt?

    let updater = YtDlpUpdater()
    private let service = YtDlpService()
    private var activeInspectionTask: Task<Void, Never>?
    private var lastCheckedPasteboardChangeCount: Int = NSPasteboard.general.changeCount
    private static let outputDirectoryDefaultsKey = "MacMediaDownloader.outputDirectoryPath"

    init() {
        if let savedPath = UserDefaults.standard.string(forKey: Self.outputDirectoryDefaultsKey) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: savedPath, isDirectory: &isDir), isDir.boolValue {
                self.outputDirectory = URL(fileURLWithPath: savedPath)
            } else {
                self.outputDirectory = nil
            }
        } else {
            self.outputDirectory = nil
        }

        let located = BinaryLocator.locate()
        self.binaries = located
        self.hasWebCookies = WebCookieExporter.hasExportedCookies

        Task {
            await updater.refreshVersion(binaries: located)
        }
        checkClipboardOnLaunch()

        Task {
            try? await Task.sleep(for: .milliseconds(450))
            scanLeftoverPartialFiles()
        }
    }

    var activeDownloadCount: Int {
        tasks.filter { $0.status.isActive }.count
    }

    var bottomStatusText: String {
        if tasks.isEmpty {
            return "没有下载"
        }
        let active = activeDownloadCount
        if active > 0 {
            return "正在下载 \(active) 个任务"
        }
        return "共 \(tasks.count) 个任务"
    }

    func refreshBinaries() {
        binaries = BinaryLocator.locate()
        hasWebCookies = WebCookieExporter.hasExportedCookies
        Task {
            await updater.refreshVersion(binaries: binaries)
        }
    }

    func handleAppDidBecomeActive() {
        let currentCount = NSPasteboard.general.changeCount
        guard currentCount != lastCheckedPasteboardChangeCount else { return }
        lastCheckedPasteboardChangeCount = currentCount
        inspectPasteboardForBanner()
    }

    func dismissClipboardBanner() {
        detectedClipboardURL = nil
    }

    func extractValidClipboardURL() -> String? {
        guard let clip = NSPasteboard.general.string(forType: .string) else { return nil }
        return normalizeWebURL(clip)
    }

    func startDownloadFromStatusBar(urlString: String) {
        lastCheckedPasteboardChangeCount = NSPasteboard.general.changeCount
        detectedClipboardURL = nil
        guard ensureOutputDirectorySelected() != nil else { return }
        presentResolutionPicker(for: urlString)
    }

    func downloadDetectedClipboardURL() {
        guard let url = detectedClipboardURL else { return }
        guard ensureOutputDirectorySelected() != nil else { return }
        detectedClipboardURL = nil
        presentResolutionPicker(for: url)
    }

    func pasteFromCommandV() {
        lastCheckedPasteboardChangeCount = NSPasteboard.general.changeCount
        guard let text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return
        }
        if let normalized = normalizeWebURL(text) {
            validationError = nil
            detectedClipboardURL = nil
            guard ensureOutputDirectorySelected() != nil else { return }
            presentResolutionPicker(for: normalized)
        } else {
            showValidationError("剪贴板中没有识别到有效的视频链接")
        }
    }

    func submitMultiLinks() {
        let urls = extractMultipleURLs(from: multiLinkText)
        guard !urls.isEmpty else {
            showValidationError("未检测到有效链接")
            return
        }
        guard ensureOutputDirectorySelected() != nil else {
            return
        }
        showMultiLinkSheet = false
        multiLinkText = ""
        detectedClipboardURL = nil

        if urls.count == 1, let single = urls.first {
            presentResolutionPicker(for: single)
        } else {
            for url in urls {
                enqueue(urlString: url, format: .bestVideo, subtitle: selectedSubtitle)
            }
        }
    }

    func presentResolutionPicker(for normalizedURL: String) {
        activeInspectionTask?.cancel()
        refreshBinaries()

        let state = ResolutionPickerState(urlString: normalizedURL, defaultSubtitle: selectedSubtitle)
        resolutionPickerState = state

        let cookiesPath = activeCookiesFilePath()
        let currentBinaries = binaries

        activeInspectionTask = Task {
            do {
                let result = try await service.inspectMedia(
                    urlString: normalizedURL,
                    cookiesFilePath: cookiesPath,
                    refererURL: nil,
                    binaries: currentBinaries
                )
                guard !Task.isCancelled else { return }
                state.inspection = result
                state.isLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                state.isLoading = false
                state.errorMessage = error.localizedDescription
            }
        }
    }

    func cancelResolutionPicker() {
        activeInspectionTask?.cancel()
        activeInspectionTask = nil
        resolutionPickerState = nil
    }

    func startInspectedFormat(
        from state: ResolutionPickerState,
        choice: MediaFormatChoice
    ) {
        let selector = choice.hasAudio ? "\(choice.id)/b" : "\(choice.id)+ba/b"
        let label = "\(choice.resolution) · \(choice.ext.uppercased())"
        let started = enqueueCustom(
            urlString: state.urlString,
            formatSelector: selector,
            label: label,
            subtitle: state.selectedSubtitle,
            initialTitle: state.inspection?.title,
            thumbnailURL: state.inspection?.thumbnailURL
        )
        if started {
            resolutionPickerState = nil
        }
    }

    func startPresetDownload(
        from state: ResolutionPickerState,
        format: DownloadFormat
    ) {
        let started = enqueue(
            urlString: state.urlString,
            format: format,
            subtitle: format.isAudioOnly ? .none : state.selectedSubtitle,
            initialTitle: state.inspection?.title,
            thumbnailURL: state.inspection?.thumbnailURL
        )
        if started {
            resolutionPickerState = nil
        }
    }

    @discardableResult
    func enqueueCustom(
        urlString: String,
        formatSelector: String,
        label: String,
        subtitle: SubtitleOption,
        initialTitle: String? = nil,
        thumbnailURL: URL? = nil
    ) -> Bool {
        refreshBinaries()
        guard let normalized = normalizeWebURL(urlString) else {
            showValidationError("无法识别链接格式：\(urlString)")
            return false
        }
        guard let targetDirectory = ensureOutputDirectorySelected() else {
            return false
        }

        validationError = nil
        let task = DownloadTask(
            urlString: normalized,
            format: .bestVideo,
            subtitleOption: subtitle,
            customFormatSelector: formatSelector,
            customFormatLabel: label,
            cookiesFilePath: activeCookiesFilePath(),
            initialTitle: initialTitle,
            thumbnailURL: thumbnailURL
        )
        tasks.insert(task, at: 0)
        service.startDownload(task: task, outputDirectory: targetDirectory, binaries: binaries)
        return true
    }

    @discardableResult
    func enqueue(
        urlString: String,
        format: DownloadFormat? = nil,
        subtitle: SubtitleOption? = nil,
        refererURL: String? = nil,
        initialTitle: String? = nil,
        thumbnailURL: URL? = nil,
        overrideCookiesPath: String? = nil
    ) -> Bool {
        refreshBinaries()
        guard let normalized = normalizeWebURL(urlString) else {
            showValidationError("无法识别链接格式：\(urlString)")
            return false
        }
        guard let targetDirectory = ensureOutputDirectorySelected() else {
            return false
        }

        validationError = nil
        let chosenFormat = format ?? .bestVideo
        let chosenSubtitle = chosenFormat.isAudioOnly ? .none : (subtitle ?? selectedSubtitle)
        let task = DownloadTask(
            urlString: normalized,
            format: chosenFormat,
            subtitleOption: chosenSubtitle,
            cookiesFilePath: overrideCookiesPath ?? activeCookiesFilePath(),
            refererURL: refererURL,
            initialTitle: initialTitle,
            thumbnailURL: thumbnailURL
        )
        tasks.insert(task, at: 0)
        service.startDownload(task: task, outputDirectory: targetDirectory, binaries: binaries)
        return true
    }

    func openWebExtractor(initialURL: String? = nil) {
        let candidate = (initialURL ?? detectedClipboardURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalized = normalizeWebURL(candidate) {
            webExtractorInitialURL = normalized
        } else {
            webExtractorInitialURL = "https://www.bilibili.com"
        }
        showWebExtractor = true
    }

    func syncCookiesOnly() async -> String {
        do {
            let url = try await WebCookieExporter.exportAllCookies()
            hasWebCookies = FileManager.default.fileExists(atPath: url.path)
            useWebCookies = true
            return "已同步内置浏览器 Cookies，可直接返回主界面下载"
        } catch {
            return "同步 Cookies 失败: \(error.localizedDescription)"
        }
    }

    func syncCookiesAndEnqueue(targetURL: String, refererURL: String?, initialTitle: String?) async -> Bool {
        var exportedPath: String?
        if let url = try? await WebCookieExporter.exportAllCookies() {
            hasWebCookies = true
            useWebCookies = true
            exportedPath = url.path
        }
        return enqueue(
            urlString: targetURL,
            format: .bestVideo,
            subtitle: selectedSubtitle,
            refererURL: refererURL,
            initialTitle: initialTitle,
            overrideCookiesPath: exportedPath
        )
    }

    func clearWebCookies() {
        WebCookieExporter.clearExportedCookies()
        hasWebCookies = false
    }

    func startYtDlpUpdate() {
        showUpdaterSheet = true
        Task {
            await updater.update(binaries: binaries)
            binaries = BinaryLocator.locate()
        }
    }

    func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false

        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        self?.handleIncomingDroppedURL(url.absoluteString)
                    }
                }
            } else if provider.canLoadObject(ofClass: String.self) {
                accepted = true
                _ = provider.loadObject(ofClass: String.self) { [weak self] text, _ in
                    guard let text else { return }
                    Task { @MainActor in
                        self?.handleIncomingDroppedURL(text)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] item, _ in
                    let extracted = Self.extractString(from: item)
                    Task { @MainActor in
                        if let extracted {
                            self?.handleIncomingDroppedURL(extracted)
                        } else {
                            self?.showValidationError("无法读取拖入的链接")
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                        || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                accepted = true
                let typeID = provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                    ? UTType.utf8PlainText.identifier
                    : UTType.plainText.identifier
                provider.loadItem(forTypeIdentifier: typeID, options: nil) { [weak self] item, _ in
                    let extracted = Self.extractString(from: item)
                    Task { @MainActor in
                        if let extracted {
                            self?.handleIncomingDroppedURL(extracted)
                        } else {
                            self?.showValidationError("无法读取拖入的文本链接")
                        }
                    }
                }
            }
        }

        return accepted
    }

    func pause(_ task: DownloadTask) {
        guard task.status.isActive else { return }
        service.pauseDownload(task: task)
    }

    func resume(_ task: DownloadTask) {
        guard task.status == .paused else { return }
        guard let targetDirectory = ensureOutputDirectorySelected() else { return }
        refreshBinaries()
        service.resumeDownload(task: task, outputDirectory: targetDirectory, binaries: binaries)
    }

    func cancel(_ task: DownloadTask) {
        let shouldCheckPartials = task.status.isActive || task.status == .paused
        service.cancelDownload(taskID: task.id)
        guard shouldCheckPartials, let dir = outputDirectory else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            promptDeletePartialFilesIfPresent(for: [task], in: dir, contextTitle: "已取消「\(task.title)」")
        }
    }

    func retry(_ task: DownloadTask) {
        guard !task.status.isActive else { return }
        guard let targetDirectory = ensureOutputDirectorySelected() else { return }
        refreshBinaries()
        task.logLines.removeAll()
        service.startDownload(task: task, outputDirectory: targetDirectory, binaries: binaries)
    }

    func remove(_ task: DownloadTask) {
        let wasIncomplete = (task.status != .completed)
        if task.status.isActive || task.status == .paused {
            service.cancelDownload(taskID: task.id)
        }
        tasks.removeAll { $0.id == task.id }

        guard wasIncomplete, let dir = outputDirectory else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            promptDeletePartialFilesIfPresent(for: [task], in: dir, contextTitle: "已移除「\(task.title)」")
        }
    }

    func clearFinished() {
        let removedIncomplete = tasks.filter { task in
            switch task.status {
            case .cancelled, .failed:
                return true
            default:
                return false
            }
        }
        tasks.removeAll { $0.status.isFinished }

        guard !removedIncomplete.isEmpty, let dir = outputDirectory else { return }
        promptDeletePartialFilesIfPresent(for: removedIncomplete, in: dir, contextTitle: "已清除未完成任务")
    }

    var unfinishedTaskCount: Int {
        tasks.filter { $0.status.isActive || $0.status == .paused }.count
    }

    func cancelAllOnQuit(deletePartialFiles: Bool) {
        let unfinished = tasks.filter { $0.status.isActive || $0.status == .paused }
        var partialURLs: [URL] = []
        if deletePartialFiles, let dir = outputDirectory {
            for task in unfinished {
                partialURLs.append(contentsOf: PartialFileManager.findPartialFiles(for: task, in: dir).map(\.url))
            }
        }
        for task in unfinished {
            service.cancelDownload(taskID: task.id)
        }
        if deletePartialFiles && !partialURLs.isEmpty {
            usleep(150_000)
            PartialFileManager.trashOrDeleteFiles(Array(Set(partialURLs)))
        }
    }

    func scanLeftoverPartialFiles() {
        guard let dir = outputDirectory else { return }
        let allPartials = PartialFileManager.scanPartialFiles(in: dir)
        guard !allPartials.isEmpty else { return }

        // Do not flag partial files belonging to tasks currently active/paused in this session.
        let trackedURLs = Set(
            tasks
                .filter { $0.status.isActive || $0.status == .paused }
                .flatMap { PartialFileManager.findPartialFiles(for: $0, in: dir).map(\.url) }
        )
        let leftovers = allPartials.filter { !trackedURLs.contains($0.url) }
        guard !leftovers.isEmpty else { return }

        leftoverPartialPrompt = LeftoverPartialPrompt(directory: dir, files: leftovers)
    }

    func deleteLeftoverPartialFiles() {
        guard let prompt = leftoverPartialPrompt else { return }
        PartialFileManager.trashOrDeleteFiles(prompt.files.map(\.url))
        leftoverPartialPrompt = nil
    }

    func keepLeftoverPartialFiles() {
        leftoverPartialPrompt = nil
    }

    private func promptDeletePartialFilesIfPresent(
        for targetTasks: [DownloadTask],
        in directory: URL,
        contextTitle: String
    ) {
        var found: [PartialFileEntry] = []
        var seenPaths: Set<String> = []
        for task in targetTasks {
            for entry in PartialFileManager.findPartialFiles(for: task, in: directory) {
                if seenPaths.insert(entry.url.path).inserted {
                    found.append(entry)
                }
            }
        }
        guard !found.isEmpty else { return }

        let sizeText = PartialFileManager.formattedTotalSize(found)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "\(contextTitle)，是否删除未下载完成的临时文件？"
        alert.informativeText = "在「\(directory.lastPathComponent)」中找到 \(found.count) 个半截临时文件（共 \(sizeText)）。\n如果以后还想断点续传同一视频，可选择保留。"
        alert.addButton(withTitle: "删除未完成文件")
        alert.addButton(withTitle: "保留文件")

        if alert.runModal() == .alertFirstButtonReturn {
            PartialFileManager.trashOrDeleteFiles(found.map(\.url))
        }
    }

    @discardableResult
    func ensureOutputDirectorySelected() -> URL? {
        if let existing = outputDirectory {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: existing.path, isDirectory: &isDir), isDir.boolValue {
                return existing
            }
        }
        return chooseOutputDirectory()
    }

    @discardableResult
    func chooseOutputDirectory() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = outputDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.prompt = "选择保存目录"
        panel.message = "请选择下载视频的保存文件夹（之后会自动记住此选择，可随时在右下角更改）"

        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url
            UserDefaults.standard.set(url.path, forKey: Self.outputDirectoryDefaultsKey)
            scanLeftoverPartialFiles()
            return url
        }
        return nil
    }

    func revealInFinder(_ task: DownloadTask) {
        if let path = task.outputFilePath, FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else if let dir = outputDirectory {
            NSWorkspace.shared.open(dir)
        }
    }

    func copyBrewInstallFFmpeg() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("brew install ffmpeg", forType: .string)
        copiedNotice = "已复制: brew install ffmpeg"
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copiedNotice == "已复制: brew install ffmpeg" {
                copiedNotice = nil
            }
        }
    }

    private func checkClipboardOnLaunch() {
        inspectPasteboardForBanner()
    }

    private func inspectPasteboardForBanner() {
        guard let clip = NSPasteboard.general.string(forType: .string),
              let normalized = normalizeWebURL(clip) else {
            return
        }
        detectedClipboardURL = normalized
        validationError = nil
    }

    private func handleIncomingDroppedURL(_ raw: String) {
        guard let normalized = normalizeWebURL(raw) else {
            showValidationError("无法识别拖入的链接：\(raw)")
            return
        }
        detectedClipboardURL = nil
        presentResolutionPicker(for: normalized)
    }

    private func extractMultipleURLs(from raw: String) -> [String] {
        let tokens = raw
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var results: [String] = []
        var seen: Set<String> = []
        for token in tokens {
            if let normalized = normalizeWebURL(token), !seen.contains(normalized) {
                seen.insert(normalized)
                results.append(normalized)
            }
        }
        return results
    }

    private func activeCookiesFilePath() -> String? {
        guard useWebCookies && WebCookieExporter.hasExportedCookies else { return nil }
        return WebCookieExporter.cookiesFileURL.path
    }

    private func showValidationError(_ message: String) {
        validationError = message
        Task {
            try? await Task.sleep(for: .seconds(5))
            if validationError == message {
                validationError = nil
            }
        }
    }

    private func normalizeWebURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: String
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            candidate = trimmed
        } else if !trimmed.contains(where: \.isWhitespace),
                  let hostPart = trimmed.split(separator: "/", maxSplits: 1).first,
                  hostPart.contains(".") {
            candidate = "https://\(trimmed)"
        } else if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
                  let match = detector.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                  let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https") {
            return url.absoluteString
        } else {
            return nil
        }

        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url.absoluteString
    }

    private nonisolated static func extractString(from item: NSSecureCoding?) -> String? {
        if let url = item as? URL {
            return url.absoluteString
        }
        if let text = item as? String {
            return text
        }
        if let data = item as? Data {
            if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any] {
                for element in plist {
                    if let str = element as? String, !str.isEmpty {
                        return str
                    }
                }
            }
            return String(data: data, encoding: .utf8)
        }
        return nil
    }
}
