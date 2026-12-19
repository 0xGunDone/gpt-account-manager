import Foundation

@MainActor
enum AuthenticatorSettingsMenu {
    typealias Result = ChatGPTAutomation.AuthenticatorSwitchResult

    static func run(click: Bool, expectedState: Result?, in session: BrowserSession) async throws -> Result {
        guard let url = session.webView.url, TrustedChatGPTOrigin.allowsSecurityAutomation(url) else {
            return .notFound
        }
        let generation = session.cancellationGeneration
        let arguments = String(decoding: try JSONEncoder().encode([url.absoluteString, expectedState?.rawValue ?? ""]), as: UTF8.self)
        let token = String(decoding: try JSONEncoder().encode(UUID().uuidString), as: UTF8.self)
        let deadline = ContinuousClock.now + .seconds(2)
        var requestedMenu = false
        repeat {
            try Task.checkCancellation()
            guard session.cancellationGeneration == generation else { throw CancellationError() }
            guard session.webView.url == url else { return .ambiguous }
            let raw = try await session.evaluate("(\(script))(\(arguments), \(click), \(requestedMenu), \(token))") as? String
            try Task.checkCancellation()
            guard session.cancellationGeneration == generation else { throw CancellationError() }
            if raw != "waiting" { return raw.flatMap(Result.init(rawValue:)) ?? .ambiguous }
            requestedMenu = true
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        return .ambiguous
    }

    private static let script = #"""
    ([expectedURL, expectedState], click, waiting, token) => {
      const url = new URL(location.href);
      if (url.href !== expectedURL || url.origin !== 'https://chatgpt.com' ||
          (url.pathname !== '/settings/security' &&
           !(url.pathname === '/' && url.hash.toLowerCase() === '#settings/security'))) return 'notFound';

      const norm = value => String(value || '').replace(/\s+/g, ' ').trim().toLowerCase();
      const rendered = element => element.getClientRects().length > 0 &&
        !element.closest('[hidden]') &&
        getComputedStyle(element).visibility === 'visible';
      const shown = element => rendered(element) && !element.closest('[inert], [aria-hidden="true"]');
      const enabled = element => !element.matches(':disabled, [aria-disabled="true"]');
      const name = element => norm(element.getAttribute('aria-label') ||
        (element.getAttribute('aria-labelledby') || '').split(/\s+/)
          .map(id => document.getElementById(id)?.textContent || '').join(' ').trim() ||
        element.title || element.innerText);
      const menuNames = [
        'authenticator app actions', 'authentication app actions',
        'действия с приложением для аутентификации'
      ];
      const setupNames = [
        'add authenticator app', 'add authentication app', 'set up authenticator app',
        'use code from authenticator app', 'use a code from an authenticator app',
        'use code from an authenticator app', 'use a code from your authenticator app',
        'добавить приложение для аутентификации', 'настроить приложение для аутентификации',
        'использовать код из приложения для аутентификации'
      ];
      const pending = document.__gptAMAuthenticatorActions;
      if (waiting && (pending?.token !== token || !pending.control.isConnected)) return 'ambiguous';
      const isOpenTrigger = element => element.getAttribute('aria-expanded') === 'true' &&
        element.matches('[aria-haspopup="menu"], [aria-haspopup="true"]');
      // Some dropdowns hide the rest of the page from accessibility while open.
      const controls = [...document.querySelectorAll('button, [role="button"], select')]
        .filter(element => shown(element) || (rendered(element) && isOpenTrigger(element)));
      const triggers = controls.filter(element => menuNames.includes(name(element)));
      const setup = controls.filter(element => shown(element) && setupNames.includes(name(element)));
      if (triggers.length + setup.length > 1) return 'ambiguous';
      if (!triggers.length && !setup.length) return 'notFound';
      const state = triggers.length ? 'on' : 'off';
      if (expectedState && expectedState !== state) return 'ambiguous';
      if (!click) return state;
      if ([...url.searchParams.keys()].some(key => ['action', 'factor', 'factor_id'].includes(key.toLowerCase())) ||
          [...document.querySelectorAll('dialog[open], [role="dialog"]')].some(shown)) return 'ambiguous';

      const control = triggers[0] || setup[0];
      if (!enabled(control) || control.matches('select') ||
          (control.matches('button') && control.form && control.type === 'submit')) return 'ambiguous';
      if (waiting && pending.control !== control) return 'ambiguous';
      if (state === 'off') {
        if (waiting) return 'ambiguous';
        control.click();
        return 'clicked';
      }

      const visibleMenus = [...document.querySelectorAll('[role="menu"]')].filter(shown);
      const controlledID = control.getAttribute('aria-controls');
      const linked = visibleMenus.filter(menu =>
        (controlledID && menu.id === controlledID) ||
        (control.id && (menu.getAttribute('aria-labelledby') || '').split(/\s+/).includes(control.id)) ||
        (isOpenTrigger(control) && menuNames.includes(name(menu))));
      const menu = linked[0];
      if (linked.length > 1) return 'ambiguous';
      if (!menu) {
        if (waiting) return 'waiting';
        document.__gptAMAuthenticatorActions = { token, control };
        if (control.getAttribute('aria-expanded') !== 'true') {
          const proceed = control.dispatchEvent(new PointerEvent('pointerdown', {
            bubbles: true, cancelable: true, button: 0, pointerType: 'mouse', isPrimary: true
          }));
          if (proceed && control.isConnected && control.getAttribute('aria-expanded') !== 'true') control.click();
        }
        return 'waiting';
      }

      const removalNames = [
        'remove authenticator app', 'remove authentication app',
        'удалить приложение для аутентификации'
      ];
      const items = [...menu.querySelectorAll('[role="menuitem"]')]
        .filter(element => shown(element) && removalNames.includes(name(element)));
      if (!items.length && waiting) return 'waiting';
      if (items.length !== 1 || !enabled(items[0])) return 'ambiguous';
      delete document.__gptAMAuthenticatorActions;
      items[0].click();
      return 'clicked';
    }
    """#
}
