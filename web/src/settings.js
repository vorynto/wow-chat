import { supa } from './supa.js';
import { escapeHtml, toast, showModal, renderTodo, setCode, setPanic, LS } from './app.js';
import { store as signalStore } from './signal.js';
import { avatarNode, avatarFor, setMyAvatar, encodeAvatarFile, myUserId, primeAvatar } from './avatar.js';
import { rewrapBackup, lockBackup } from './backup.js';
import { pickFile } from './privacy.js';

// Web port of the mobile Privacy/Settings screen: profile photo + name, visibility,
// disappearing messages, workspace members, and access controls (secret code, login
// password, panic code, sign out). Rendered as a full-screen overlay (.chat) so the
// privacy snap-back tears it down with everything else.

const DEFAULTS = {
  last_seen_visible: false, read_receipts: false, typing_indicators: false,
  profile_photo_scope: 'contacts', default_msg_ttl_sec: 0,
};

async function loadSettings(uid) {
  try {
    const { data } = await supa.from('privacy_settings').select().eq('user_id', uid).maybeSingle();
    return { ...DEFAULTS, ...(data || {}) };
  } catch (_) { return { ...DEFAULTS }; }
}

async function saveSettings(uid, patch) {
  try {
    const tenant = (await supa.rpc('current_tenant_id')).data;
    if (!tenant) return;
    const { error } = await supa.from('privacy_settings').upsert({ user_id: uid, tenant_id: tenant, ...patch });
    if (error) throw error;
  } catch (e) { toast('Couldn’t save setting'); }
}

export async function openSettings(onBack) {
  const uid = await myUserId();
  const root = document.createElement('div'); root.className = 'chat';
  root.innerHTML = `
    <div class="bar"><button class="back" id="back">‹</button><div class="title">Settings</div></div>
    <div class="list set" id="body"><div class="center">Loading…</div></div>`;
  document.body.appendChild(root);
  document.querySelectorAll('.chat').forEach((n) => { if (n !== root) n.remove(); });
  root.querySelector('#back').onclick = () => { root.remove(); onBack && onBack(); };

  const body = root.querySelector('#body');
  const [prof, s] = await Promise.all([
    (async () => { try { const { data } = await supa.from('profiles').select('handle, display_name').eq('id', uid).maybeSingle(); return data || {}; } catch (_) { return {}; } })(),
    loadSettings(uid),
  ]);
  body.innerHTML = '';

  // ── Profile ───────────────────────────────────────────────────────────────
  body.appendChild(section('Profile'));
  const prow = document.createElement('div'); prow.className = 'srow';
  let av = avatarNode(uid, prof.handle || '?', 56);
  const pinfo = document.createElement('div'); pinfo.style.flex = '1';
  pinfo.innerHTML = `<div class="nm">${escapeHtml(prof.display_name || prof.handle || 'You')}</div>
    <div class="pv">@${escapeHtml(prof.handle || 'you')}</div>`;
  const pbtns = document.createElement('div'); pbtns.style.cssText = 'display:flex;gap:6px';
  const changeBtn = pill('Change photo');
  const removeBtn = pill('Remove', true);
  const fileIn = document.createElement('input'); fileIn.type = 'file'; fileIn.accept = 'image/*'; fileIn.style.display = 'none';
  changeBtn.onclick = () => pickFile(fileIn);
  fileIn.onchange = async () => {
    const f = fileIn.files && fileIn.files[0]; fileIn.value = '';
    if (!f) return;
    toast('Updating photo…');
    try {
      const b64 = await encodeAvatarFile(f);
      await setMyAvatar(b64);
      const fresh = avatarNode(uid, prof.handle || '?', 56);
      av.replaceWith(fresh); av = fresh;
      toast('Profile photo updated');
    } catch (e) { toast('Could not set photo'); }
  };
  removeBtn.onclick = async () => {
    try { await setMyAvatar(null); primeAvatar(uid, ''); const fresh = avatarNode(uid, prof.handle || '?', 56); av.replaceWith(fresh); av = fresh; toast('Photo removed'); }
    catch (_) { toast('Could not remove photo'); }
  };
  pbtns.appendChild(changeBtn); pbtns.appendChild(removeBtn);
  prow.appendChild(av); prow.appendChild(pinfo); prow.appendChild(pbtns); prow.appendChild(fileIn);
  body.appendChild(prow);

  body.appendChild(actionRow('Display name', prof.display_name || 'Not set', async () => {
    const name = await promptText('Display name', 'Your name', prof.display_name || '');
    if (name == null) return;
    try {
      const { error } = await supa.from('profiles').update({ display_name: name || null }).eq('id', uid);
      if (error) throw error;
      prof.display_name = name;
      pinfo.querySelector('.nm').textContent = name || prof.handle || 'You';
      toast('Name updated');
    } catch (_) { toast('Could not update name'); }
  }));

  // ── Visibility ──────────────────────────────────────────────────────────────
  body.appendChild(section('Visibility'));
  body.appendChild(toggleRow('Last seen', 'Let others see when you were online', s.last_seen_visible,
    (v) => { s.last_seen_visible = v; saveSettings(uid, { last_seen_visible: v }); }));
  body.appendChild(toggleRow('Read receipts', '', s.read_receipts,
    (v) => { s.read_receipts = v; saveSettings(uid, { read_receipts: v }); }));
  body.appendChild(toggleRow('Typing indicators', '', s.typing_indicators,
    (v) => { s.typing_indicators = v; saveSettings(uid, { typing_indicators: v }); }));
  body.appendChild(selectRow('Profile photo visible to', s.profile_photo_scope,
    [['everyone', 'Everyone'], ['contacts', 'Contacts'], ['nobody', 'Nobody']],
    (v) => { s.profile_photo_scope = v; saveSettings(uid, { profile_photo_scope: v }); }));

  // ── Messages ──────────────────────────────────────────────────────────────
  body.appendChild(section('Messages'));
  body.appendChild(selectRow('Disappearing messages', String(s.default_msg_ttl_sec),
    [['0', 'Off'], ['3600', '1 hour'], ['86400', '1 day'], ['604800', '1 week']],
    (v) => { s.default_msg_ttl_sec = +v; saveSettings(uid, { default_msg_ttl_sec: +v }); }));

  // ── Workspace ───────────────────────────────────────────────────────────────
  body.appendChild(section('Workspace'));
  const memWrap = document.createElement('div');
  memWrap.className = 'srow'; memWrap.innerHTML = '<div class="pv">Loading members…</div>';
  body.appendChild(memWrap);
  (async () => {
    try {
      const { data: mem } = await supa.from('memberships').select('user_id, handle');
      memWrap.innerHTML = '';
      const title = document.createElement('div'); title.className = 'pv'; title.style.marginBottom = '6px';
      title.textContent = `${(mem || []).length} member${(mem || []).length === 1 ? '' : 's'} in your workspace`;
      memWrap.appendChild(title);
      for (const m of mem || []) {
        const r = document.createElement('div'); r.style.cssText = 'display:flex;align-items:center;gap:10px;padding:4px 0';
        r.appendChild(avatarNode(m.user_id, m.handle, 32));
        const nm = document.createElement('div'); nm.textContent = '@' + (m.handle || 'user') + (m.user_id === uid ? ' (you)' : '');
        r.appendChild(nm); memWrap.appendChild(r);
      }
    } catch (_) { memWrap.innerHTML = '<div class="pv">Couldn’t load members.</div>'; }
  })();

  // ── Access ──────────────────────────────────────────────────────────────────
  body.appendChild(section('Access'));
  body.appendChild(actionRow('Change secret code', 'Typed in the To-Do app to open chat', async () => {
    const code = await promptText('New secret code', 'Enter a new code', '', true);
    if (code && code.length >= 3) { await setCode(code); toast('Secret code updated'); }
    else if (code != null) toast('Code must be at least 3 characters.');
  }));
  body.appendChild(actionRow('Set / change login password', 'Used to sign in next time', async () => {
    const pw = await promptText('New login password', 'New password (min 6)', '', true);
    if (pw == null) return;
    if (pw.length < 6) { toast('Password must be at least 6 characters.'); return; }
    try {
      const { error } = await supa.auth.updateUser({ password: pw });
      if (error) { toast('Failed: ' + error.message); return; }
      // Keep the encrypted backup unlockable under the new password.
      const ok = await rewrapBackup(pw) || await rewrapBackup(pw);
      toast(ok ? 'Password updated' : 'Password changed, but your backup still uses the old one. Set the password again.');
    } catch (e) { toast('Failed: ' + (e.message || e)); }
  }));
  body.appendChild(actionRow('Set panic code', 'Typing it in the To-Do app wipes everything', async () => {
    const code = await promptText('Panic code (blank = off)', 'Panic code', '', true);
    if (code == null) return;
    await setPanic(code);
    toast(code ? 'Panic code set' : 'Panic code disabled');
  }));
  body.appendChild(actionRow('Lock now', 'Return to the To-Do screen', () => {
    document.querySelectorAll('.chat, .scrim').forEach((n) => n.remove());
    renderTodo();
  }));

  body.appendChild(section('Account'));
  body.appendChild(actionRow('Sign out', '', async () => {
    try { await supa.auth.signOut(); } catch (_) {}
    lockBackup();
    document.querySelectorAll('.chat, .scrim').forEach((n) => n.remove());
    renderTodo();
  }, true));
}

// ───────────────────────── small UI helpers ─────────────────────────
function section(t) {
  const d = document.createElement('div'); d.className = 'ssec'; d.textContent = t; return d;
}
function pill(label, ghost) {
  const b = document.createElement('button'); b.className = 'btn' + (ghost ? ' ghost' : '');
  b.style.cssText = 'width:auto;padding:7px 12px;font-size:13px;margin:0'; b.textContent = label; return b;
}
function actionRow(title, sub, onClick, danger) {
  const r = document.createElement('div'); r.className = 'srow tap';
  r.innerHTML = `<div style="flex:1"><div class="nm"${danger ? ' style="color:#ff6b6b"' : ''}>${escapeHtml(title)}</div>${sub ? `<div class="pv">${escapeHtml(sub)}</div>` : ''}</div><div class="chev">›</div>`;
  r.onclick = onClick; return r;
}
function toggleRow(title, sub, value, onChange) {
  const r = document.createElement('div'); r.className = 'srow';
  r.innerHTML = `<div style="flex:1"><div class="nm">${escapeHtml(title)}</div>${sub ? `<div class="pv">${escapeHtml(sub)}</div>` : ''}</div>`;
  const sw = document.createElement('button'); sw.className = 'sw' + (value ? ' on' : '');
  sw.innerHTML = '<span></span>';
  sw.onclick = () => { const nv = !sw.classList.contains('on'); sw.classList.toggle('on', nv); onChange(nv); };
  r.appendChild(sw); return r;
}
function selectRow(title, value, opts, onChange) {
  const r = document.createElement('div'); r.className = 'srow';
  r.innerHTML = `<div style="flex:1"><div class="nm">${escapeHtml(title)}</div></div>`;
  const sel = document.createElement('select'); sel.className = 'sel';
  for (const [v, label] of opts) { const o = document.createElement('option'); o.value = v; o.textContent = label; if (v === value) o.selected = true; sel.appendChild(o); }
  sel.onchange = () => onChange(sel.value);
  r.appendChild(sel); return r;
}
function promptText(heading, placeholder, initial = '', secret = false) {
  return new Promise((resolve) => {
    const close = showModal(
      `<h3>${escapeHtml(heading)}</h3>
       <input class="field" id="v" ${secret ? 'type="password"' : ''} placeholder="${escapeHtml(placeholder)}" />
       <div class="row"><button class="btn ghost" id="cancel">Cancel</button><button class="btn" id="ok">Save</button></div>`,
      (modal, done) => {
        const inp = modal.querySelector('#v'); inp.value = initial; inp.focus();
        let settled = false;
        const finish = (val) => { if (settled) return; settled = true; done(); resolve(val); };
        modal.querySelector('#cancel').onclick = () => finish(null);
        modal.querySelector('#ok').onclick = () => finish(inp.value.trim());
        inp.onkeydown = (e) => { if (e.key === 'Enter') finish(inp.value.trim()); };
      });
  });
}
