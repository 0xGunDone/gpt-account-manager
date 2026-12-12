import AppKit
import Testing
import WebKit
@testable import GPTAccountManager

@MainActor
private final class FixtureKeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@MainActor
@Suite(.serialized)
struct ManualAuthenticatorContinueTests {
    @Test(arguments: ["authenticator", "email", "script", "manualClick", "wrongTarget", "cancelled"])
    func continuesOnlyTheInteractiveAuthenticatorForm(mode: String) async throws {
        _ = NSApplication.shared
        let browser = BrowserSession(dataStore: .nonPersistent())
        let view = browser.webView
        let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        let window = FixtureKeyWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.orderOut(nil); window.contentView = nil }
        browser.setVisible(true)

        let title = mode == "email" ? "Check your email" : "Проверьте приложение для аутентификации"
        let action = mode == "wrongTarget" ? "https://example.invalid/" : ""
        let base = URL(string: "https://auth.openai.com/mfa-challenge/fixture")!
        view.loadHTMLString("""
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; form-action 'none'">
            <h1>\(title)</h1>
            <form action="\(action)">
              <label>Код<input name="code" inputmode="numeric" pattern="[0-9]{6}" required></label>
              <button id="primary" disabled>Продолжить</button>
              <button type="button" onclick="window.alternate++">Другой способ</button>
            </form>
            <script>
              window.clicks = 0;
              window.alternate = 0;
              window.trusted = false;
              window.submissions = 0;
              const form = document.querySelector("form");
              form.addEventListener("submit", event => { event.preventDefault(); window.submissions++; });
              form.addEventListener("input", event => {
                if (event.target.value.length !== 6) return;
                window.trusted = event.isTrusted;
                const old = document.querySelector("#primary");
                const next = old.cloneNode(true);
                next.addEventListener("click", () => window.clicks++);
                old.replaceWith(next);
                if (\(mode == "manualClick")) {
                  next.disabled = false;
                  next.click();
                } else {
                  setTimeout(() => { next.disabled = false; }, 130);
                }
              });
            </script>
            """, baseURL: base)
        for _ in 0..<120 where view.isLoading { try await Task.sleep(for: .milliseconds(25)) }
        try #require(!view.isLoading)
        try #require(await attachFocus(view: view, browser: browser, window: window))

        if mode == "script" {
            _ = try await browser.evaluate("""
                (() => {
                  const input = document.querySelector("input");
                  input.value = "123456";
                  input.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText" }));
                  return true;
                })()
                """)
        } else {
            let client = try #require(view as? NSTextInputClient)
            let insertion = NSRange(location: NSNotFound, length: 0)
            client.insertText("12345", replacementRange: insertion)
            for _ in 0..<40 {
                if try await browser.evaluate("document.querySelector('input').value.length") as? Int == 5 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(try await browser.evaluate("document.querySelector('input').value.length") as? Int == 5)
            #expect(try await browser.evaluate("window.clicks") as? Int == 0)
            client.insertText("6", replacementRange: insertion)
        }

        if mode == "cancelled" {
            for _ in 0..<40 {
                if try await browser.evaluate("window.trusted") as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            browser.cancelLoading()
        }
        for _ in 0..<80 {
            if try await browser.evaluate("document.querySelector('input').value.length === 6 && !document.querySelector('#primary').disabled") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(try await browser.evaluate("document.querySelector('input').value.length") as? Int == 6)
        try await Task.sleep(for: .milliseconds(300))
        let expected = mode == "authenticator" || mode == "manualClick" ? 1 : 0
        #expect(try await browser.evaluate("window.trusted") as? Bool == (mode != "script"))
        #expect(try await browser.evaluate("window.clicks") as? Int == expected)
        #expect(try await browser.evaluate("window.submissions") as? Int == expected)
        #expect(try await browser.evaluate("window.alternate") as? Int == 0)
    }

    private func attachFocus(view: WKWebView, browser: BrowserSession, window: NSWindow) async throws -> Bool {
        guard window.makeFirstResponder(view) else { return false }
        _ = try await browser.evaluate("(() => { document.querySelector('input').focus(); return true; })()")
        for _ in 0..<40 {
            if try await browser.evaluate("document.activeElement === document.querySelector('input')") as? Bool == true { return true }
            try await Task.sleep(for: .milliseconds(25))
        }
        return false
    }
}
