import Foundation

@MainActor
@Observable
final class YtDlpUpdater {
    var currentVersion: String = "检测中..."
    var isUpdating: Bool = false
    var updateLog: String = ""
    var lastStatusMessage: String?

    func refreshVersion(binaries: BinaryLocations) async {
        guard let ytDlpPath = binaries.ytDlpPath else {
            currentVersion = "未安装"
            return
        }

        let env = BinaryLocator.buildChildEnvironment(ffmpegPath: binaries.ffmpegPath)
        let version = await Task.detached(priority: .utility) { () -> String in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ytDlpPath)
            process.arguments = ["--version"]
            process.environment = env

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()

            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let text = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return text.isEmpty ? "未知版本" : text
            } catch {
                return "检测失败"
            }
        }.value

        currentVersion = version
    }

    func update(binaries: BinaryLocations) async {
        guard !isUpdating else { return }
        guard let ytDlpPath = binaries.ytDlpPath else {
            lastStatusMessage = "未找到 yt-dlp"
            return
        }

        isUpdating = true
        updateLog = ""
        lastStatusMessage = "正在更新 yt-dlp..."

        let env = BinaryLocator.buildChildEnvironment(ffmpegPath: binaries.ffmpegPath)
        let executable: String
        let args: [String]
        let sendYesConfirmation: Bool

        if binaries.isYtDlpManagedByHomebrew, let brewPath = binaries.brewPath {
            executable = brewPath
            args = ["upgrade", "yt-dlp"]
            sendYesConfirmation = true
        } else if ytDlpPath.hasPrefix(Bundle.main.bundlePath) {
            // Copy bundled yt-dlp into Application Support so `-U` updates without modifying the .app bundle.
            let targetDir = BinaryLocator.userWritableBinDirectory
            let targetBinary = targetDir.appendingPathComponent("yt-dlp")
            do {
                try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: targetBinary.path) {
                    try FileManager.default.removeItem(at: targetBinary)
                }
                try FileManager.default.copyItem(atPath: ytDlpPath, toPath: targetBinary.path)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetBinary.path)
                executable = targetBinary.path
            } catch {
                executable = ytDlpPath
            }
            args = ["-U"]
            sendYesConfirmation = false
        } else {
            executable = ytDlpPath
            args = ["-U"]
            sendYesConfirmation = false
        }

        let exitCode = await runStreamingUpdate(
            executable: executable,
            arguments: args,
            environment: env,
            sendYesConfirmation: sendYesConfirmation
        )

        isUpdating = false
        let updatedBinaries = BinaryLocator.locate()
        await refreshVersion(binaries: updatedBinaries)

        if exitCode == 0 {
            lastStatusMessage = "已更新到最新（\(currentVersion)）"
        } else {
            lastStatusMessage = "更新结束（退出码 \(exitCode)），请查看输出"
        }
    }

    private func runStreamingUpdate(
        executable: String,
        arguments: [String],
        environment: [String: String],
        sendYesConfirmation: Bool
    ) async -> Int32 {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = environment

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            let stdinPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = stdinPipe

            let appendChunk: @Sendable (Data) -> Void = { [weak self] data in
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    guard let self else { return }
                    self.updateLog.append(text)
                    if self.updateLog.count > 12_000 {
                        self.updateLog = String(self.updateLog.suffix(12_000))
                    }
                    if sendYesConfirmation && text.contains("[y/n]") {
                        if let yesData = "y\n".data(using: .utf8) {
                            try? stdinPipe.fileHandleForWriting.write(contentsOf: yesData)
                        }
                    }
                }
            }

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if !data.isEmpty { appendChunk(data) }
            }
            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if !data.isEmpty { appendChunk(data) }
            }

            process.terminationHandler = { proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: proc.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                Task { @MainActor in
                    self.updateLog.append("\n启动失败: \(error.localizedDescription)\n")
                }
                continuation.resume(returning: -1)
            }
        }
    }
}
