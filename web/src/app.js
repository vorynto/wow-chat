import { supa } from './supa.js';
import { store as signalStore } from './signal.js';
import { enterChat } from './chat.js';
import { unlockBackup, ensureBackupIdentity, syncMessagesFromBackup, loadCachedDk, lockBackup } from './backup.js';

// ───────────────────────── local state ─────────────────────────
const LS = {
  get(k, d) { try { const v = localStorage.getItem(k); return v == null ? d : JSON.parse(v); } catch (_) { return d; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch (_) {} },
  del(k) { try { localStorage.removeItem(k); } catch (_) {} },
};
const app = document.getElementById('app');
let tasks = LS.get('todo.tasks', []);
let chatOpen = false;

// ───────────────────────── secret code (local, hashed) ─────────────────────────
async function sha(salt, code) {
  const data = new TextEncoder().encode(salt + code);
  const h = await crypto.subtle.digest('SHA-256', data);
  return btoa(String.fromCharCode(...new Uint8Array(h)));
}
function randSalt() { return btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(12)))); }
async function setCode(code) { const s = randSalt(); LS.set('vault.salt', s); LS.set('vault.hash', await sha(s, code)); }
async function verifyCode(code) {
  const s = LS.get('vault.salt'), h = LS.get('vault.hash');
  if (!s || !h) return false;
  return (await sha(s, code)) === h;
}
async function setPanic(code) { if (!code) { LS.del('panic.salt'); LS.del('panic.hash'); return; } const s = randSalt(); LS.set('panic.salt', s); LS.set('panic.hash', await sha(s, code)); }
async function verifyPanic(code) { const s = LS.get('panic.salt'), h = LS.get('panic.hash'); if (!s || !h) return false; return (await sha(s, code)) === h; }
const codeConfigured = () => !!LS.get('vault.hash');

// ───────────────────────── toast ─────────────────────────
function toast(msg) {
  const t = document.createElement('div'); t.className = 'toast'; t.textContent = msg;
  document.body.appendChild(t); setTimeout(() => t.remove(), 2200);
}

// ───────────────────────── To-Do (decoy) ─────────────────────────
function renderTodo() {
  chatOpen = false;
  const name = LS.get('todo.name', '');
  const initial = (name || 'M').trim().charAt(0).toUpperCase();
  app.innerHTML = `
    <div class="todo">
      <header>
        <div class="avatar">${initial}</div>
        <div>
          <div class="sub">${name ? 'Hello, ' + escapeHtml(name) : 'Hello!'}</div>
          <h1>My Todo</h1>
        </div>
      </header>
      <div class="hero">
        <h2>${tasks.length ? "Your today's tasks are waiting" : 'No tasks yet.\\nTap + to add one.'}</h2>
        <button id="viewTasks">View tasks</button>
      </div>
      <div class="tasks" id="tasks"></div>
      <button class="fab" id="fab">+</button>
    </div>`;
  const list = document.getElementById('tasks');
  if (!tasks.length) list.innerHTML = '<div class="empty">Nothing here yet.</div>';
  tasks.forEach((t, i) => {
    const el = document.createElement('div');
    el.className = 'task' + (t.done ? ' done' : '');
    el.innerHTML = `
      <button class="check ${t.done ? 'on' : ''}">${t.done ? '✓' : ''}</button>
      <div class="t"><div class="name">${escapeHtml(t.title)}</div>${t.cat ? `<div class="cat">${escapeHtml(t.cat)}</div>` : ''}</div>
      <button class="del">🗑</button>`;
    el.querySelector('.check').onclick = () => { tasks[i].done = !tasks[i].done; saveTasks(); };
    el.querySelector('.del').onclick = () => { tasks.splice(i, 1); saveTasks(); };
    list.appendChild(el);
  });
  document.getElementById('fab').onclick = promptNewTask;
  document.getElementById('viewTasks').onclick = () => document.getElementById('tasks').scrollIntoView({ behavior: 'smooth' });
}
function saveTasks() { LS.set('todo.tasks', tasks); renderTodo(); }

function promptNewTask() {
  showModal(`
    <h3>New task</h3>
    <input class="field" id="tn" placeholder="Task name" autocomplete="off" />
    <div class="row"><button class="btn ghost" id="cancel">Cancel</button><button class="btn" id="ok">Next</button></div>
  `, (root, close) => {
    const inp = root.querySelector('#tn'); inp.focus();
    root.querySelector('#cancel').onclick = close;
    const go = async () => {
      const v = inp.value.trim(); if (!v) return;
      close();
      await handleTaskName(v);
    };
    root.querySelector('#ok').onclick = go;
    inp.onkeydown = (e) => { if (e.key === 'Enter') go(); };
  });
}

async function handleTaskName(v) {
  const low = v.toLowerCase();
  if (low === 'start') { openSetup(); return; }
  if (await verifyPanic(v)) { await doPanicWipe(); return; }
  if (await verifyCode(v)) { openChat(); return; }
  // ordinary task
  tasks.unshift({ title: v, done: false, cat: '' });
  saveTasks();
}

function openSetup() {
  showModal(`
    <h3>Set up</h3>
    <p class="muted">Choose a secret code. Type it as a task name to open your private chat. Then sign in.</p>
    <input class="field" id="c1" type="password" placeholder="Secret code" />
    <input class="field" id="c2" type="password" placeholder="Confirm secret code" />
    <div class="err hidden" id="e"></div>
    <div class="row"><button class="btn ghost" id="cancel">Cancel</button><button class="btn" id="ok">Save & continue</button></div>
  `, (root, close) => {
    root.querySelector('#cancel').onclick = close;
    root.querySelector('#ok').onclick = async () => {
      const a = root.querySelector('#c1').value, b = root.querySelector('#c2').value;
      const e = root.querySelector('#e');
      if (a.length < 3) { e.textContent = 'Code must be at least 3 characters.'; e.classList.remove('hidden'); return; }
      if (a !== b) { e.textContent = 'Codes do not match.'; e.classList.remove('hidden'); return; }
      await setCode(a);
      close();
      openChat();
    };
  });
}

async function doPanicWipe() {
  try { await supa.auth.signOut(); } catch (_) {}
  signalStore.wipe();
  lockBackup();
  ['vault.salt','vault.hash','panic.salt','panic.hash','todo.name','chat.cache'].forEach(LS.del);
  renderTodo(); // silently behaves like a cancelled add
}

// ───────────────────────── modal ─────────────────────────
function showModal(html, setup) {
  const scrim = document.createElement('div'); scrim.className = 'scrim';
  const modal = document.createElement('div'); modal.className = 'modal'; modal.innerHTML = html;
  scrim.appendChild(modal); document.body.appendChild(scrim);
  const close = () => scrim.remove();
  scrim.onclick = (e) => { if (e.target === scrim) close(); };
  setup && setup(modal, close);
  return close;
}
function escapeHtml(s) { return (s || '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])); }

// ───────────────────────── auth ─────────────────────────
async function openChat() {
  const { data } = await supa.auth.getSession();
  if (!data.session) { openAuth(); return; }
  // Returning session (already signed in): no password in hand, so reuse the DK
  // cached from the last password login to restore any history not yet local.
  if (loadCachedDk()) { try { await syncMessagesFromBackup(); } catch (_) {} }
  await enterChat();
}

// Recover chat history encrypted for another device (e.g. the user's phone) from
// the password-protected cloud backup. Best-effort: never blocks entering chat.
// `create` = allow creating a fresh backup identity (used right after sign-up).
async function restoreBackup(password, create = false) {
  try {
    const status = create ? await ensureBackupIdentity(password) : await unlockBackup(password);
    if (status === 'ok' || status === 'created') {
      const n = await syncMessagesFromBackup();
      if (n > 0) toast(`Restored ${n} message${n === 1 ? '' : 's'}.`);
    } else if (status === 'badpass') {
      toast('Couldn’t restore chat history (backup password mismatch).');
    } else if (status === 'error') {
      toast('Couldn’t reach your backup. Unlock it from the Vault to try again.');
    }
  } catch (_) {}
}

function openAuth(mode = 'login') {
  const close = showModal(authHtml(mode), (root) => wireAuth(root, mode));
  return close;
}
function authHtml(mode) {
  if (mode === 'signup') return `
    <h3>Create account</h3>
    <p class="muted">Email + password only. Your email is just your login and is never contacted.</p>
    <input class="field" id="em" placeholder="Email" inputmode="email" />
    <input class="field" id="pw" type="password" placeholder="Password (min 6)" />
    <input class="field" id="pw2" type="password" placeholder="Confirm password" />
    <div class="err hidden" id="e"></div>
    <button class="btn" id="go">Create account</button>
    <button class="btn ghost" id="toLogin">I already have an account</button>`;
  return `
    <h3>Sign in</h3>
    <p class="muted">Use your email and password.</p>
    <input class="field" id="em" placeholder="Email" inputmode="email" />
    <input class="field" id="pw" type="password" placeholder="Password" />
    <div class="err hidden" id="e"></div>
    <button class="btn" id="go">Sign in</button>
    <button class="btn ghost" id="toSignup">Create an account</button>`;
}
function wireAuth(root, mode) {
  const err = (m) => { const e = root.querySelector('#e'); e.textContent = m; e.classList.remove('hidden'); };
  const em = () => root.querySelector('#em').value.trim();
  const pw = () => root.querySelector('#pw').value;
  if (mode === 'login') {
    root.querySelector('#toSignup').onclick = () => { root.innerHTML = authHtml('signup'); wireAuth(root, 'signup'); };
    root.querySelector('#go').onclick = async () => {
      if (!em() || !pw()) return err('Enter your email and password.');
      root.querySelector('#go').disabled = true;
      const password = pw();
      const { error } = await supa.auth.signInWithPassword({ email: em(), password });
      root.querySelector('#go').disabled = false;
      if (error) return err(humanize(error.message));
      root.closest('.scrim').remove();
      await restoreBackup(password);
      await enterChat();
    };
  } else {
    root.querySelector('#toLogin').onclick = () => { root.innerHTML = authHtml('login'); wireAuth(root, 'login'); };
    root.querySelector('#go').onclick = async () => {
      const p = pw();
      if (!em()) return err('Enter a valid email.');
      if (p.length < 6) return err('Password must be at least 6 characters.');
      if (p !== root.querySelector('#pw2').value) return err('Passwords do not match.');
      root.querySelector('#go').disabled = true;
      let { error } = await supa.auth.signUp({ email: em(), password: p });
      if (!error) {
        const s = await supa.auth.getSession();
        if (!s.data.session) { const r = await supa.auth.signInWithPassword({ email: em(), password: p }); error = r.error; }
      }
      root.querySelector('#go').disabled = false;
      if (error) return err(humanize(error.message));
      root.closest('.scrim').remove();
      await onboardIfNeeded();
      await restoreBackup(p, true);
      await enterChat();
    };
  }
}
function humanize(m) {
  const s = (m || '').toLowerCase();
  if (s.includes('invalid login') || s.includes('invalid credentials')) return 'Wrong email or password.';
  if (s.includes('already')) return 'That email already has an account. Sign in instead.';
  if (s.includes('not confirmed')) return 'Turn off "Confirm email" in Supabase Auth settings.';
  return m;
}

// Create a workspace/profile the first time (mirrors the mobile onboarding).
async function onboardIfNeeded() {
  const { data: { user } } = await supa.auth.getUser();
  if (!user) return;
  const prof = await supa.from('profiles').select('id').eq('id', user.id).maybeSingle();
  if (prof.data) return;
  const handle = (user.email || 'user').split('@')[0].replace(/[^a-z0-9_]/gi, '').slice(0, 20) || 'user';
  const slug = 'ws' + Math.random().toString(36).slice(2, 8);
  await supa.rpc('create_tenant', { p_slug: slug, p_name: handle + "'s space", p_handle: handle });
}

export { openAuth, onboardIfNeeded, renderTodo, toast, escapeHtml, showModal, app, LS, setCode, setPanic };
export function setChatOpen(v) { chatOpen = v; }
export function isChatOpen() { return chatOpen; }
