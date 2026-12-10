import WebKit

/// Letzter Fehler der Einblendung, für den Heartbeat.
enum ReLiveOverlayStatus {
    nonisolated(unsafe) static var lastError: String?
}

// REELIVE: hält die Einblendung am Leben.
// Stürzt der Web-Inhalt ab oder schlägt das Laden fehl, wird begrenzt neu geladen.
final class ReLiveBrowserGuard: NSObject, WKNavigationDelegate {
    private var failures = 0
    private let maxRetries = 60
    private(set) var lastError: String?

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        logger.info("browser: Inhalt abgestürzt, lade neu")
        lastError = "abgestürzt"
        ReLiveOverlayStatus.lastError = lastError
        retry(webView, after: 1)
    }

    func webView(_ webView: WKWebView, didFail _: WKNavigation!, withError error: Error) {
        lastError = error.localizedDescription
        ReLiveOverlayStatus.lastError = lastError
        retry(webView, after: 10)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        lastError = error.localizedDescription
        ReLiveOverlayStatus.lastError = lastError
        retry(webView, after: 10)
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) {
        failures = 0
        lastError = nil
        ReLiveOverlayStatus.lastError = nil
    }

    private func retry(_ webView: WKWebView, after seconds: Double) {
        guard failures < maxRetries else {
            return
        }
        failures += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak webView] in
            guard let webView else {
                return
            }
            if webView.url == nil {
                return
            }
            webView.reload()
        }
    }
}
