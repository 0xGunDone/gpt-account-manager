import AppKit
import SwiftUI
import Testing
import WebKit
@testable import GPTAccountManager

@MainActor
private final class FixturePointerWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@MainActor
@Suite(.serialized)
struct AutomaticMFAFallbackTests {
    private let account = AccountRecord(credential: .init(
        email: "fixture@example.com", password: "fixture", totpSecret: "JBSWY3DPEHPK3PXP"))

    private func fixture(_ html: String) async throws -> BrowserSession {
        _ = NSApplication.shared
        let session = BrowserSession(dataStore: .nonPersistent())
        session.webView.frame = NSRect(x: 0, y: 0, width: 720, height: 500)
        session.webView.navigationDelegate = nil
        session.webView.loadHTMLString(html,
            baseURL: URL(string: "https://auth.openai.com/mfa-challenge/fixture")!)
        for _ in 0..<100 where session.webView.isLoading {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(!session.webView.isLoading)
        return session
    }

    @Test(arguments: [false, true])
    func automaticLoginUsesKeyboardWhenMFAFieldIsMissingFromDOMQueries(delayedContinue: Bool) async throws {
        let session = try await fixture("""
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; form-action 'none'">
        <a id="before" href="#">OpenAI</a>
        <form id="mfa"><input id="code"><button id="primary">Continue</button></form>
        <script>
          if (\(delayedContinue)) {
            const field = document.querySelector('#code');
            const primary = document.querySelector('#primary');
            window.clicks = 0;
            primary.addEventListener('click', () => window.clicks++);
            field.addEventListener('keydown', event => {
              if (event.key === 'Enter') event.preventDefault();
            });
            field.addEventListener('input', () => {
              primary.disabled = true;
              if (field.value.length === 6) setTimeout(() => { primary.disabled = false; }, 400);
            });
          }
          document.querySelector('#mfa').addEventListener('submit', event => {
            event.preventDefault();
            document.body.dataset.submits = String(Number(document.body.dataset.submits || 0) + 1);
            document.body.dataset.code = document.querySelector('#code').value;
          });
          // The real field remains keyboard-focusable while WebKit's DOM lookup misses it.
          const queryAll = document.querySelectorAll.bind(document);
          document.querySelectorAll = selector => selector.startsWith('input') ? [] : queryAll(selector);
        </script>
        """)
        let host = NSHostingView(rootView: BrowserView(session: session))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 500),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { session.cancelLoading(); window.contentView = nil }
        session.setVisible(true)
        host.layoutSubtreeIfNeeded()
        try #require(await session.waitUntilAttached(seconds: 2))
        _ = try await session.evaluate("document.querySelector('#before').focus()")

        let browser = ChatGPTAutomation(sessionManager: WebSessionManager())
        let result = await browser.signIn(account: account, secret: account.totpSecret, in: session,
            initialProof: .init(passwordSubmitted: true, pendingOTPSubmitted: false),
            requireExplicitProof: true, loginTimeoutSeconds: 1, automaticallyWaitForTransitions: true)

        if delayedContinue {
            #expect(try await session.evaluate("window.clicks") as? Int == 1)
        }
        #expect(try await session.evaluate("document.body.dataset.submits || '0'") as? String == "1")
        #expect(try await session.evaluate("/^\\d{6}$/.test(document.body.dataset.code || '')") as? Bool == true)
        guard case .manual(_, let proof) = result else {
            Issue.record("Submitted fixture must await authentication in the same MFA session")
            return
        }
        #expect(proof.pendingOTPSubmitted)
        #expect(!proof.isSufficient)
    }

    @Test func visibleContinueSubmitsTheCodeCommittedOnBlurOnce() async throws {
        let session = try await fixture("""
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; form-action 'none'">
        <form>
          <label>Code<input name="code" inputmode="numeric" autocomplete="one-time-code" required></label>
          <button type="submit">Continue</button>
        </form>
        <script>
          const field = document.querySelector('input');
          let edited = '';
          let committed = '';
          window.presses = 0;
          window.submissions = [];
          field.addEventListener('input', event => {
            if (event instanceof InputEvent && event.inputType === 'insertText') edited = field.value;
          });
          field.addEventListener('blur', () => { committed = edited; });
          document.querySelector('button').addEventListener('pointerdown', () => window.presses++);
          field.form.addEventListener('submit', event => {
            event.preventDefault();
            window.submissions.push(committed);
          });
        </script>
        """)
        let url = try #require(session.webView.url)
        let window = FixturePointerWindow(contentRect: session.webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = session.webView
        defer { session.cancelLoading(); window.orderOut(nil); window.contentView = nil }
        session.setVisible(true)
        window.makeKeyAndOrderFront(nil)
        try #require(window.makeFirstResponder(session.webView))
        let browser = ChatGPTAutomation(sessionManager: WebSessionManager())
        let result = try await browser.submitAuthenticationOTP(value: "123456", in: session, expectedPageURL: url)

        #expect(result == .submitted)
        for _ in 0..<40 {
            if try await session.evaluate("window.submissions.length > 0") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let presses = try await session.evaluate("window.presses") as? Int
        let submissions = try await session.evaluate("window.submissions") as? [String]
        #expect(presses == 1)
        #expect(submissions == ["123456"])
    }

    @Test func cancellingKeyboardMFAAfterInputPreventsDelayedContinue() async throws {
        let session = try await fixture("""
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; form-action 'none'">
        <form><input id="code"><button disabled>Continue</button></form>
        <script>
          window.actions = 0;
          document.querySelector('button').addEventListener('click', () => window.actions++);
          document.querySelector('form').addEventListener('submit', event => {
            event.preventDefault();
            window.actions++;
          });
        </script>
        """)
        let url = try #require(session.webView.url)
        let window = NSWindow(contentRect: session.webView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = session.webView
        defer { window.orderOut(nil); window.contentView = nil }
        session.setVisible(true)
        _ = try await session.evaluate("document.querySelector('#code').focus()")

        let submission = Task { await session.submitMFAUsingKeyboard("123456", expectedPageURL: url) }
        defer { submission.cancel() }
        let filled = "document.querySelector('#code').value === '123456'"
        for _ in 0..<100 {
            if try await session.evaluate(filled) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(try await session.evaluate(filled) as? Bool == true)
        session.cancelLoading()
        _ = try await session.evaluate("document.querySelector('button').disabled = false")
        #expect(await submission.value != .submitted)
        #expect(try await session.evaluate("window.actions") as? Int == 0)
    }

    @Test func automaticLoginWaitsForDelayedMFAFieldWhenBrowserIsNotMounted() async throws {
        let session = try await fixture("""
        <main>Loading</main>
        <script>
          const queryAll = document.querySelectorAll.bind(document);
          document.querySelectorAll = selector => {
            if (selector === "input:not([type='hidden'])" && !window.fieldScheduled) {
              window.fieldScheduled = true;
              setTimeout(() => {
                document.body.innerHTML = '<form><input id="code"><button>Continue</button></form>';
                document.querySelector('form').addEventListener('submit', event => {
                  event.preventDefault();
                  document.body.dataset.submits = String(Number(document.body.dataset.submits || 0) + 1);
                  document.body.dataset.code = document.querySelector('#code').value;
                });
              }, 2300);
            }
            return queryAll(selector);
          };
        </script>
        """)
        defer { session.cancelLoading() }
        #expect(session.webView.window == nil)
        let browser = ChatGPTAutomation(sessionManager: WebSessionManager())
        let login = Task {
            await browser.signIn(account: account, secret: account.totpSecret, in: session,
                initialProof: .init(passwordSubmitted: true, pendingOTPSubmitted: false),
                requireExplicitProof: true, loginTimeoutSeconds: 10, automaticallyWaitForTransitions: true)
        }
        defer { login.cancel() }
        for _ in 0..<120 {
            if try await session.evaluate("document.body.dataset.submits") as? String == "1" { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        login.cancel()
        _ = await login.value

        #expect(try await session.evaluate("document.body.dataset.submits") as? String == "1")
        #expect(try await session.evaluate("/^\\d{6}$/.test(document.body.dataset.code || '')") as? Bool == true)
    }
}
