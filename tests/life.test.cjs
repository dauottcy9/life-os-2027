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
  const events = {};
  const host = {
    console, Date: Clock, events,
    addEventListener(type, fn) { (events[type] ||= []).push(fn); },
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

const plannerKey = 'lifeOS2027.personal.v1';
function writableStorage() {
  const data = new Map();
  let fail = () => false;
  return {
    get: k => data.get(k),
    set(k, v) {
      if (fail(k)) { const error = new Error('Storage quota exceeded'); error.name = 'QuotaExceededError'; throw error; }
      data.set(k, v);
    },
    delete: k => data.delete(k),
    failWritesWhen(fn) { fail = fn; }
  };
}
function current(store) { return JSON.stringify(store.get()); }
function task(store, title = 'Test task') {
  store.change(s => s.items.push({id: 't1', title, date: '2027-01-01', time: 1080, dur: null, done: false}));
}

test('A profile-only export can be restored, including its preferences', () => {
  const original = planner().WP.store;
  original.change(s => { s.profile.name = 'Lina'; s.profile.setup = true; s.profile.clock = 12; s.profile.limit = 900; });
  const storage = new Map();
  const restored = planner(false, storage).WP.store;
  task(restored);
  restored.importText(original.exportText());
  assert.equal(restored.get().profile.name, 'Lina');
  assert.equal(restored.get().profile.clock, 12);
  assert.equal(restored.get().profile.limit, 900);
  assert.equal(restored.get().items.length, 0);
  assert.equal(planner(false, storage).WP.store.get().profile.name, 'Lina');
});

test('A populated backup round-trips and a raw legacy backup is supported', () => {
  const original = planner().WP.store;
  original.change(s => { s.profile.name = 'Test'; s.profile.setup = true; });
  task(original);
  original.change(s => { s.journal['2027-01-01'] = {text: 'Test entry', mood: 4}; });
  const storage = new Map(), restored = planner(false, storage).WP.store;
  const snapshot = original.exportText();
  restored.importText(snapshot);
  assert.equal(current(restored), current(original));
  assert.equal(current(planner(false, storage).WP.store), current(original));
  const legacy = JSON.parse(snapshot).data;
  delete legacy.v;
  restored.importText(JSON.stringify(legacy));
  assert.equal(current(restored), current(original));
});

test('An exported blank profile is valid and undo preserves the setup flag', () => {
  const storage = new Map(), store = planner(false, storage).WP.store;
  const empty = store.exportText();
  task(store);
  store.importText(empty, true);
  assert.equal(store.get().items.length, 0);
  assert.equal(store.get().profile.setup, false);
  assert.equal(planner(false, storage).WP.store.get().profile.setup, false);
});

test('Unknown versions and malformed backups leave the current planner and disk untouched', () => {
  const storage = new Map(), store = planner(false, storage).WP.store;
  task(store);
  const before = current(store), persisted = storage.get(plannerKey), snapshot = JSON.parse(store.exportText());
  const invalid = [
    {...snapshot, v: 999},
    {...snapshot, data: {...snapshot.data, v: 2}},
    {...snapshot.data, v: 0},
    {...snapshot, v: '1'},
    {...snapshot, app: 'other'},
    {...snapshot, data: []},
    {...snapshot, data: {profile: {}, items: []}},
    {...snapshot, data: {...snapshot.data, items: {}}},
    {...snapshot, data: {...snapshot.data, journal: []}},
    null,
  ];
  for (const value of invalid) {
    const text = JSON.stringify(value);
    assert.throws(() => store.checkBackup(text));
    assert.throws(() => store.importText(text));
    assert.equal(current(store), before);
    assert.equal(storage.get(plannerKey), persisted);
  }
  assert.throws(() => store.importText('{'));
  assert.equal(current(store), before);
});

test('A failed restore and a failed erase preserve the previous planner', () => {
  const storage = writableStorage(), store = planner(false, storage).WP.store;
  task(store, 'Keep this');
  const before = current(store), disk = storage.get(plannerKey);
  const replacement = planner().WP.store;
  task(replacement, 'Replace only on success');
  storage.failWritesWhen(k => k === plannerKey);
  assert.throws(() => store.importText(replacement.exportText()), /Aucune donnée/);
  assert.throws(() => store.erase(), /Aucune donnée/);
  assert.equal(current(store), before);
  assert.equal(storage.get(plannerKey), disk);
  storage.failWritesWhen(() => false);
  store.importText(replacement.exportText());
  assert.equal(store.get().items[0].title, 'Replace only on success');
  assert.equal(store.status.problem, null);
});

test('A full storage area at startup does not hide already saved data', () => {
  const storage = writableStorage();
  task(planner(false, storage).WP.store, 'Already saved');
  storage.failWritesWhen(k => k.endsWith('.test'));
  const store = planner(false, storage).WP.store;
  assert.equal(store.get().items[0].title, 'Already saved');
  assert.equal(store.status.problem, 'full');
});

test('Unsaved edits remain exportable and can be saved after making room', () => {
  const storage = writableStorage(), store = planner(false, storage).WP.store;
  task(store, 'Before');
  storage.failWritesWhen(k => k === plannerKey);
  store.change(s => { s.items[0].title = 'Pending'; });
  assert.equal(store.status.unsaved, true);
  assert.equal(store.status.problem, 'full');
  assert.equal(JSON.parse(store.exportText()).data.items[0].title, 'Pending');
  assert.equal(planner(false, storage).WP.store.get().items[0].title, 'Before');
  storage.failWritesWhen(() => false);
  assert.equal(store.retry(), true);
  assert.equal(store.status.unsaved, false);
  assert.equal(store.status.problem, null);
  assert.equal(planner(false, storage).WP.store.get().items[0].title, 'Pending');
});

test('A failed revision notification does not invalidate a successful data commit', () => {
  const storage = writableStorage();
  const a = planner(false, storage).WP.store, b = planner(false, storage).WP.store;
  storage.failWritesWhen(k => k === plannerKey + '.rev');
  task(a, 'Committed');
  assert.equal(a.status.problem, null);
  assert.equal(a.status.unsaved, false);
  assert.equal(JSON.parse(b.exportText()).data.items[0].title, 'Committed');
});

test('Pending edits survive a conflicting save in another tab and cannot overwrite it', () => {
  const storage = writableStorage(), a = planner(false, storage).WP.store;
  task(a, 'Original');
  const b = planner(false, storage).WP.store;
  storage.failWritesWhen(k => k === plannerKey);
  a.change(s => { s.items[0].title = 'Unsaved in A'; });
  storage.failWritesWhen(() => false);
  b.change(s => { s.items[0].title = 'Saved in B'; });
  assert.equal(JSON.parse(a.exportText()).data.items[0].title, 'Unsaved in A');
  assert.equal(a.status.problem, 'conflict');
  assert.equal(a.retry(), false);
  assert.equal(planner(false, storage).WP.store.get().items[0].title, 'Saved in B');
});

test('Leaving the page is warned against only while there are unsaved changes', () => {
  const storage = writableStorage(), app = planner(false, storage), store = app.WP.store;
  function warned() {
    let prevented = false;
    for (const fn of app.events.beforeunload) fn({preventDefault() { prevented = true; }});
    return prevented;
  }
  assert.equal(warned(), false);
  storage.failWritesWhen(k => k === plannerKey);
  task(store);
  assert.equal(warned(), true);
  storage.failWritesWhen(() => false);
  store.retry();
  assert.equal(warned(), false);
});

test('If reading persistent data is blocked, the app does not overwrite unknown saved data', () => {
  const data = new Map();
  task(planner(false, data).WP.store, 'Keep existing');
  let blocked = true;
  const storage = {
    get(k) { if (blocked && k === plannerKey) throw new Error('Blocked'); return data.get(k); },
    set(k, v) { data.set(k, v); },
    delete(k) { data.delete(k); }
  };
  const disk = data.get(plannerKey), store = planner(false, storage).WP.store;
  assert.equal(store.status.saving, false);
  blocked = false;
  task(store, 'Only in memory');
  assert.equal(store.status.unsaved, true);
  assert.equal(store.retry(), false);
  assert.equal(data.get(plannerKey), disk);
  assert.equal(JSON.parse(store.exportText()).data.items[0].title, 'Only in memory');
});
