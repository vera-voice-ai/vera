import AppKit
import WebKit

/// Frames of an animation drawn by a page: it answers `frame(i)` with a JPEG (base64), one file per frame. The studio's
/// «Линия» (`vera-mac/hands/anim.py`) is made this way — macOS' own WebKit, no window, no network (the page's own policy).
enum WebFrames {
    private final class Loader: NSObject, WKNavigationDelegate {
        var loaded = false, failure: String?
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded = true }
        func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { failure = e.localizedDescription }
        func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { failure = e.localizedDescription }
        func webViewWebContentProcessDidTerminate(_ w: WKWebView) { failure = "WebKit остановился" }
    }

    static func run(page: URL, to dir: URL, count: Int) -> Int32 {
        MainActor.assumeIsolated {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let loader = Loader(), web = WKWebView(frame: CGRect(x: 0, y: 0, width: 540, height: 960))
            web.navigationDelegate = loader
            web.loadFileURL(page, allowingReadAccessTo: page)
            var code: Int32?
            func fail(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)); code = 1 }
            Task { @MainActor in
                while !loader.loaded, loader.failure == nil { try? await Task.sleep(for: .milliseconds(20)) }
                do {
                    for i in 0..<count {
                        if let f = loader.failure { return fail(f) }
                        let r = try await web.callAsyncJavaScript("return await frame(i)", arguments: ["i": i], in: nil, contentWorld: .page)
                        guard let s = r as? String, let jpeg = Data(base64Encoded: s) else { return fail("кадр \(i) пустой") }
                        try jpeg.write(to: dir.appending(path: String(format: "%05d.jpg", i)))
                    }
                    code = 0
                } catch {
                    let js = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
                    fail(js ?? error.localizedDescription)
                }
            }
            while code == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return code!
        }
    }
}
