import AppKit
import Foundation
import Testing
import WebKit
@testable import GPTAccountManager

@MainActor
private final class CurrentSecurityRouteWebView: WKWebView {
    private(set) var requestedURLs: [URL] = []

    static let securityHTML = """
    <html><body>
      <h1>Безопасность и вход</h1>
      <button role="switch" aria-label="Приложение для аутентификации"
              aria-checked="false" style="width:44px;height:24px"></button>
    </body></html>
    """

    override func load(_ request: URLRequest) -> WKNavigation? {
        if let url = request.url { requestedURLs.append(url) }
        return super.loadHTMLString(Self.securityHTML, baseURL: request.url)
    }
}

@MainActor
@Suite(.serialized)
struct CurrentSecurityRouteTests {
    private func fixture(html: String, url: URL) async throws -> (BrowserSession, CurrentSecurityRouteWebView) {
        _ = NSApplication.shared
        let session = BrowserSession(dataStore: .nonPersistent()) { configuration in
            CurrentSecurityRouteWebView(
                frame: NSRect(x: 0, y: 0, width: 800, height: 600),
                configuration: configuration)
        }
        let webView = try #require(session.webView as? CurrentSecurityRouteWebView)
        webView.navigationDelegate = nil
        webView.loadHTMLString(html, baseURL: url)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while webView.isLoading, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(!webView.isLoading && webView.url == url)
        return (session, webView)
    }

    @Test func openingSecurityFromHomeRequestsTheCurrentDirectRoute() async throws {
        let (session, webView) = try await fixture(
            html: "<html><body><p>Home</p></body></html>",
            url: URL(string: "https://chatgpt.com/")!)
        let automation = ChatGPTAutomation(sessionManager: WebSessionManager())

        let opened = await automation.openSecuritySettings(in: session, seconds: 3)

        #expect(opened)
        #expect(webView.requestedURLs == [URL(string: "https://chatgpt.com/settings/security")!])
    }

    @Test(arguments: [
        "https://chatgpt.com/settings/security?action=disable&factor=totp&factor_id=fixture",
        "https://chatgpt.com/?action=disable&factor=totp&factor_id=fixture#settings/Security",
    ])
    func anOpenSecurityActionKeepsItsOriginalURL(address: String) async throws {
        let url = try #require(URL(string: address))
        let (session, webView) = try await fixture(html: CurrentSecurityRouteWebView.securityHTML, url: url)
        let automation = ChatGPTAutomation(sessionManager: WebSessionManager())

        let opened = await automation.openSecuritySettings(in: session, seconds: 1)

        #expect(opened)
        #expect(webView.requestedURLs.isEmpty)
        #expect(webView.url == url)
    }

    private func actionsMenuFixture(authenticatorCount: Int = 1, ownsMenu: Bool = true) async throws -> (BrowserSession, CurrentSecurityRouteWebView) {
        let rows = (0..<authenticatorCount).map { index in
            """
            <div>
              <span>Приложение для аутентификации</span>
              <p>Используйте одноразовые коды из приложения для аутентификации.</p>
              <span>Включено</span>
              <button id="auth-\(index)" aria-haspopup="menu" aria-expanded="false"
                      \(ownsMenu ? "aria-controls=\"menu-\(index)\"" : "") aria-label="Действия с приложением для аутентификации"
                      onpointerdown="event.preventDefault();this.setAttribute('aria-expanded', 'true');
                        setTimeout(() => { document.querySelector('main').setAttribute('aria-hidden', 'true');
                          document.getElementById('menu-\(index)').hidden = false; }, 120)">…</button>
            </div>
            """
        }.joined()
        let menus = (0..<authenticatorCount).map { index in
            """
            <div role="menu" id="menu-\(index)" \(ownsMenu ? "aria-labelledby=\"auth-\(index)\"" : "") hidden>
              <button id="remove-\(index)" role="menuitem">Удалить приложение для аутентификации</button>
            </div>
            """
        }.joined()
        return try await fixture(html: """
        <html><body>
          <main>
            <h1>Безопасность и вход</h1>
            <button id="passkey">Добавить ключ доступа</button>
            <button id="password" aria-haspopup="menu" aria-label="Действия с паролем">…</button>
            <h2>Многофакторная аутентификация (МФА)</h2>
            \(rows)
            <button id="sms" aria-haspopup="menu" aria-label="Действия с текстовыми сообщениями">…</button>
            <button id="lockdown" role="switch" aria-checked="false">Режим блокировки</button>
          </main>
          <div role="menu" aria-labelledby="sms">
            <button id="foreign-removal" role="menuitem">Удалить приложение для аутентификации</button>
          </div>
          \(menus)
          <script>
            window.clicks = [];
            document.addEventListener("click", event => window.clicks.push(event.target.id), true);
          </script>
        </body></html>
        """, url: URL(string: "https://chatgpt.com/settings/security")!)
    }

    @Test func securityWithAuthenticatorActionsIsReadyWithoutClickingAnything() async throws {
        let (session, webView) = try await actionsMenuFixture()
        let automation = ChatGPTAutomation(sessionManager: WebSessionManager())

        #expect(await automation.openSecuritySettings(in: session, seconds: 1))
        #expect(try await automation.authenticatorSwitch(click: false, in: session) == .on)
        #expect(webView.requestedURLs.isEmpty)
        #expect(try await session.evaluate("window.clicks") as? [String] == [])
    }

    @Test func selectsTheAuthenticatorRemovalActionInItsOwnMenu() async throws {
        let (session, _) = try await actionsMenuFixture()
        let automation = ChatGPTAutomation(sessionManager: WebSessionManager())

        #expect(try await automation.authenticatorSwitch(click: true, in: session, expectedState: .on) == .clicked)
        #expect(try await session.evaluate("document.getElementById('menu-0').hidden") as? Bool == false)
        #expect(try await session.evaluate("window.clicks") as? [String] == ["remove-0"])
    }

    @Test func menuWithoutOwnershipDoesNotSelectRemoval() async throws {
        let (session, _) = try await actionsMenuFixture(ownsMenu: false)
        let automation = ChatGPTAutomation(sessionManager: WebSessionManager())

        #expect(try await automation.authenticatorSwitch(click: true, in: session, expectedState: .on) == .ambiguous)
        #expect(try await session.evaluate("window.clicks") as? [String] == [])
    }

    @Test(arguments: [0, 2])
    func foreignOrAmbiguousActionsDoNotTriggerAnyClick(authenticatorCount: Int) async throws {
        let (session, _) = try await actionsMenuFixture(authenticatorCount: authenticatorCount)
        let automation = ChatGPTAutomation(sessionManager: WebSessionManager())

        let result = try await automation.authenticatorSwitch(click: true, in: session)

        #expect(result == (authenticatorCount == 0 ? .notFound : .ambiguous))
        #expect(try await session.evaluate("window.clicks") as? [String] == [])
    }
}
