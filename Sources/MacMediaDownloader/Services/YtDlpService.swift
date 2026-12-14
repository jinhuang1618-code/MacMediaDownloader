import Darwin
import Foundation

private final class DataAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

private final class LineStreamBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func appendAndDrainLines(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }

        buffer.append(data)
        var lines: [String] = []
        let newline = UInt8(ascii: "\n")
        let carriageReturn = UInt8(ascii: "\r")

        while let idx = buffer.firstIndex(where: { $0 == newline || $0 == carriageReturn }) {
            let slice = buffer.prefix(upTo: idx)
            if !slice.isEmpty, let line = String(data: slice, encoding: .utf8) {
                lines.append(line)
            }
            buffer.removeSubrange(...idx)
        }
        return lines
    }

    func flushRemaining() -> [String] {
        lock.lock()
        defer { lock.unlock() }

        guard !buffer.isEmpty else { return [] }
        let remaining = String(data: buffer, encoding: .utf8) ?? ""
        buffer.removeAll()
        return remaining.isEmpty ? [] : [remaining]
    }
}

enum MediaInspectionError: LocalizedError {
    case missingYtDlp
    case failed(String)
    case invalidJSON

    var errorDescription: String? {
        switch self {
        case .missingYtDlp:
            return "未找到 yt-dlp，请先安装"
        case .failed(let message):
            return message
        case .invalidJSON:
            return "无法解析媒体信息"
        }
    }
}

@MainActor
final class YtDlpService {
    private var runningProcesses: [UUID: Process] = [:]
    private var cancelledTaskIDs: Set<UUID> = []
    private var pausedTaskIDs: Set<UUID> = []
    private var resumedFromSignalAt: [UUID: Date] = [:]
    private var resumedContext: [UUID: (outputDirectory: URL, binaries: BinaryLocations)] = [:]

    func startDownload(
        task: DownloadTask,
        outputDirectory: URL,
        binaries: BinaryLocations,
        forceResumingProgress: Bool = false
    ) {
        guard let ytDlpPath = binaries.ytDlpPath else {
            task.status = .failed("未找到 yt-dlp，请先运行 brew install yt-dlp")
            return
        }

        if task.format.isAudioOnly && !binaries.hasFFmpeg {
            task.status = .failed("提取音频需要 ffmpeg，请先运行 brew install ffmpeg")
            return
        }

        if task.subtitleOption != .none && !binaries.hasFFmpeg {
            task.status = .failed("内嵌或转换 SRT 字幕需要 ffmpeg")
            return
        }

        let isResuming = forceResumingProgress || (task.status == .paused)
        cancelledTaskIDs.remove(task.id)
        pausedTaskIDs.remove(task.id)
        resumedFromSignalAt.removeValue(forKey: task.id)
        resumedContext.removeValue(forKey: task.id)
        task.status = .preparing
        if !isResuming {
            task.progress = 0
            task.downloadedSize = ""
            task.totalSize = ""
        }
        task.speed = ""
        task.eta = ""
        task.outputFilePath = nil

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ytDlpPath)
        process.arguments = buildDownloadArguments(
            task: task,
            outputDirectory: outputDirectory,
            ffmpegPath: binaries.ffmpegPath
        )
        process.environment = BinaryLocator.buildChildEnvironment(ffmpegPath: binaries.ffmpegPath)

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutBuffer = LineStreamBuffer()
        let stderrBuffer = LineStreamBuffer()

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self, weak task] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let lines = stdoutBuffer.appendAndDrainLines(data)
            Task { @MainActor in
                guard let self, let task else { return }
                for line in lines {
                    self.handleLine(line, for: task, isErrorStream: false)
                }
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self, weak task] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let lines = stderrBuffer.appendAndDrainLines(data)
            Task { @MainActor in
                guard let self, let task else { return }
                for line in lines {
                    self.handleLine(line, for: task, isErrorStream: true)
                }
            }
        }

        process.terminationHandler = { [weak self, weak task] proc in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil

            let tailStdout = stdoutBuffer.flushRemaining()
            let tailStderr = stderrBuffer.flushRemaining()

            Task { @MainActor in
                guard let self, let task else { return }
                self.runningProcesses.removeValue(forKey: task.id)

                for line in tailStdout {
                    self.handleLine(line, for: task, isErrorStream: false)
                }
                for line in tailStderr {
                    self.handleLine(line, for: task, isErrorStream: true)
                }

                let fallbackContext = self.resumedContext.removeValue(forKey: task.id)
                let resumedAt = self.resumedFromSignalAt.removeValue(forKey: task.id)

                if self.pausedTaskIDs.remove(task.id) != nil {
                    task.status = .paused
                    task.speed = ""
                    task.eta = ""
                    return
                }

                if self.cancelledTaskIDs.remove(task.id) != nil {
                    task.status = .cancelled
                    task.speed = ""
                    task.eta = ""
                    return
                }

                if proc.terminationStatus == 0 {
                    task.progress = 1.0
                    task.speed = ""
                    task.eta = ""
                    task.status = .completed
                } else if let resumedAt,
                          let fallbackContext,
                          Date().timeIntervalSince(resumedAt) < 25 {
                    task.appendLog("暂停后连接已失效，自动重新连接并断点续传...")
                    self.startDownload(
                        task: task,
                        outputDirectory: fallbackContext.outputDirectory,
                        binaries: fallbackContext.binaries,
                        forceResumingProgress: true
                    )
                } else if case .failed = task.status {
                    // Preserve detailed error parsed from stderr.
                } else {
                    let lastError = task.logLines.last(where: { $0.contains("ERROR:") })
                        ?? "退出码 \(proc.terminationStatus)"
                    task.status = .failed(lastError.replacingOccurrences(of: "ERROR:", with: "").trimmingCharacters(in: .whitespaces))
                }
            }
        }

        do {
            runningProcesses[task.id] = process
            try process.run()
        } catch {
            runningProcesses.removeValue(forKey: task.id)
            task.status = .failed("无法启动 yt-dlp: \(error.localizedDescription)")
        }
    }

    func pauseDownload(task: DownloadTask) {
        pausedTaskIDs.insert(task.id)
        cancelledTaskIDs.remove(task.id)
        resumedFromSignalAt.removeValue(forKey: task.id)
        resumedContext.removeValue(forKey: task.id)

        guard let process = runningProcesses[task.id], process.isRunning else { return }

        if task.status == .downloading {
            sendSignal(SIGSTOP, toProcessTree: process.processIdentifier)
            task.status = .paused
            task.speed = ""
            task.eta = ""
        } else {
            // Still preparing before transfer started; terminate cleanly and fallback to --continue on resume.
            process.terminate()
        }
    }

    func resumeDownload(
        task: DownloadTask,
        outputDirectory: URL,
        binaries: BinaryLocations
    ) {
        guard task.status == .paused else { return }
        pausedTaskIDs.remove(task.id)

        if let process = runningProcesses[task.id], process.isRunning {
            resumedFromSignalAt[task.id] = Date()
            resumedContext[task.id] = (outputDirectory, binaries)
            task.status = .downloading
            sendSignal(SIGCONT, toProcessTree: process.processIdentifier)
        } else {
            startDownload(task: task, outputDirectory: outputDirectory, binaries: binaries, forceResumingProgress: true)
        }
    }

    func cancelDownload(taskID: UUID) {
        let wasPaused = pausedTaskIDs.remove(taskID) != nil
        resumedFromSignalAt.removeValue(forKey: taskID)
        resumedContext.removeValue(forKey: taskID)
        cancelledTaskIDs.insert(taskID)

        if let process = runningProcesses[taskID], process.isRunning {
            if wasPaused {
                // Stopped processes must receive SIGCONT before SIGTERM can be handled.
                sendSignal(SIGCONT, toProcessTree: process.processIdentifier)
            }
            process.terminate()
        }
    }

    private func sendSignal(_ signal: Int32, toProcessTree rootPID: pid_t) {
        var pidsToSignal: [pid_t] = [rootPID]
        var queue: [pid_t] = [rootPID]

        while !queue.isEmpty {
            let current = queue.removeFirst()
            let byteCount = proc_listchildpids(current, nil, 0)
            guard byteCount > 0 else { continue }
            let count = Int(byteCount) / MemoryLayout<pid_t>.size
            var children = [pid_t](repeating: 0, count: count)
            let actualBytes = children.withUnsafeMutableBufferPointer { buf in
                proc_listchildpids(current, buf.baseAddress, byteCount)
            }
            let actualCount = Int(actualBytes) / MemoryLayout<pid_t>.size
            for idx in 0..<actualCount {
                let child = children[idx]
                if child > 0 && !pidsToSignal.contains(child) {
                    pidsToSignal.append(child)
                    queue.append(child)
                }
            }
        }

        for pid in pidsToSignal {
            Darwin.kill(pid, signal)
        }
    }

    func inspectMedia(
        urlString: String,
        cookiesFilePath: String?,
        refererURL: String?,
        binaries: BinaryLocations
    ) async throws -> MediaInspectionResult {
        guard let ytDlpPath = binaries.ytDlpPath else {
            throw MediaInspectionError.missingYtDlp
        }

        var args = [
            "-J",
            "--no-playlist",
            "--no-colors",
            "--no-warnings"
        ]
        if let cookiesFilePath, FileManager.default.fileExists(atPath: cookiesFilePath) {
            args.append(contentsOf: ["--cookies", cookiesFilePath])
        }
        if let refererURL, !refererURL.isEmpty {
            args.append(contentsOf: ["--referer", refererURL])
        }
        args.append(urlString)

        let env = BinaryLocator.buildChildEnvironment(ffmpegPath: binaries.ffmpegPath)
        let (status, stdoutData, stderrData) = try await runProcessCollectingOutput(
            executablePath: ytDlpPath,
            arguments: args,
            environment: env
        )

        guard status == 0 else {
            let errText = String(data: stderrData, encoding: .utf8)?
                .components(separatedBy: .newlines)
                .last(where: { $0.contains("ERROR:") })?
                .replacingOccurrences(of: "ERROR:", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw MediaInspectionError.failed(errText ?? "解析失败（退出码 \(status)）")
        }

        guard let jsonObject = try JSONSerialization.jsonObject(with: stdoutData) as? [String: Any] else {
            throw MediaInspectionError.invalidJSON
        }

        return parseInspectionJSON(jsonObject, fallbackURL: urlString)
    }

    private func buildDownloadArguments(
        task: DownloadTask,
        outputDirectory: URL,
        ffmpegPath: String?
    ) -> [String] {
        // `--print` implies `--quiet` in yt-dlp, so `--no-quiet --progress` is required to keep progress output enabled.
        var args: [String] = [
            "--continue",
            "--no-quiet",
            "--progress",
            "--newline",
            "--progress-delta", "0.2",
            "--no-playlist",
            "--no-colors",
            "--no-simulate",
            "--print", "before_dl:DL_TITLE:%(title)s",
            "--print", "before_dl:DL_ID:%(id)s",
            "--print", "before_dl:DL_THUMB:%(thumbnail)s",
            "--print", "after_move:DL_FILE:%(filepath)s",
            "--progress-template",
            "download:DL_PROG:%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s|%(progress._total_bytes_estimate_str)s|%(progress._downloaded_bytes_str)s",
            "--progress-template",
            "postprocess:DL_POST:%(progress.status)s",
            "-P", outputDirectory.path,
            "-o", "%(title)s [%(id)s].%(ext)s"
        ]

        if let ffmpegPath {
            let ffmpegDir = URL(fileURLWithPath: ffmpegPath).deletingLastPathComponent().path
            args.append(contentsOf: ["--ffmpeg-location", ffmpegDir])
        }

        if let cookiesPath = task.cookiesFilePath,
           FileManager.default.fileExists(atPath: cookiesPath) {
            args.append(contentsOf: ["--cookies", cookiesPath])
        }

        if let referer = task.refererURL, !referer.isEmpty {
            args.append(contentsOf: ["--referer", referer])
        }

        if let customSelector = task.customFormatSelector, !customSelector.isEmpty {
            args.append(contentsOf: ["-f", customSelector])
            if ffmpegPath != nil && !task.format.isAudioOnly {
                args.append(contentsOf: ["--merge-output-format", "mp4"])
            }
        } else {
            switch task.format {
            case .bestVideo:
                if ffmpegPath != nil {
                    args.append(contentsOf: ["-f", "bv*+ba/b", "--merge-output-format", "mp4"])
                } else {
                    args.append(contentsOf: ["-f", "b[ext=mp4]/b"])
                }
            case .video4K:
                if ffmpegPath != nil {
                    args.append(contentsOf: ["-f", "bv*[height<=2160]+ba/b[height<=2160]/b", "--merge-output-format", "mp4"])
                } else {
                    args.append(contentsOf: ["-f", "b[height<=2160][ext=mp4]/b[height<=2160]/b"])
                }
            case .video1080p:
                if ffmpegPath != nil {
                    args.append(contentsOf: ["-f", "bv*[height<=1080]+ba/b[height<=1080]/b", "--merge-output-format", "mp4"])
                } else {
                    args.append(contentsOf: ["-f", "b[height<=1080][ext=mp4]/b[height<=1080]/b"])
                }
            case .video720p:
                if ffmpegPath != nil {
                    args.append(contentsOf: ["-f", "bv*[height<=720]+ba/b[height<=720]/b", "--merge-output-format", "mp4"])
                } else {
                    args.append(contentsOf: ["-f", "b[height<=720][ext=mp4]/b[height<=720]/b"])
                }
            case .audioM4A:
                args.append(contentsOf: ["-x", "--audio-format", "m4a", "--audio-quality", "0"])
            case .audioMP3:
                args.append(contentsOf: ["-x", "--audio-format", "mp3", "--audio-quality", "0"])
            }
        }

        switch task.subtitleOption {
        case .none:
            break
        case .embed:
            args.append(contentsOf: [
                "--write-subs",
                "--write-auto-subs",
                "--sub-langs", "zh-Hans,zh-CN,zh-Hant,zh.*,en.*",
                "--embed-subs"
            ])
        case .externalSRT:
            args.append(contentsOf: [
                "--write-subs",
                "--write-auto-subs",
                "--sub-langs", "zh-Hans,zh-CN,zh-Hant,zh.*,en.*",
                "--convert-subs", "srt"
            ])
        }

        args.append(task.urlString)
        return args
    }

    private func handleLine(_ rawLine: String, for task: DownloadTask, isErrorStream: Bool) {
        guard !pausedTaskIDs.contains(task.id), !cancelledTaskIDs.contains(task.id) else {
            return
        }
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }

        if line.hasPrefix("DL_TITLE:") {
            let title = String(line.dropFirst("DL_TITLE:".count)).trimmingCharacters(in: .whitespaces)
            if !title.isEmpty {
                task.title = title
            }
            return
        }

        if line.hasPrefix("DL_ID:") {
            let idValue = String(line.dropFirst("DL_ID:".count)).trimmingCharacters(in: .whitespaces)
            if !idValue.isEmpty && idValue != "NA" {
                task.mediaID = idValue
            }
            return
        }

        if line.hasPrefix("DL_THUMB:") {
            let rawThumb = String(line.dropFirst("DL_THUMB:".count)).trimmingCharacters(in: .whitespaces)
            if let thumbURL = Self.normalizeThumbnailURL(rawThumb) {
                task.thumbnailURL = thumbURL
            }
            return
        }

        if line.hasPrefix("DL_FILE:") {
            let path = String(line.dropFirst("DL_FILE:".count)).trimmingCharacters(in: .whitespaces)
            if !path.isEmpty {
                task.outputFilePath = path
            }
            return
        }

        if line.hasPrefix("DL_POST:") {
            task.status = .postProcessing
            task.speed = ""
            task.eta = ""
            return
        }

        if line.hasPrefix("DL_PROG:") {
            parseStructuredProgress(String(line.dropFirst("DL_PROG:".count)), for: task)
            return
        }

        if parseFallbackDownloadProgress(line, for: task) {
            return
        }

        task.appendLog(line)

        if line.contains("[Merger]") || line.contains("[ExtractAudio]") || line.contains("[EmbedSubtitle]") || line.contains("[Fixup") {
            task.status = .postProcessing
            task.speed = ""
            task.eta = ""
        } else if isErrorStream && line.contains("ERROR:") {
            let clean = line.replacingOccurrences(of: "ERROR:", with: "").trimmingCharacters(in: .whitespaces)
            if !clean.isEmpty {
                task.status = .failed(clean)
            }
        }
    }

    private func parseStructuredProgress(_ payload: String, for task: DownloadTask) {
        let parts = payload.components(separatedBy: "|")
        guard parts.count >= 8 else { return }

        let downloadedBytes = Double(parts[0].trimmingCharacters(in: .whitespaces))
        let totalBytes = Double(parts[1].trimmingCharacters(in: .whitespaces))
        let estimatedBytes = Double(parts[2].trimmingCharacters(in: .whitespaces))

        if let downloadedBytes,
           let denominator = (totalBytes ?? estimatedBytes),
           denominator > 0 {
            task.progress = min(max(downloadedBytes / denominator, 0), 1.0)
        } else {
            let percentText = parts[3]
                .replacingOccurrences(of: "%", with: "")
                .replacingOccurrences(of: "~", with: "")
                .trimmingCharacters(in: .whitespaces)
            if let percent = Double(percentText) {
                task.progress = min(max(percent / 100.0, 0), 1.0)
            }
        }

        task.speed = cleanMetric(parts[4])
        task.eta = cleanMetric(parts[5])
        task.totalSize = cleanMetric(parts[6])
        task.downloadedSize = cleanMetric(parts[7])

        if task.status != .postProcessing {
            task.status = .downloading
        }
    }

    private func parseFallbackDownloadProgress(_ line: String, for task: DownloadTask) -> Bool {
        guard line.contains("[download]"), line.contains("%") else { return false }
        let pattern = #"\[download\]\s+(\d+(?:\.\d+)?)%"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line),
              let percent = Double(line[range]) else {
            return false
        }
        task.progress = min(max(percent / 100.0, 0), 1.0)
        if task.status != .postProcessing {
            task.status = .downloading
        }
        return true
    }

    private func cleanMetric(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed == "NA" || trimmed == "N/A" || trimmed == "None" || trimmed == "Unknown" || trimmed == "~NA" {
            return ""
        }
        return trimmed
    }

    private func parseInspectionJSON(_ json: [String: Any], fallbackURL: String) -> MediaInspectionResult {
        let title = (json["title"] as? String) ?? fallbackURL
        let uploader = (json["uploader"] as? String) ?? (json["channel"] as? String) ?? ""
        let thumbnailURL = Self.normalizeThumbnailURL(json["thumbnail"] as? String)
        let durationText: String = {
            if let str = json["duration_string"] as? String, !str.isEmpty {
                return str
            }
            if let seconds = json["duration"] as? Double {
                let total = Int(seconds)
                let h = total / 3600
                let m = (total % 3600) / 60
                let s = total % 60
                return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
            }
            return ""
        }()

        let rawFormats = (json["formats"] as? [[String: Any]]) ?? []
        var allVideoChoices: [MediaFormatChoice] = []
        var audioChoices: [MediaFormatChoice] = []
        var seenVideoKeys: Set<String> = []
        var seenAudioKeys: Set<String> = []

        for fmt in rawFormats.reversed() {
            guard let formatID = fmt["format_id"] as? String else { continue }
            let ext = (fmt["ext"] as? String) ?? ""
            let vcodec = (fmt["vcodec"] as? String) ?? "none"
            let acodec = (fmt["acodec"] as? String) ?? "none"
            let hasVideo = vcodec != "none"
            let hasAudio = acodec != "none"
            guard hasVideo || hasAudio else { continue }

            let height = (fmt["height"] as? Int) ?? 0
            let fps = (fmt["fps"] as? Double).map { Int($0.rounded()) } ?? 0
            let note = (fmt["format_note"] as? String) ?? ""
            let resolution = (fmt["resolution"] as? String) ?? (height > 0 ? "\(height)p" : "audio")
            let filesize = (fmt["filesize"] as? Double) ?? (fmt["filesize_approx"] as? Double)
            let sizeText = filesize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""

            if hasVideo {
                let dedupKey = "\(height)-\(fps)-\(ext)-\(hasAudio)"
                guard !seenVideoKeys.contains(dedupKey) else { continue }
                seenVideoKeys.insert(dedupKey)

                let resLabel = height > 0 ? "\(height)p\(fps > 30 ? "\(fps)" : "")" : resolution
                let audioTag = hasAudio ? "含音频" : "自动混流"
                let display = [resLabel, ext.uppercased(), audioTag, sizeText]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")

                allVideoChoices.append(
                    MediaFormatChoice(
                        id: formatID,
                        displayName: display,
                        ext: ext,
                        resolution: resLabel,
                        note: note,
                        fileSizeText: sizeText,
                        hasVideo: true,
                        hasAudio: hasAudio,
                        height: height
                    )
                )
            } else {
                let abr = (fmt["abr"] as? Double).map { "\(Int($0.rounded()))kbps" } ?? ""
                let dedupKey = "\(ext)-\(abr)"
                guard !seenAudioKeys.contains(dedupKey) else { continue }
                seenAudioKeys.insert(dedupKey)

                let display = ["仅音频", ext.uppercased(), abr, sizeText]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")

                audioChoices.append(
                    MediaFormatChoice(
                        id: formatID,
                        displayName: display,
                        ext: ext,
                        resolution: "audio",
                        note: note,
                        fileSizeText: sizeText,
                        hasVideo: false,
                        hasAudio: true,
                        height: 0
                    )
                )
            }
        }

        // Keep 720p+ only; fall back to highest available only if the video has no 720p+ streams at all.
        let hdChoices = allVideoChoices.filter { $0.height >= 720 }
        let filteredVideos = hdChoices.isEmpty ? Array(allVideoChoices.sorted { $0.height > $1.height }.prefix(1)) : hdChoices
        let videoChoices = filteredVideos.sorted {
            if $0.height != $1.height { return $0.height > $1.height }
            if $0.ext != $1.ext { return $0.ext == "mp4" }
            return $0.displayName < $1.displayName
        }

        var subLangs: Set<String> = []
        if let subs = json["subtitles"] as? [String: Any] {
            subLangs.formUnion(subs.keys)
        }
        if let autoSubs = json["automatic_captions"] as? [String: Any] {
            subLangs.formUnion(autoSubs.keys)
        }

        return MediaInspectionResult(
            urlString: fallbackURL,
            title: title,
            uploader: uploader,
            durationText: durationText,
            thumbnailURL: thumbnailURL,
            videoFormats: videoChoices,
            audioFormats: audioChoices,
            subtitleLanguages: subLangs.sorted()
        )
    }

    private static func normalizeThumbnailURL(_ raw: String?) -> URL? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "NA",
              trimmed != "None" else {
            return nil
        }
        if trimmed.hasPrefix("//") {
            trimmed = "https:\(trimmed)"
        } else if trimmed.hasPrefix("http://") {
            trimmed = "https://" + trimmed.dropFirst("http://".count)
        }
        return URL(string: trimmed)
    }

    private nonisolated func runProcessCollectingOutput(
        executablePath: String,
        arguments: [String],
        environment: [String: String]
    ) async throws -> (Int32, Data, Data) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            process.environment = environment

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let outAccumulator = DataAccumulator()
            let errAccumulator = DataAccumulator()

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                outAccumulator.append(handle.availableData)
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                errAccumulator.append(handle.availableData)
            }

            process.terminationHandler = { proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                outAccumulator.append(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                errAccumulator.append(stderrPipe.fileHandleForReading.readDataToEndOfFile())

                continuation.resume(returning: (proc.terminationStatus, outAccumulator.snapshot(), errAccumulator.snapshot()))
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
