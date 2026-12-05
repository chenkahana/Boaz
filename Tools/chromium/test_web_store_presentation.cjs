// Browserless fixtures for the bundled isolated-world function: node Tools/chromium/test_web_store_presentation.cjs
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {resolve} = require('node:path');
const {test} = require('node:test');
const vm = require('node:vm');

const swift = readFileSync(resolve(__dirname, '../../Apps/macOS/Engine/ChromiumWebStorePresentation.swift'), 'utf8');
const source = swift.split('#"""')[1].split('"""#')[0];
const body = new vm.Script('(' + source + ')()');

const node = (tag, text = '', attrs = {}, kids = []) => {
  const style = new Map();
  const out = {
    tagName: tag.toUpperCase(), attrs, children: kids, clicks: 0,
    get textContent() { return [text, ...kids.map(e => e.textContent)].join(' '); },
    get childElementCount() { return kids.length; },
    get disabled() { return 'disabled' in attrs; },
    getAttribute(key) { return attrs[key] ?? null; },
    getClientRects() { return attrs.layout === 'none' ? [] : [{}]; },
    click() { ++this.clicks; },
    style: {
      getPropertyValue: k => style.get(k)?.[0] ?? '',
      getPropertyPriority: k => style.get(k)?.[1] ?? '',
      setProperty: (k, v, priority) => style.set(k, [v, priority]),
      removeProperty: k => style.delete(k)
    },
    matches(selector) {
      return selector.split(',').some(part => {
        const [, tagName, attr, value] = part.trim().match(/^(\w+)?(?:\[([\w-]+)(?:="([^"]+)")?\])?$/) ?? [];
        return (tagName || attr) && (!tagName || this.tagName === tagName.toUpperCase())
          && (!attr || attr in attrs && (value === undefined || attrs[attr] === value));
      });
    },
    closest(selector) { return this.matches(selector) ? this : this.parentElement?.closest(selector); },
    querySelectorAll(selector) {
      return kids.flatMap(e => [...(e.matches(selector) ? [e] : []), ...e.querySelectorAll(selector)]);
    },
    querySelector(selector) { return this.querySelectorAll(selector)[0] ?? null; }
  };
  for (const kid of kids) kid.parentElement = out;
  return out;
};

function fixture({origin = 'https://chromewebstore.google.com', pathname = '/detail/uBO/a',
                  lang = 'en-US', frame = false, disabled = false, visibility = 'block'} = {}) {
  const message = node('span', 'Switch to Chrome to install extensions and themes');
  const notice = node('div', '', {role: 'alert'}, [message, node('button', 'Switch to Chrome')]);
  const approve = node('button', 'Add to Chrome', {...(disabled ? {disabled: ''} : {}), layout: visibility});
  const promo = node('div', '', {role: 'dialog'}, [
    node('h2', 'Switch to Chrome?'), node('a', 'Get Google Chrome', {href: 'https://www.google.com/chrome/'}),
    node('button', 'No thanks')
  ]);
  const security = node('div', '', {role: 'alertdialog'}, [node('h2', 'Extension blocked'), node('button', 'Close')]);
  const document = node('document', '', {}, [notice, approve, promo, security]);
  document.documentElement = {lang};
  const win = {}; win.top = frame ? {} : win;
  let mutation;
  const env = vm.createContext({document, window: win, location: {origin, pathname},
    MutationObserver: class { constructor(fn) { mutation = fn; } observe() {} },
    requestAnimationFrame: fn => fn()});
  return {notice, message, approve, promo, security, start: () => body.runInContext(env), change: () => mutation()};
}

test('enabled install stays real and untouched; suppress only exact Chrome promos', () => {
  const f = fixture();
  assert.equal(f.start(), true); assert.equal(f.notice.style.getPropertyValue('display'), 'none');
  assert.equal(f.promo.children[2].clicks, 1); assert.equal(f.approve.clicks, 0);
  assert.equal(f.security.children[1].clicks, 0);
  f.start(); f.change(); assert.equal(f.promo.children[2].clicks, 1);
});
test('initially disabled, hidden, or later disabled install preserves or restores the warning', () => {
  for (const variant of [{disabled: true}, {visibility: 'none'}]) {
    const f = fixture(variant); f.start(); assert.equal(f.notice.style.getPropertyValue('display'), '');
    assert.equal(f.promo.children[2].clicks, 0);
  }
  const f = fixture(); f.notice.style.setProperty('display', 'flex', 'important');
  f.start(); f.approve.attrs['aria-disabled'] = 'true'; f.change();
  assert.equal(f.notice.style.getPropertyValue('display'), 'flex');
  assert.equal(f.notice.style.getPropertyPriority('display'), 'important');
});
test('only the exact HTTPS origin, top frame and known locale', () => {
  for (const variant of [{origin: 'http://chromewebstore.google.com'},
    {origin: 'https://chromewebstore.google.com.evil.example'}, {origin: 'https://chromewebstore.google.com:444'},
    {frame: true}, {lang: 'he'}]) {
    const f = fixture(variant); assert.equal(f.start(), false); assert.equal(f.promo.children[2].clicks, 0);
  }
});
test('homepage promotional dialog dismisses; listing-only warnings are untouched', () => {
  const f = fixture({pathname: '/', disabled: true}); f.start();
  assert.equal(f.promo.children[2].clicks, 1); assert.equal(f.notice.style.getPropertyValue('display'), '');
});
test('similar dialog with an install action is not dismissed', () => {
  const f = fixture(); f.promo.children[1].attrs['aria-label'] = 'Add to Chrome';
  f.start(); assert.equal(f.promo.children[2].clicks, 0);
});
