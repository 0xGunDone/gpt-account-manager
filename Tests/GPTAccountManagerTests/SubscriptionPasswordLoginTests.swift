import AppKit
import Foundation
import Testing
import WebKit
@testable import GPTAccountManager

@MainActor
@Suite(.serialized)
struct SubscriptionPasswordLoginTests {
    @Test(arguments: [false, true])
    func checkFollowsDelayedPasswordChoice(manual: Bool) async throws {
        _ = NSApplication.shared
        let session = BrowserSession(dataStore: .nonPersistent())
        session.webView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        session.webView.navigationDelegate = nil
        session.webView.loadHTMLString("""
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; form-action 'none'">
            <main><p>Code sent to owner@example.com</p>
            <form><input name="code" autocomplete="one-time-code"><button>Continue</button></form></main>
            <template id="password">
              <form onsubmit="event.preventDefault();submissions.push([event.submitter.id, this.elements.secret.value])">
                <input type="email" name="username" value="owner@example.com" readonly>
                <input type="password" name="secret" oninput="setTimeout(()=>document.querySelector('#primary').disabled=false,100)">
                <button id="primary" disabled>Продолжить</button>
                <button id="alternative" type="button" onclick="alternative++">Вход с одноразовым кодом</button>
              </form>
            </template>
            <script>
              window.submissions = []; window.choices = 0; window.alternative = 0;
              function password() {
                choices++;
                history.replaceState({}, '', '/log-in/password');
                document.querySelector('main').replaceChildren(document.querySelector('#password').content.cloneNode(true));
              }
              function showChoice() {
                const button = document.createElement('button');
                button.textContent = 'Продолжить с паролем';
                button.onclick = password;
                document.querySelector('main').append(button);
              }
            </script>
            """, baseURL: URL(string: "https://auth.openai.com/email-verification"))
        for _ in 0..<120 where session.webView.isLoading { try await Task.sleep(for: .milliseconds(25)) }
        try #require(!session.webView.isLoading)
        session.setVisible(true)
        let automation = ChatGPTAutomation(sessionManager: WebSessionManager(accountSessionFactory: { _ in session }))
        let account = AccountRecord(credential: .init(
            email: "owner@example.com", password: "fixture-password", totpSecret: ""))
        let task = Task { await automation.continueCheck(account: account) }
        defer { task.cancel() }
        try await Task.sleep(for: .milliseconds(850))
        _ = try await session.evaluate(manual ? "password()" : "showChoice()")
        for _ in 0..<120 {
            if try await session.evaluate("submissions.length") as? Int == 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(800))
        #expect(try await session.evaluate("choices") as? Int == 1)
        #expect(try await session.evaluate("alternative") as? Int == 0)
        #expect(try await session.evaluate("JSON.stringify(submissions)") as? String ==
                #"[["primary","fixture-password"]]"#)
        #expect(automation.activeSession === session)
        task.cancel()
        _ = await task.value
    }
}
