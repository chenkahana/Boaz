// Browserless fixtures for the bundled isolated-world function: node Tools/chromium/test_web_store_presentation.cjs
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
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
    get lang() { return attrs.lang ?? ''; },
    get childElementCount() { return kids.length; },
    get disabled() { return 'disabled' in attrs; },
    getAttribute(key) { return attrs[key] ?? null; },
    getClientRects() { return attrs.layout === 'none' ? [] : [{}]; },
    click() { ++this.clicks; },
    cloneNode() { return node(tag, text, {...attrs}, kids.map(kid => kid.cloneNode(true))); },
    remove() {
      const siblings = this.parentElement?.children;
      if (siblings?.includes(this)) siblings.splice(siblings.indexOf(this), 1);
    },
    style: {
      getPropertyValue: k => style.get(k)?.[0] ?? '',
      getPropertyPriority: k => style.get(k)?.[1] ?? '',
      setProperty: (k, v, priority) => style.set(k, [v, priority]),
      removeProperty: k => style.delete(k)
    },
    matches(selector) {
      return selector.split(',').some(part => {
        if (part.trim() === ':disabled') return out.disabled || !!out.parentElement?.closest('fieldset[disabled]');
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

function context(document, {origin = 'https://chromewebstore.google.com', pathname = '/detail/uBO/a', frame = false} = {}) {
  const win = {}; win.top = frame ? {} : win;
  let mutation;
  const env = vm.createContext({document, window: win, location: {origin, pathname},
    MutationObserver: class { constructor(fn) { mutation = fn; } observe() {} }, requestAnimationFrame: fn => fn()});
  return {start: () => body.runInContext(env), change: () => mutation()};
}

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
  return {notice, message, approve, promo, security, ...context(document, {origin, pathname, frame})};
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


// Parse the saved fixture with Python's standard HTML parser; the small DOM adapter above
// supplies only the selectors, layout and interaction probes used by the shipped script.
function savedFixture(name, originPath) {
  const sourcePath = resolve(__dirname, '../acceptance/fixtures/web-store', name);
  const parse = `from html.parser import HTMLParser
import json
import pathlib
import sys
root = ['document', {}, '', []]
stack = [root]
class FixtureParser(HTMLParser):
    def handle_starttag(self, tag, attrs):
        item = [tag, dict((key, value or '') for key, value in attrs), '', []]
        stack[-1][3].append(item)
        if tag not in {'area','base','br','col','embed','hr','img','input','link','meta','param','source','track','wbr'}:
            stack.append(item)
    def handle_endtag(self, tag):
        assert stack.pop()[0] == tag
    def handle_data(self, data):
        stack[-1][2] += data
FixtureParser().feed(pathlib.Path(sys.argv[1]).read_text())
assert stack == [root]
print(json.dumps(root))
`;
  const build = ([tag, attrs, text, children]) => node(tag, text, attrs, children.map(build));
  const document = build(JSON.parse(execFileSync('python3', ['-c', parse, sourcePath], {encoding: 'utf8'})));
  document.documentElement = document.querySelector('html');
  const url = new URL(originPath);
  return {byId: id => document.querySelector('[id="' + id + '"]'), ...context(document, url)};
}

const targets = JSON.parse(readFileSync(resolve(__dirname, '../acceptance/fixtures/web-store/targets.json'), 'utf8'));
const hidden = node => node.style.getPropertyValue('display') === 'none';

for (const url of targets.allowed) {
  test('saved listing maintains warnings after URL form: ' + new URL(url).pathname, () => {
    const f = savedFixture('listing.html', url);
    assert.equal(f.start(), true);
    assert.equal(hidden(f.byId('promo-banner')), true);
    assert.equal(f.byId('promo-close').clicks, 1);
    assert.equal(hidden(f.byId('combined-warning')), false);
    assert.equal(hidden(f.byId('policy')), false);
    for (const id of ['install', 'blocking-close', 'policy-close', 'approve', 'cancel']) assert.equal(f.byId(id).clicks, 0);
    assert.equal(f.byId('permissions').getAttribute('open'), '');
    assert.equal(hidden(f.byId('blocking-dialog')), false);
    assert.equal(hidden(f.byId('policy-dialog')), false);
    f.byId('install').attrs['aria-disabled'] = 'true';
    f.change();
    assert.equal(hidden(f.byId('promo-banner')), false);
  });
}

test('saved disabled-fieldset listing preserves Store notice and promo', () => {
  const f = savedFixture('disabled.html', targets.allowed[1]);
  assert.equal(f.start(), true);
  assert.equal(hidden(f.byId('promo-banner')), false);
  assert.equal(f.byId('promo-close').clicks, 0);
  assert.equal(f.byId('install').clicks, 0);
});
