import Foundation

struct AuthenticatorChallengeForm {
    enum Step: String {
        case probe, fill, prepareKeyboard, submit, receipt
    }

    private let parametersJSON: String

    init(pageURL: URL, code: String) throws {
        let parameters = [pageURL.absoluteString, code, UUID().uuidString]
        parametersJSON = String(decoding: try JSONEncoder().encode(parameters), as: UTF8.self)
    }

    func script(_ step: Step, focusesContinue: Bool = false, focusDetectedField: Bool = false) -> String {
        """
        (() => {
          const [expectedPageURL, code, attemptID] = \(parametersJSON);
          const samePage = () => {
            try {
              return window.top.location.href === expectedPageURL &&
                window.origin === window.top.origin;
            } catch { return false; }
          };
          if (!samePage()) return "notFound";
          const step = "\(step.rawValue)";
          const attempt = document.__gptamMFASubmission;
          if (step === "submit" || step === "receipt") {
            if (attempt?.id !== attemptID) return "ambiguous";
            if (attempt.sent) return attempt.clicked ? "continued" : "submitted";
            if (step === "receipt") return "waiting";
            if (attempt.activated) return "awaiting";
          }
          const native = step === "prepareKeyboard" || (step === "submit" && attempt.usesKeyboard);
          const selectors = [
            "input[autocomplete='one-time-code']", "input[name*='otp' i]", "input[name='code']",
            "input[id='code']", "input[inputmode='numeric']", "input:not([type='hidden'])"
          ];
          const roots = [];
          const collectRoots = root => {
            roots.push(root);
            for (const element of root.querySelectorAll("*")) {
              const view = element.ownerDocument?.defaultView || window;
              const shadowRoot = element.shadowRoot ||
                view.__gptAccountManagerShadowRoot?.(element);
              if (shadowRoot) collectRoots(shadowRoot);
            }
          };
          collectRoots(document);
          const visible = element => {
            const view = element.ownerDocument?.defaultView || window;
            const style = view.getComputedStyle(element);
            const rect = element.getBoundingClientRect();
            return element.isConnected && style.visibility === "visible" && style.display !== "none" &&
              rect.width > 0 && rect.height > 0 && !element.closest('[hidden], [inert], [aria-hidden="true"]');
          };
          const enabled = element => !element.matches(':disabled, [aria-disabled="true"]');
          const isEditable = element => element instanceof HTMLInputElement &&
            ["text", "tel", "number"].includes(element.type) && visible(element) && !element.readOnly;
          let field;
          if (native && !\(focusDetectedField)) {
            if (step === "submit") {
              field = attempt.field;
              if (!isEditable(field)) return "ambiguous";
            } else {
              field = document.activeElement;
              while (field) {
                const root = field.shadowRoot || window.__gptAccountManagerShadowRoot?.(field);
                if (!root?.activeElement) break;
                field = root.activeElement;
              }
              if (!(field instanceof HTMLInputElement)) return "notFound";
              const labels = [field.getAttribute("aria-label"), ...Array.from(field.labels || [], label => label.innerText)];
              const codeLabel = labels.some(label => [
                "code", "one-time code", "verification code", "код", "одноразовый код"
              ].includes(String(label || "").trim().toLowerCase()));
              if (!isEditable(field) || (!codeLabel && !field.matches(selectors.slice(0, -1).join(",")))) {
                return "ambiguous";
              }
            }
          } else {
            const fields = [...new Set(selectors.flatMap(selector =>
              roots.flatMap(root => [...root.querySelectorAll(selector)])))].filter(isEditable);
            if (fields.length === 0) return "notFound";
            if (fields.length !== 1) return "ambiguous";
            field = fields[0];
          }
          const form = field.form;
          const scope = form || field.getRootNode();
          const owns = element => form
            ? element.form === form || (!element.form && element.closest("form") === form)
            : !element.form && !element.closest("form") && element.getRootNode() === scope;
          const isContinue = element => {
            if (!element.matches?.("button, [role='button'], input[type='button'], input[type='submit']")) return false;
            const label = String(element.innerText || element.value || element.getAttribute("aria-label") || "")
              .replace(/\\s+/g, " ").trim().toLowerCase();
            return label === "continue" || label === "продолжить";
          };
          const controls = roots.flatMap(root => [...root.querySelectorAll(
            "button, [role='button'], input[type='button'], input[type='submit']")])
            .filter(element => visible(element) && owns(element) && isContinue(element));
          if (controls.length === 0 && !form) return "noForm";
          if (controls.length > 1) return "ambiguous";
          const button = controls[0];
          const sameOrigin = url => {
            if (!url) return true;
            try {
              const target = new URL(url, document.baseURI);
              return target.origin === window.top.origin && !target.username && !target.password;
            } catch { return false; }
          };
          if (!sameOrigin(form?.getAttribute("action")) || !sameOrigin(button?.getAttribute("formaction")) ||
              button?.hasAttribute("href")) return "ambiguous";
          if (step === "probe") return "ready";
          if (step !== "submit") {
            if (attempt?.pageURL === expectedPageURL) return "ambiguous";
            if (!enabled(field) || (field.value && (native || field.value !== code))) return "ambiguous";
            const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set;
            if (!native && !setter) return "ambiguous";
            attempt?.listeners.abort();
            const state = {id: attemptID, pageURL: expectedPageURL, field, form,
              hadButton: Boolean(button), activated: false, clicked: false, sent: false, usesKeyboard: native,
              listeners: new AbortController()};
            document.__gptamMFASubmission = state;
            const options = {capture: true, signal: state.listeners.signal};
            const sent = () => {
              state.sent = true;
              state.listeners.abort();
            };
            const root = form?.getRootNode() || scope;
            root.addEventListener("submit", event => {
              if (event.target === form && field.value === code &&
                  (!event.submitter || (isContinue(event.submitter) && owns(event.submitter)))) sent();
            }, options);
            root.addEventListener("click", event => {
              const target = event.composedPath().find(element => isContinue(element) && owns(element));
              if (!target) return;
              state.activated = true;
              state.clicked = true;
              if (!form || target.type !== "submit") sent();
            }, options);
            setTimeout(() => state.listeners.abort(), 5500);
            if (native) {
              if (\(focusDetectedField)) field.focus();
              if (state.sent) return "submitted";
              return field.isConnected && field.form === form && samePage() &&
                field.getRootNode().activeElement === field && enabled(field) && field.value === ""
                ? "ready" : "ambiguous";
            }
            if (field.value !== code) {
              setter.call(field, code);
              field.dispatchEvent(new Event("input", {bubbles: true}));
              if (!state.sent && samePage() && field.isConnected) {
                field.dispatchEvent(new Event("change", {bubbles: true}));
              }
            }
            return state.sent ? "submitted" : "filled";
          }
          if (attempt.field !== field || attempt.form !== form || !enabled(field)) return "ambiguous";
          if (native && field.value === "") return "waiting";
          if (field.value !== code || !field.validity.valid) return "ambiguous";
          if (button ? !enabled(button) : attempt.hadButton) return "waiting";
          if (!button && [...form.elements].some(element => element.type === "submit" || element.type === "image")) {
            return "waiting";
          }
          // A blur handler can commit the code, replace the button, or submit the form.
          // Observe the result before attempting to press Continue.
          if (field.getRootNode().activeElement === field) {
            field.blur();
            return "waiting";
          }
          if (\(focusesContinue) &&
              (button instanceof HTMLButtonElement || button instanceof HTMLInputElement)) {
            if (button.getRootNode().activeElement !== button) {
              button.focus({preventScroll: true});
              return "waiting";
            }
            if (!samePage() || !field.isConnected || field.form !== form || field.value !== code ||
                !visible(button) || !enabled(button)) return "waiting";
            attempt.activated = true;
            return "pressContinue";
          }
          attempt.activated = true;
          if (button) button.click();
          else form.requestSubmit();
          return attempt.sent ? (attempt.clicked ? "continued" : "submitted") : "awaiting";
        })()
        """
    }
}
