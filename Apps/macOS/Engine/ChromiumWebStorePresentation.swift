#if BOAZ_CHROMIUM
import Foundation

/// Web Store compatibility presentation only. No UA spoofing, store APIs, install actions, or native dialogs.
enum ChromiumWebStorePresentation {
    static func matches(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "https" && url.host() == "chromewebstore.google.com"
            && (url.port == nil || url.port == 443)
    }

    // Run only in the trusted host's isolated world and keep the guard here as defense in depth.
    static let function = #"""
    () => {
      if (location.origin !== 'https://chromewebstore.google.com' || window.top !== window) return false;
      if (globalThis.__boazWebStorePresentation) return true;
      if (!/^en(?:-|$)/i.test(document.documentElement?.lang || '')) return false;
      globalThis.__boazWebStorePresentation = true;
      const phrase = /^Switch to Chrome to install extensions(?: and themes)?[.!]?$/i;
      const promoTitle = /^Switch to Chrome\?$/i;
      const promoCTA = /^(?:Switch to|Download|Get) (?:Google )?Chrome$/i;
      const dismiss = /^(?:No thanks|Not now|Dismiss|Close)(?:[.!])?$/i;
      const normalize = s => (s || '').replace(/\s+/g, ' ').trim();
      const label = e => normalize(e.getAttribute('aria-label') || e.textContent);
      const actionSelector = 'button, [role="button"], a[href]';
      const headingSelector = 'h1, h2, h3, [role="heading"]';
      const controls = (root = document) => [...root.querySelectorAll(actionSelector)];
      const textOutside = (element, selector) => {
        const copy = element.cloneNode(true);
        for (const child of copy.querySelectorAll(selector)) child.remove();
        return normalize(copy.textContent);
      };
      const visible = e => !e.closest('[hidden], [aria-hidden="true"]') && e.getClientRects().length > 0
        && (e.checkVisibility?.({ checkVisibilityCSS: true, checkOpacity: true }) ?? true);
      const clickReady = e => !e.matches(':disabled') && !e.closest('[aria-disabled="true"], [inert]') && visible(e);
      const oldDisplay = new Map();
      const dismissed = new WeakSet();

      function sync() {
        const detail = /^\/detail(?:\/|$)/.test(location.pathname);
        const enabledInstall = controls().some(e => /^Add to Chrome$/i.test(label(e)) && clickReady(e));
        const nextHidden = new Set();
        const eligible = !detail || enabledInstall;

        // The banner on a listing is cosmetic only if the original, visible install button is enabled.
        // Restore the notice if the Store disables installation later.
        if (detail && enabledInstall) {
          for (const text of document.querySelectorAll('span, p, div')) {
            if (text.childElementCount || !phrase.test(normalize(text.textContent))) continue;
            let candidate = text;
            for (let i = 0; candidate && i < 4; ++i, candidate = candidate.parentElement) {
              if (normalize(candidate.textContent).length > 240) break;
              if (candidate.closest('dialog, [role="dialog"], [role="alertdialog"]')) break;
              const actions = controls(candidate);
              if (actions.some(e => !promoCTA.test(label(e)) && !dismiss.test(label(e)))) break;
              // A notice can contain real policy text alongside the promo. Never hide the wrapper in that case.
              if (i > 0 && !phrase.test(textOutside(candidate, actionSelector))) break;
              if (candidate.matches('[role="alert"], [role="status"], [aria-live]') ||
                  actions.some(e => promoCTA.test(label(e)))) {
                nextHidden.add(candidate);
                break;
              }
              if (i === 0) nextHidden.add(candidate); // Plain inline copy, without hiding an unrecognized parent.
            }
          }
        }
        for (const [element, display] of oldDisplay) {
          if (nextHidden.has(element)) continue;
          if (display.value) element.style.setProperty('display', display.value, display.priority);
          else element.style.removeProperty('display');
          oldDisplay.delete(element);
        }
        for (const element of nextHidden) {
          if (!oldDisplay.has(element)) oldDisplay.set(element, {
            value: element.style.getPropertyValue('display'), priority: element.style.getPropertyPriority('display')
          });
          element.style.setProperty('display', 'none', 'important');
        }

        // Dismiss a recognized non-install promo through its own close action so the Store releases focus.
        // Unknown dialogs, approval/safety prompts, and install controls are untouched.
        if (eligible) for (const dialog of document.querySelectorAll('dialog, [role="dialog"]')) {
          const title = dialog.querySelector(headingSelector);
          const actions = controls(dialog);
          const body = textOutside(dialog, headingSelector + ', ' + actionSelector);
          if (dismissed.has(dialog) || !visible(dialog) || dialog.closest('[role="alertdialog"]') ||
              !promoTitle.test(normalize(title?.textContent || dialog.getAttribute('aria-label'))) ||
              (body !== '' && !phrase.test(body)) ||
              !actions.some(e => promoCTA.test(label(e))) ||
              actions.some(e => !promoCTA.test(label(e)) && !dismiss.test(label(e)))) continue;
          const close = actions.find(e => e.tagName !== 'A' && dismiss.test(label(e)) && clickReady(e));
          if (close) {
            dismissed.add(dialog);
            close.click();
          }
        }
      }
      let scheduled = false;
      const observer = new MutationObserver(() => {
        if (scheduled) return;
        scheduled = true;
        requestAnimationFrame(() => { scheduled = false; sync(); });
      });
      observer.observe(document, { subtree: true, childList: true, characterData: true, attributes: true,
        attributeFilter: ['disabled', 'aria-disabled', 'aria-hidden', 'hidden', 'inert', 'open'] });
      sync();
      return true;
    }
    """#
}
#endif
