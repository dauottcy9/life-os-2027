'use strict';
// Run the embedded planner and Nova modules in memory. Uses no browser, key, API or personal data.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.resolve(__dirname, '../index.html'), 'utf8');
const scripts = Array.from(html.matchAll(/<script>([\s\S]*?)<\/script>/g), m => m[1]);

function planner(demo = false, storage = new Map()) {
  class Clock extends Date {
    constructor(...args) { super(...(args.length ? args : [2026, 11, 31, 16, 30])); }
  }
  const host = {
    console, Date: Clock, addEventListener() {},
    document: {
      documentElement: { dataset: {} }, addEventListener() {},
      getElementById() { return { append() {} }; },
      createElement() { return { style: {}, dataset: {}, addEventListener() {}, setAttribute() {} }; }
    },
    location: { hash: '#lang=fr', search: demo ? '?demo=1' : '' },
    localStorage: {
      getItem: k => storage.get(k) ?? null,
      setItem: (k, v) => storage.set(k, v),
      removeItem: k => storage.delete(k)
    }
  };
  host.window = host;
  vm.createContext(host);
  let core = true;
  for (const script of scripts) {
    if (core || /\/\* The shell:|window\.(?:seedHealth|seedAgenda|seedProjects|seedBudget)\s*=\s*function|only seed the separate demo profile|^\s*\/\* (?:Planner queries|Dictation ->|Local speech routing|Local, explicit planner edits|Only explicit commands)/.test(script)) {
      vm.runInContext(script, host, {timeout: 3000});
    }
    if (script.includes('Everything the planner remembers')) core = false;
  }
  return host;
}

test('Each script parses without external JS dependencies', () => {
  assert.ok(scripts.length > 10);
  for (const s of scripts) new vm.Script(s);
  assert.doesNotMatch(html, /<script\b[^>]+\bsrc\s*=/i);
});
test('Opening the example leaves the personal calendar alone', () => {
  const local = new Map();
  const personal = planner(false, local);
  assert.equal(personal.WP.store.get().items.length, 0);
  personal.WP.store.change(s => { s.profile.name = 'Lina'; s.profile.setup = true; });
  const demo = planner(true, local);
  const state = demo.WP.store.get();
  assert.ok(state.items.length > 200);
  assert.equal(state.profile.money, '€');
  assert.equal(state.profile.name, 'Sam');
  const restored = planner(false, local).WP.store.get();
  assert.equal(restored.profile.name, 'Lina');
  assert.equal(restored.items.length, 0);
});
test('Language follows each request, with support for Arabizi', () => {
  const {NovaLanguage: language, NouraLocal: assistant} = planner(true);
  for (const text of ['شنو عندي اليوم؟', 'chno 3ndi lyoum']) {
    assert.equal(language.detect(text, 'fr'), 'ma');
    assert.match(assistant.answer(language.toLocal(text, 'ma'), 'ma').text, /[ء-ي]/u);
  }
  const text = 'Où en est le projet Atlas ?';
  assert.equal(language.detect(text, 'ma'), 'fr');
  assert.match(assistant.answer(text, 'fr').text, /75/);
});
test('Adding, moving and undoing a task works across New Year', () => {
  const {WP, NovaExecute: actions} = planner();
  const task = () => WP.store.get().items.find(x => x.title === 'Publier cette vidéo');
  actions.run(actions.parse('Ajoute une tâche, publier cette vidéo demain à dix-huit heures.', 'fr'), 'fr');
  assert.equal(task().date, '2027-01-01');
  assert.equal(task().time, 1080);
  actions.run(actions.parse('Décale Publier cette vidéo à 19 h', 'fr'), 'fr');
  assert.equal(task().time, 1140);
  assert.match(actions.undo(undefined, 'fr'), /annulé/);
  assert.equal(task().time, 1080);
});
test('A direct request in Darija can be undone', () => {
  const {WP, NovaExecute: actions} = planner();
  const before = JSON.stringify(WP.store.get());
  const task = actions.parse('زيد مهمة نحط هاد الفيديو غدا مع ستة ديال العشية', 'ma');
  assert.match(actions.run(task, 'ma').text, /تزادت/);
  assert.equal(WP.store.get().items.at(-1).time, 1080);
  assert.ok(actions.isUndo('تراجع'));
  actions.undo(undefined, 'ma');
  assert.equal(JSON.stringify(WP.store.get()), before);
});
test('A question, negation or unsupported email action cannot authorize a change', () => {
  const {NovaExecute: actions} = planner();
  assert.equal(actions.parse('Ne change pas mon budget', 'fr'), null);
  assert.equal(actions.modelActions([{type:'budget', amount:200}], 'Quel est mon budget ?').length, 0);
  assert.equal(actions.modelActions([{type:'sendMail'}], 'Ajoute une tâche').length, 0);
});
