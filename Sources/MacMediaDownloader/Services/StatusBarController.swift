import AppKit
import Foundation

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let viewModel: DownloaderViewModel
    private let onShowMainWindow: () -> Void
    private var statusItem: NSStatusItem?

    private let statusHeaderItem = NSMenuItem(title: "没有下载", action: nil, keyEquivalent: "")
    private let clipboardDownloadItem = NSMenuItem(title: "剪贴板暂无视频链接", action: #selector(handleDownloadClipboard), keyEquivalent: "")
    private var pendingClipboardURL: String?

    init(viewModel: DownloaderViewModel, onShowMainWindow: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onShowMainWindow = onShowMainWindow
        super.init()
        setupStatusItem()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = loadMenuBarIcon()
            button.imagePosition = .imageOnly
            button.toolTip = "MediaDownloader"
        }

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        statusHeaderItem.isEnabled = false
        menu.addItem(statusHeaderItem)
        menu.addItem(.separator())

        let showItem = NSMenuItem(title: "显示主窗口", action: #selector(handleShowMainWindow), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)

        clipboardDownloadItem.target = self
        clipboardDownloadItem.isEnabled = false
        menu.addItem(clipboardDownloadItem)

        let addItem = NSMenuItem(title: "手动添加链接...", action: #selector(handleAddLinks), keyEquivalent: "")
        addItem.target = self
        menu.addItem(addItem)

        let browserItem = NSMenuItem(title: "打开内置浏览器...", action: #selector(handleOpenWebExtractor), keyEquivalent: "")
        browserItem.target = self
        menu.addItem(browserItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 MediaDownloader", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        statusHeaderItem.title = viewModel.bottomStatusText

        if let url = viewModel.extractValidClipboardURL() {
            pendingClipboardURL = url
            let display = shortenedURL(url)
            clipboardDownloadItem.title = "下载剪贴板: \(display)"
            clipboardDownloadItem.isEnabled = true
        } else {
            pendingClipboardURL = nil
            clipboardDownloadItem.title = "剪贴板暂无视频链接"
            clipboardDownloadItem.isEnabled = false
        }
    }

    @objc private func handleShowMainWindow() {
        onShowMainWindow()
    }

    @objc private func handleDownloadClipboard() {
        guard let url = pendingClipboardURL else { return }
        onShowMainWindow()
        viewModel.startDownloadFromStatusBar(urlString: url)
    }

    @objc private func handleAddLinks() {
        onShowMainWindow()
        viewModel.showMultiLinkSheet = true
    }

    @objc private func handleOpenWebExtractor() {
        onShowMainWindow()
        viewModel.openWebExtractor()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }

    private func loadMenuBarIcon() -> NSImage? {
        if let image = Bundle.main.image(forResource: NSImage.Name("StatusBarIcon")) {
            image.size = NSSize(width: 18, height: 18)
            image.isTemplate = true
            return image
        }
        if let fallback = NSImage(systemSymbolName: "bolt.circle.fill", accessibilityDescription: "MediaDownloader") {
            fallback.size = NSSize(width: 18, height: 18)
            fallback.isTemplate = true
            return fallback
        }
        return nil
    }

    private func shortenedURL(_ urlString: String) -> String {
        guard let url = URL(string: urlString), let host = url.host else {
            return String(urlString.prefix(28))
        }
        let path = url.path == "/" ? "" : url.path
        let combined = "\(host)\(path)"
        if combined.count <= 32 {
            return combined
        }
        return String(combined.prefix(29)) + "..."
    }
}
