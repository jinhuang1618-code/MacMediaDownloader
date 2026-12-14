import SwiftUI
import WebKit

struct SniffedMediaStream: Identifiable, Hashable {
    let id = UUID()
    let urlString: String
    let sourceTag: String
    let discoveredAt = Date()
}

@MainActor
@Observable
final class WebExtractorModel: NSObject {
    var addressInput: String
    var currentPageURL: String
    var pageTitle: String = ""
    var isLoading: Bool = false
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var sniffedStreams: [SniffedMediaStream] = []
    var statusNotice: String?

    fileprivate weak var webView: WKWebView?
    private var seenStreamURLs: Set<String> = []

    init(initialURL: String) {
        let clean = initialURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = clean.isEmpty ? "https://www.bilibili.com" : clean
        self.addressInput = start
        self.currentPageURL = start
        super.init()
    }

    func loadAddress() {
        let trimmed = addressInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized: String
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            normalized = trimmed
        } else {
            normalized = "https://\(trimmed)"
        }
        guard let url = URL(string: normalized) else { return }
        addressInput = url.absoluteString
        webView?.load(URLRequest(url: url))
    }

    func goBack() {
        webView?.goBack()
    }

    func goForward() {
        webView?.goForward()
    }

    func reload() {
        webView?.reload()
    }

    func clearStreams() {
        sniffedStreams.removeAll()
        seenStreamURLs.removeAll()
    }

    func rescanDOM() {
        webView?.evaluateJavaScript("window.__mmdScanMedia && window.__mmdScanMedia();", completionHandler: nil)
    }

    fileprivate func recordStream(urlString: String, sourceTag: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else { return }
        guard !seenStreamURLs.contains(trimmed) else { return }
        seenStreamURLs.insert(trimmed)
        sniffedStreams.insert(SniffedMediaStream(urlString: trimmed, sourceTag: sourceTag), at: 0)
    }
}

private struct WebViewContainer: NSViewRepresentable {
    let model: WebExtractorModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "mmdMediaSniffer")
        contentController.addUserScript(
            WKUserScript(
                source: Self.snifferScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        config.userContentController = contentController
        config.websiteDataStore = .default()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

        model.webView = webView
        if let url = URL(string: model.currentPageURL) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let model: WebExtractorModel

        init(model: WebExtractorModel) {
            self.model = model
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "mmdMediaSniffer",
                  let dict = message.body as? [String: Any],
                  let urlString = dict["url"] as? String else {
                return
            }
            let tag = (dict["tag"] as? String) ?? "Stream"
            Task { @MainActor in
                model.recordStream(urlString: urlString, sourceTag: tag)
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                model.isLoading = true
                if let url = webView.url?.absoluteString {
                    model.currentPageURL = url
                    model.addressInput = url
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                model.isLoading = false
                model.canGoBack = webView.canGoBack
                model.canGoForward = webView.canGoForward
                model.pageTitle = webView.title ?? ""
                if let url = webView.url?.absoluteString {
                    model.currentPageURL = url
                    model.addressInput = url
                }
                model.rescanDOM()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                model.isLoading = false
                model.canGoBack = webView.canGoBack
                model.canGoForward = webView.canGoForward
            }
        }
    }

    private static let snifferScript = """
    (function() {
        const mediaRegex = /\\.(m3u8|mpd|mp4|m4v|mov|flv)(\\?|$|#)/i;
        function report(url, tag) {
            try {
                if (!url || typeof url !== 'string') return;
                const resolved = new URL(url, window.location.href).href;
                if (resolved.startsWith('blob:')) return;
                if (mediaRegex.test(resolved) || tag === 'VIDEO') {
                    window.webkit.messageHandlers.mmdMediaSniffer.postMessage({ url: resolved, tag: tag });
                }
            } catch (_) {}
        }

        const origFetch = window.fetch;
        if (origFetch) {
            window.fetch = function(input) {
                try {
                    const url = typeof input === 'string' ? input : (input && input.url);
                    report(url, 'fetch');
                } catch (_) {}
                return origFetch.apply(this, arguments);
            };
        }

        const origOpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function(method, url) {
            try { report(url, 'XHR'); } catch (_) {}
            return origOpen.apply(this, arguments);
        };

        window.__mmdScanMedia = function() {
            document.querySelectorAll('video, source').forEach(el => {
                if (el.currentSrc) report(el.currentSrc, 'VIDEO');
                if (el.src) report(el.src, 'VIDEO');
            });
        };

        document.addEventListener('DOMContentLoaded', () => {
            window.__mmdScanMedia();
            const observer = new MutationObserver(() => window.__mmdScanMedia());
            if (document.body) {
                observer.observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['src'] });
            }
        });
    })();
    """
}

struct WebExtractorView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: DownloaderViewModel
    @State private var extractor: WebExtractorModel

    init(viewModel: DownloaderViewModel, initialURL: String) {
        self.viewModel = viewModel
        _extractor = State(initialValue: WebExtractorModel(initialURL: initialURL))
    }

    var body: some View {
        VStack(spacing: 0) {
            browserToolbar
            Divider()
            HSplitView {
                WebViewContainer(model: extractor)
                    .frame(minWidth: 580, minHeight: 500)

                streamSidebar
                    .frame(minWidth: 260, idealWidth: 300, maxWidth: 360)
            }
            Divider()
            bottomActionBar
        }
        .frame(width: 980, height: 680)
    }

    private var browserToolbar: some View {
        HStack(spacing: 8) {
            Button {
                extractor.goBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!extractor.canGoBack)

            Button {
                extractor.goForward()
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!extractor.canGoForward)

            Button {
                extractor.reload()
            } label: {
                Image(systemName: extractor.isLoading ? "xmark" : "arrow.clockwise")
            }

            TextField("输入网页地址（可在内置浏览器中正常登录）", text: $extractor.addressInput)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    extractor.loadAddress()
                }

            Button("前往") {
                extractor.loadAddress()
            }

            Button("关闭") {
                dismiss()
            }
        }
        .padding(12)
        .background(.bar)
    }

    private var streamSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("嗅探到的媒体流（\(extractor.sniffedStreams.count)）")
                    .font(.headline)
                Spacer()
                Button("扫描") {
                    extractor.rescanDOM()
                }
                .buttonStyle(.borderless)
                .font(.caption)

                Button("清空") {
                    extractor.clearStreams()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            .padding(10)

            Divider()

            if extractor.sniffedStreams.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("在左侧播放视频后，页面加载的 .m3u8 / .mp4 等直链会显示在这里。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                List(extractor.sniffedStreams) { stream in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(stream.sourceTag)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                            Spacer()
                            Button("下载此流") {
                                Task {
                                    let started = await viewModel.syncCookiesAndEnqueue(
                                        targetURL: stream.urlString,
                                        refererURL: extractor.currentPageURL,
                                        initialTitle: extractor.pageTitle.isEmpty ? nil : extractor.pageTitle
                                    )
                                    if started {
                                        dismiss()
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }

                        Text(stream.urlString)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.plain)
            }
        }
    }

    private var bottomActionBar: some View {
        HStack(spacing: 12) {
            Text(extractor.statusNotice ?? "提示：若遇到 B 站 412 或需要登录的视频，请先在上方浏览并登录页面，再点击右侧按钮。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            Button("仅同步 Cookies") {
                Task {
                    let countMsg = await viewModel.syncCookiesOnly()
                    extractor.statusNotice = countMsg
                }
            }

            Button {
                Task {
                    let started = await viewModel.syncCookiesAndEnqueue(
                        targetURL: extractor.currentPageURL,
                        refererURL: extractor.currentPageURL,
                        initialTitle: extractor.pageTitle.isEmpty ? nil : extractor.pageTitle
                    )
                    if started {
                        dismiss()
                    }
                }
            } label: {
                Label("带当前页面 Cookies 下载此页", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .background(.bar)
    }
}
