import WebKit

@MainActor
final class ManualAuthenticatorContinue: NSObject, WKScriptMessageHandlerWithReply {
    weak var session: BrowserSession?

    private static let handlerName = "manualAuthenticatorContinue"

    func install(in controller: WKUserContentController) {
        let world = WKContentWorld.world(name: "ManualAuthenticatorContinue")
        controller.addScriptMessageHandler(self, contentWorld: world, name: Self.handlerName)
        controller.addUserScript(WKUserScript(
            source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
    }

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard let session, let view = message.webView,
              session.canContinueManualAuthenticator(in: view, from: message.frameInfo)
        else {
            replyHandler(NSNull(), nil)
            return
        }
        replyHandler(session.cancellationGeneration, nil)
    }

    private static let script = #"""
    (() => {
      if (location.origin !== "https://auth.openai.com" ||
          !/^\/mfa-challenge\/[^/]+\/?$/.test(location.pathname)) return;
      const normalize = value => String(value || "").trim().replace(/\s+/g, " ").toLowerCase();
      const visible = element =>
        element.isConnected && element.getClientRects().length > 0 &&
        getComputedStyle(element).visibility === "visible" &&
        !element.closest('[hidden], [inert], [aria-hidden="true"]');
      const headings = ["check your authenticator app", "проверьте приложение для аутентификации"];
      const fieldNames = ["code", "one-time code", "verification code", "код", "одноразовый код"];
      const codePattern = /^[0-9]{6}$/;
      const buttonNames = ["continue", "продолжить"];
      const buttonSelector = 'button, input[type="submit"], [role="button"]';

      const isCodeField = field => {
        if (!(field instanceof HTMLInputElement) || !field.form ||
            !["text", "tel", "number"].includes(field.type) ||
            !visible(field) || field.matches(":disabled, [readonly]")) return false;
        const label = normalize(field.getAttribute("aria-label") ||
          [...field.labels].filter(visible).map(label => label.innerText).join(" "));
        return fieldNames.includes(label) || field.name === "code" || field.id === "code";
      };

      const isAuthenticatorPage = () => {
        const titles = [...document.querySelectorAll('h1,h2,h3,[role="heading"]')].filter(visible);
        return titles.filter(title => headings.includes(normalize(title.innerText))).length === 1;
      };

      const sameOrigin = action => {
        try {
          const url = new URL(action, location.href);
          return url.origin === location.origin && !url.username && !url.password;
        } catch { return false; }
      };

      let pending;
      document.addEventListener("submit", event => {
        if (event.target === pending?.form) pending = undefined;
      }, true);
      document.addEventListener("click", event => {
        const target = event.target instanceof Element && event.target.closest(buttonSelector);
        if (target && (target.form || target.closest("form")) === pending?.form) pending = undefined;
      }, true);
      addEventListener("pagehide", () => { pending = undefined; });

      document.addEventListener("input", async event => {
        if (event.target === pending?.field) pending = undefined;
        const field = event.target;
        if (!event.isTrusted || event.isComposing ||
            !["insertText", "insertFromPaste"].includes(event.inputType) ||
            !isCodeField(field) || !codePattern.test(field.value) || !isAuthenticatorPage()) return;

        const form = field.form;
        if (Array.from(form.elements).filter(isCodeField).length !== 1) return;
        const attempt = {field, form, href: location.href, value: field.value};
        pending = attempt;
        const current = () => pending === attempt && location.href === attempt.href &&
          document.activeElement === field && isCodeField(field) &&
          field.form === form && field.value === attempt.value;
        const findButton = () => {
          if (!sameOrigin(form.action)) return null;
          const buttons = [...new Set([...form.elements, ...form.querySelectorAll('[role="button"]')])].filter(button =>
            button.matches(buttonSelector) && visible(button) &&
            (button instanceof HTMLButtonElement || button instanceof HTMLInputElement
              ? button.form === form : button.closest("form") === form) &&
            buttonNames.includes(normalize(button.getAttribute("aria-label") || button.innerText || button.value)));
          if (buttons.length !== 1) return null;
          const button = buttons[0];
          if (button.matches(':disabled, [aria-disabled="true"]') ||
              button.hasAttribute("href") ||
              (button.hasAttribute("formaction") && !sameOrigin(button.getAttribute("formaction")))) return null;
          return button;
        };

        try {
          const permission = window.webkit.messageHandlers.manualAuthenticatorContinue;
          const generation = await permission.postMessage(null);
          if (generation === null || !current()) return;
          // Give the page's input handlers time to update Continue.
          const deadline = performance.now() + 2000;
          while (performance.now() < deadline) {
            await new Promise(resolve => setTimeout(resolve, 50));
            if (!current()) return;
            const button = findButton();
            if (!button || !field.validity.valid) continue;
            const currentGeneration = await permission.postMessage(null);
            if (currentGeneration === generation && current() && isAuthenticatorPage() &&
                field.validity.valid && findButton() === button) {
              pending = undefined;
              button.click();
            }
            return;
          }
        } catch {
          // The page can always be submitted explicitly by the user.
        } finally {
          if (pending === attempt) pending = undefined;
        }
      }, true);
    })();
    """#
}
