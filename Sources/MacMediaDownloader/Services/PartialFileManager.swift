import Foundation

struct PartialFileEntry: Identifiable, Hashable, Sendable {
    let url: URL
    let sizeBytes: Int64

    var id: String { url.path }
    var fileName: String { url.lastPathComponent }
}

enum PartialFileManager {
    static func isPartialDownloadFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasSuffix(".part")
            || name.hasSuffix(".ytdl")
            || name.contains(".part-Frag")
            || name.contains(".temp.")
    }

    static func scanPartialFiles(in directory: URL) -> [PartialFileEntry] {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var entries: [PartialFileEntry] = []
        for fileURL in contents where isPartialDownloadFile(fileURL) {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            let size = Int64(values?.fileSize ?? 0)
            entries.append(PartialFileEntry(url: fileURL, sizeBytes: size))
        }
        return entries.sorted { $0.fileName < $1.fileName }
    }

    @MainActor
    static func findPartialFiles(for task: DownloadTask, in directory: URL) -> [PartialFileEntry] {
        let all = scanPartialFiles(in: directory)
        guard !all.isEmpty else { return [] }

        if let mediaID = task.mediaID, !mediaID.isEmpty {
            let idMarker = "[\(mediaID)]"
            let matched = all.filter { $0.fileName.contains(idMarker) }
            if !matched.isEmpty {
                return matched
            }
        }

        // Fallback: match by exact title prefix if mediaID hasn't been emitted yet.
        let cleanTitle = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty && cleanTitle != task.urlString {
            return all.filter { $0.fileName.localizedCaseInsensitiveContains(cleanTitle) }
        }
        return []
    }

    static func trashOrDeleteFiles(_ urls: [URL]) {
        let fm = FileManager.default
        for url in urls where fm.fileExists(atPath: url.path) {
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
            } catch {
                try? fm.removeItem(at: url)
            }
        }
    }

    static func formattedTotalSize(_ entries: [PartialFileEntry]) -> String {
        let total = entries.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}
