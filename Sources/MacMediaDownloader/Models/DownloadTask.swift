import Foundation

enum DownloadFormat: String, CaseIterable, Identifiable, Sendable {
    case bestVideo = "最高画质 (MP4)"
    case video4K = "4K (2160p)"
    case video1080p = "1080p 高清"
    case video720p = "720p 高清"
    case audioM4A = "仅音频 (M4A)"
    case audioMP3 = "仅音频 (MP3)"

    var id: String { rawValue }

    var isAudioOnly: Bool {
        self == .audioM4A || self == .audioMP3
    }
}

enum QualitySelection: Identifiable, Hashable, Sendable {
    case preset(DownloadFormat)
    case inspectedVideo(MediaFormatChoice)

    var id: String {
        switch self {
        case .preset(let format):
            return "preset:\(format.id)"
        case .inspectedVideo(let choice):
            return "inspected:\(choice.id)"
        }
    }

    var title: String {
        switch self {
        case .preset(let format):
            return format.rawValue
        case .inspectedVideo(let choice):
            return choice.displayName
        }
    }

    var isAudioOnly: Bool {
        if case .preset(let format) = self {
            return format.isAudioOnly
        }
        return false
    }
}

enum SubtitleOption: String, CaseIterable, Identifiable, Sendable {
    case none = "无字幕"
    case embed = "内嵌字幕 (中/英)"
    case externalSRT = "独立 SRT 字幕"

    var id: String { rawValue }
}

struct MediaFormatChoice: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let ext: String
    let resolution: String
    let note: String
    let fileSizeText: String
    let hasVideo: Bool
    let hasAudio: Bool
    let height: Int
}

struct MediaInspectionResult: Sendable {
    let urlString: String
    let title: String
    let uploader: String
    let durationText: String
    let thumbnailURL: URL?
    let videoFormats: [MediaFormatChoice]
    let audioFormats: [MediaFormatChoice]
    let subtitleLanguages: [String]
}

enum DownloadStatus: Equatable, Sendable {
    case queued
    case preparing
    case downloading
    case paused
    case postProcessing
    case completed
    case cancelled
    case failed(String)

    var label: String {
        switch self {
        case .queued: return "排队中"
        case .preparing: return "解析链接中..."
        case .downloading: return "下载中"
        case .paused: return "已暂停"
        case .postProcessing: return "混流/封装中..."
        case .completed: return "已完成"
        case .cancelled: return "已取消"
        case .failed(let message): return "失败: \(message)"
        }
    }

    var isActive: Bool {
        switch self {
        case .queued, .preparing, .downloading, .postProcessing:
            return true
        case .paused, .completed, .cancelled, .failed:
            return false
        }
    }

    var isFinished: Bool {
        switch self {
        case .completed, .cancelled, .failed:
            return true
        case .queued, .preparing, .downloading, .paused, .postProcessing:
            return false
        }
    }

    var suggestsWebExtractor: Bool {
        if case .failed(let msg) = self {
            let lower = msg.lowercased()
            return lower.contains("412")
                || lower.contains("403")
                || lower.contains("cookie")
                || lower.contains("login")
                || lower.contains("sign in")
                || lower.contains("unsupported url")
        }
        return false
    }
}

@MainActor
@Observable
final class DownloadTask: Identifiable {
    let id = UUID()
    let urlString: String
    let format: DownloadFormat
    let subtitleOption: SubtitleOption
    let customFormatSelector: String?
    let customFormatLabel: String?
    let cookiesFilePath: String?
    let refererURL: String?
    let createdAt = Date()

    var title: String
    var mediaID: String?
    var thumbnailURL: URL?
    var progress: Double = 0.0
    var speed: String = ""
    var eta: String = ""
    var downloadedSize: String = ""
    var totalSize: String = ""
    var status: DownloadStatus = .queued
    var outputFilePath: String?
    var logLines: [String] = []

    var formatBadgeText: String {
        customFormatLabel ?? format.rawValue
    }

    init(
        urlString: String,
        format: DownloadFormat,
        subtitleOption: SubtitleOption = .none,
        customFormatSelector: String? = nil,
        customFormatLabel: String? = nil,
        cookiesFilePath: String? = nil,
        refererURL: String? = nil,
        initialTitle: String? = nil,
        thumbnailURL: URL? = nil
    ) {
        self.urlString = urlString
        self.format = format
        self.subtitleOption = subtitleOption
        self.customFormatSelector = customFormatSelector
        self.customFormatLabel = customFormatLabel
        self.cookiesFilePath = cookiesFilePath
        self.refererURL = refererURL
        self.title = initialTitle ?? urlString
        self.thumbnailURL = thumbnailURL
    }

    func appendLog(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        logLines.append(trimmed)
        if logLines.count > 250 {
            logLines.removeFirst(logLines.count - 250)
        }
    }
}
