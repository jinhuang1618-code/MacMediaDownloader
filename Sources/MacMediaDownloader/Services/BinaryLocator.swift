import Foundation

struct BinaryLocations: Sendable {
    let ytDlpPath: String?
    let ffmpegPath: String?
    let brewPath: String?

    var hasYtDlp: Bool { ytDlpPath != nil }
    var hasFFmpeg: Bool { ffmpegPath != nil }

    var isYtDlpManagedByHomebrew: Bool {
        guard let ytDlpPath else { return false }
        let resolved = URL(fileURLWithPath: ytDlpPath).resolvingSymlinksInPath().path
        return ytDlpPath.hasPrefix("/opt/homebrew/")
            || ytDlpPath.hasPrefix("/usr/local/bin/") && resolved.contains("/Cellar/")
            || resolved.contains("/Cellar/yt-dlp/")
    }
}

enum BinaryLocator {
    static var userWritableBinDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("MacMediaDownloader", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
    }

    static func locate() -> BinaryLocations {
        BinaryLocations(
            ytDlpPath: findExecutable(named: "yt-dlp"),
            ffmpegPath: findExecutable(named: "ffmpeg"),
            brewPath: findExecutable(named: "brew")
        )
    }

    static func buildChildEnvironment(ffmpegPath: String?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        var pathEntries: [String] = []

        if let ffmpegPath {
            let ffmpegDir = URL(fileURLWithPath: ffmpegPath).deletingLastPathComponent().path
            pathEntries.append(ffmpegDir)
        }
        if let resourcePath = Bundle.main.resourcePath {
            let bundledBin = "\(resourcePath)/bin"
            if !pathEntries.contains(bundledBin) {
                pathEntries.append(bundledBin)
            }
        }
        pathEntries.append(contentsOf: [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin"
        ])

        if let existing = env["PATH"], !existing.isEmpty {
            pathEntries.append(existing)
        }
        env["PATH"] = pathEntries.joined(separator: ":")
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }

    private static func findExecutable(named name: String) -> String? {
        let fileManager = FileManager.default
        var candidates: [String] = []

        let writableCandidate = userWritableBinDirectory.appendingPathComponent(name).path
        candidates.append(writableCandidate)

        if let resourcePath = Bundle.main.resourcePath {
            candidates.append("\(resourcePath)/bin/\(name)")
        }

        let homeDir = fileManager.homeDirectoryForCurrentUser.path
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(homeDir)/.local/bin/\(name)",
            "/usr/bin/\(name)"
        ])

        for path in candidates where fileManager.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }
}
