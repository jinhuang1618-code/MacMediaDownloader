import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onConfirmTerminate: (() -> NSApplication.TerminateReply)?
    private var statusBarController: StatusBarController?

    func configureStatusBar(viewModel: DownloaderViewModel) {
        guard statusBarController == nil else { return }
        statusBarController = StatusBarController(viewModel: viewModel) { [weak self] in
            self?.showMainWindow()
        }
    }

    func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        onConfirmTerminate?() ?? .terminateNow
    }
}

@main
struct MacMediaDownloaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var viewModel = DownloaderViewModel()

    var body: some Scene {
        WindowGroup("MediaDownloader") {
            let vm = viewModel
            ContentView(viewModel: vm)
                .onAppear {
                    appDelegate.configureStatusBar(viewModel: vm)
                    appDelegate.onConfirmTerminate = {
                        let unfinishedCount = vm.unfinishedTaskCount
                        guard unfinishedCount > 0 else {
                            return .terminateNow
                        }

                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = "当前还有 \(unfinishedCount) 个未完成的下载任务"
                        alert.informativeText = "退出软件前，是否删除这些尚未下载完成的半截临时文件？（保留可用于下次断点续传）"
                        alert.addButton(withTitle: "退出并保留文件")
                        alert.addButton(withTitle: "退出并删除未完成文件")
                        alert.addButton(withTitle: "取消")

                        switch alert.runModal() {
                        case .alertFirstButtonReturn:
                            vm.cancelAllOnQuit(deletePartialFiles: false)
                            return .terminateNow
                        case .alertSecondButtonReturn:
                            vm.cancelAllOnQuit(deletePartialFiles: true)
                            return .terminateNow
                        default:
                            return .terminateCancel
                        }
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
    }
}
