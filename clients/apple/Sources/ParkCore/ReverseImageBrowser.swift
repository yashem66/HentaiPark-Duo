import Foundation
import WebKit

struct ReverseBrowserPlan: Sendable {
    struct Conditions: Decodable, Sendable {
        let resultParams: [String: String]?
        let resultSelector, emptySelector, emptyText: String?
    }

    let start, upload: URL
    let proxy: URL?
    let fileField, resultPath, resultQuery: String
    let conditions: Conditions

    init(_ query: ReverseQuery, address: String, proxy: URL?) throws {
        guard let start = URL(string: address), let upload = query.browserUploadUrl().flatMap(URL.init(string:)),
              Self.secure(start), Self.secure(upload), let field = query.browserFileField(),
              let path = query.browserResultPath(), path.hasPrefix("/"), let key = query.browserResultQuery(),
              let json = query.browserConditionsJson(), json.utf8.count <= 32_768 else { throw SiteReadError.malformed }
        let rules = try JSONDecoder().decode(Conditions.self, from: Data(json.utf8))
        let params = rules.resultParams ?? [:]
        guard params.count <= 8, params[key] == nil,
              params.allSatisfy({ !$0.key.isEmpty && $0.key.count <= 128 && $0.value.utf16.count <= 256 }),
              (rules.resultSelector?.utf16.count ?? 0) <= 1024, (rules.emptySelector?.utf16.count ?? 0) <= 1024,
              (rules.emptyText?.utf16.count ?? 0) <= 256 else { throw SiteReadError.malformed }
        self.start = start
        self.upload = upload
        self.proxy = proxy
        fileField = field
        resultPath = path
        resultQuery = key
        conditions = rules
    }

    private static func secure(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil && (url.port ?? 443) == 443
            && url.user == nil && url.password == nil
    }

    // The core checks both endpoints against the source manifest. The upload
    // endpoint grants no general navigation rights on its host.
    func permits(_ url: URL) -> Bool {
        Self.secure(url) && (url.host?.lowercased() == start.host?.lowercased() || url == upload)
    }

    func isResult(_ url: URL) -> Bool {
        permits(url) && url.host == start.host && url.path == resultPath &&
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
                $0.name == resultQuery && $0.value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            } == true
    }

    func applyingParameters(to url: URL) throws -> URL {
        guard isResult(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SiteReadError.malformed
        }
        let params = conditions.resultParams ?? [:]
        var items = parts.queryItems ?? []
        if params.allSatisfy({ key, value in items.filter { $0.name == key }.map(\.value) == [value] }) { return url }
        items.removeAll { params[$0.name] != nil }
        items += params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        parts.queryItems = items
        guard let target = parts.url, isResult(target) else { throw SiteReadError.malformed }
        return target
    }
}

public struct ReverseBrowserPage: Sendable {
    let url: URL
    let html: String
}

/// One visible, ephemeral WebKit session per confirmed image and engine.
@MainActor public final class ReverseImageBrowser: NSObject, WKNavigationDelegate, Identifiable {
    public let view: WKWebView
    private let plan: ReverseBrowserPlan
    private var png: Data?
    private var posted = false
    private var adjusted = false
    private var continuation: CheckedContinuation<ReverseBrowserPage, Error>?
    private var inspection: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var navigation: WKNavigation?

    public init(batch: AppleReverseBatch, png: Data) throws {
        guard let plan = batch.browser, !png.isEmpty, png.count <= 1_800_000 else { throw SiteReadError.malformed }
        self.plan = plan
        self.png = png
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = SiteBrowserNetwork.privateStore(proxy: plan.proxy)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        view = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        view.navigationDelegate = self
    }

    public func result() async throws -> ReverseBrowserPage {
        try Task.checkCancellation()
        guard continuation == nil, png != nil else { throw SiteReadError.malformed }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                continuation = reply
                timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 90_000_000_000) } catch { return }
                    self?.stop(URLError(.timedOut))
                }
                view.load(URLRequest(url: plan.start))
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    public func cancel() { stop(CancellationError()) }

    private func stop(_ error: Error = SiteReadError.malformed) { finish(.failure(error)) }

    private func finish(_ result: Result<ReverseBrowserPage, Error>) {
        let reply = continuation
        continuation = nil
        timeout?.cancel()
        inspection?.cancel()
        png = nil
        view.navigationDelegate = nil
        view.stopLoading()
        reply?.resume(with: result)
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let frame = action.targetFrame, !action.shouldPerformDownload else { decisionHandler(.cancel); return }
        let request = action.request
        if !frame.isMainFrame, request.url?.absoluteString == "about:blank" { decisionHandler(.allow); return }
        guard let url = request.url, plan.permits(url),
              request.httpMethod == "GET" || (frame.isMainFrame && request.httpMethod == "POST" &&
                url == plan.upload && png == nil && !posted && action.sourceFrame.isMainFrame) else {
            decisionHandler(.cancel)
            if frame.isMainFrame { stop() }
            return
        }
        if request.httpMethod == "POST" { posted = true }
        decisionHandler(.allow)
    }

    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let url = response.response.url
        if !response.isForMainFrame, url?.absoluteString == "about:blank" { decisionHandler(.allow); return }
        guard let url, plan.permits(url), let http = response.response as? HTTPURLResponse,
              (200..<400).contains(http.statusCode), response.canShowMIMEType else {
            decisionHandler(.cancel)
            if response.isForMainFrame { stop() }
            return
        }
        decisionHandler(.allow)
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        inspection?.cancel()
        self.navigation = navigation
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard self.navigation === navigation else { return }
        inspection = Task { [weak self] in
            do {
                try await self?.inspect()
            } catch {
                if !Task.isCancelled { self?.stop(error) }
            }
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let navigation, navigation === self.navigation { stop(error) }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let navigation, navigation === self.navigation { stop(error) }
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { stop() }

    private func inspect() async throws {
        var previous: String?
        while !Task.isCancelled, continuation != nil {
            try await Task.sleep(nanoseconds: 500_000_000)
            guard let url = view.url, plan.permits(url) else { throw SiteReadError.malformed }
            if let png, url.host == plan.start.host {
                guard view.window != nil else { continue }
                let ready = try await view.callAsyncJavaScript(
                    "return document.readyState !== 'loading' && !!document.body && location.href === address",
                    arguments: ["address": url.absoluteString], in: nil, contentWorld: .defaultClient)
                try Task.checkCancellation()
                guard ready as? Bool == true, view.url == url, view.window != nil else { continue }
                self.png = nil
                let submitted = try await view.callAsyncJavaScript(Self.uploadForm, arguments: [
                    "address": url.absoluteString, "endpoint": plan.upload.absoluteString,
                    "field": plan.fileField, "encoded": png.base64EncodedString()
                ], in: nil, contentWorld: .defaultClient)
                guard submitted as? Bool == true else { throw SiteReadError.malformed }
                return
            }
            guard posted, plan.isResult(url) else { continue }
            let target = try plan.applyingParameters(to: url)
            if target != url {
                guard !adjusted else { throw SiteReadError.malformed }
                adjusted = true
                // Replacing a still-loading result cancels the old navigation
                // before WebKit reports didStart for the new one.
                navigation = nil
                navigation = view.load(URLRequest(url: target))
                return
            }
            let rules = plan.conditions
            let state = try await view.callAsyncJavaScript(Self.observe, arguments: [
                "selector": rules.resultSelector ?? "", "emptySelector": rules.emptySelector ?? "",
                "emptyText": rules.emptyText ?? "", "address": url.absoluteString
            ], in: nil, contentWorld: .defaultClient) as? String
            try Task.checkCancellation()
            guard let state, !state.isEmpty, state == previous, view.url == url else { previous = state; continue }
            let data = try await view.callAsyncJavaScript("""
                if (location.href !== address) return null;
                const html = document.documentElement.outerHTML;
                return new TextEncoder().encode(html).length <= 4194304 ? html : null;
                """, arguments: ["address": url.absoluteString], in: nil, contentWorld: .defaultClient)
            try Task.checkCancellation()
            guard view.url == url, let html = data as? String, !html.isEmpty else { throw SiteReadError.malformed }
            finish(.success(ReverseBrowserPage(url: url, html: html)))
            return
        }
    }

    private static let uploadForm = """
        if (location.href !== address || !document.body) return false;
        const form = document.createElement('form');
        form.method = 'POST';
        form.enctype = 'multipart/form-data';
        form.action = endpoint;
        const input = document.createElement('input');
        input.type = 'file';
        input.name = field;
        const files = new DataTransfer();
        const bytes = Uint8Array.from(atob(encoded), c => c.charCodeAt(0));
        files.items.add(new File([bytes], 'image.png', {type:'image/png'}));
        input.files = files.files;
        form.append(input);
        document.body.append(form);
        form.submit();
        return true;
        """

    private static let observe = """
        if (location.href !== address || document.readyState === 'loading') return '';
        const count = selector ? document.querySelectorAll(selector).length : document.links.length;
        if (count > 0) return 'matches' + count;
        const empty = emptySelector ? document.querySelector(emptySelector) : document.body;
        return emptyText && empty?.innerText?.includes(emptyText) ? 'empty' : '';
        """
}
