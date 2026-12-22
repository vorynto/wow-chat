import { supa } from './supa.js';
import { decryptFrom, peerDevice } from './signal.js';
import { LS, escapeHtml, toast, showModal } from './app.js';
import { fetchMedia, isImage, isVideo, mimeFor } from './media.js';
import { loadVaultBackup, unlockBackup, backupMessage, syncMessagesFromBackup } from './backup.js';
import { openViewer, saveFile } from './viewer.js';

const cacheObj = () => LS.get('chat.cache', {});
function putPlain(id, b) { const c = cacheObj(); c[id] = b; LS.set('chat.cache', c); }

const URL_RE = /((https?:\/\/|www\.)[^\s]+|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?:\/[^\s]*)?)/gi;
const TABS = ['Images', 'Videos', 'Documents', 'Links'];
const EMPTY = ['No images yet.', 'No videos yet.', 'No documents yet.', 'No links yet.'];

/**
 * The vault: everything the phone backed up, plus media and links from the chats.
 *   onBack()       – called when the user leaves it
 *   onSend(items)  – sends items to a chat
 *   pick           – choose-items mode (opened from a chat): tapping selects instead of opening
 * Items: { id, kind: 'image'|'video'|'document'|'link', name, mime, path, key, bucket, url }
 */
export async function openVault(me, { onBack, onSend, pick = false }) {
  const root = document.createElement('div'); root.className = 'chat';
  root.innerHTML = `
    <div class="bar"><button class="back" id="back">‹</button><div class="title">${pick ? 'Send from vault' : 'Vault'}</div>
      ${pick ? '<button class="btn" id="vsend" style="width:auto;margin:0;padding:7px 14px" disabled>Send</button>' : ''}</div>
    <div style="display:flex;gap:6px;padding:8px 12px;background:var(--chat-panel);overflow:auto">
      ${TABS.map((t, i) => `<button class="vtab" data-i="${i}" style="color:#fff;border:0;border-radius:16px;padding:6px 14px">${t}</button>`).join('')}
    </div>
    <div id="vnote"></div>
    <div class="list" id="vbody"><div class="center">Loading…</div></div>`;
  document.body.appendChild(root);
  const close = () => { root.remove(); onBack && onBack(); };
  root.querySelector('#back').onclick = close;

  const body = root.querySelector('#vbody');
  const tabs = [...root.querySelectorAll('.vtab')];
  const picked = new Map();
  const sendBtn = root.querySelector('#vsend');
  if (sendBtn) sendBtn.onclick = () => { const items = [...picked.values()]; root.remove(); onSend(items); };
  const ctx = {
    pick, picked, onSend,
    toggle(item, el) {
      if (picked.has(item.id)) picked.delete(item.id); else picked.set(item.id, item);
      el.classList.toggle('vpicked', picked.has(item.id));
      sendBtn.disabled = !picked.size;
      sendBtn.textContent = picked.size ? `Send (${picked.size})` : 'Send';
    },
  };

  let items = null;
  let tab = 0;
  const show = (i) => {
    tab = i;
    tabs.forEach((t, j) => (t.style.background = j === i ? '#7c4dff' : '#2a2640'));
    if (items) renderTab(body, i, items, ctx);
  };
  tabs.forEach((t) => (t.onclick = () => show(+t.dataset.i)));
  show(0);

  const load = async () => {
    const [backup, chats] = await Promise.allSettled([loadVaultBackup(), scanChats(me)]);
    if (!root.isConnected) return;
    const saved = backup.status === 'fulfilled' ? backup.value : [];
    items = await merge(saved || [], chats.status === 'fulfilled' ? chats.value : []);
    const box = root.querySelector('#vnote'); box.innerHTML = '';
    if (backup.status === 'rejected') note(box, 'Couldn’t load your vault backup.', 'Retry', load);
    else if (saved === null) {
      note(box, 'Your vault backup is locked in this browser.', 'Unlock', () => askPassword(load));
    }
    show(tab);
  };
  await load();
}

function note(box, text, action, onClick) {
  const el = document.createElement('div'); el.className = 'vnote';
  el.innerHTML = `<div style="flex:1">${escapeHtml(text)}</div><button class="btn">${escapeHtml(action)}</button>`;
  el.querySelector('button').onclick = onClick;
  box.appendChild(el);
}

function askPassword(onUnlocked) {
  showModal(`
    <h3>Unlock vault</h3>
    <p class="muted">Enter your login password to open your encrypted backup.</p>
    <input class="field" id="p" type="password" placeholder="Password" />
    <div class="err hidden" id="e"></div>
    <div class="row"><button class="btn ghost" id="cancel">Cancel</button><button class="btn" id="ok">Unlock</button></div>`,
  (modal, close) => {
    const inp = modal.querySelector('#p'), ok = modal.querySelector('#ok'), err = modal.querySelector('#e');
    inp.focus();
    modal.querySelector('#cancel').onclick = close;
    ok.onclick = async () => {
      ok.disabled = true;
      const status = await unlockBackup(inp.value);
      ok.disabled = false;
      if (status === 'ok') { close(); await syncMessagesFromBackup(); onUnlocked(); return; }
      err.textContent = {
        nobackup: 'This account has no backup yet. Sign in on your phone once to create it.',
        error: 'Couldn’t reach the server. Try again.',
      }[status] || 'That password doesn’t open your backup.';
      err.classList.remove('hidden');
    };
    inp.onkeydown = (e) => { if (e.key === 'Enter') ok.click(); };
  });
}

// ───────────────────────── data ─────────────────────────

async function urlHash(url) {
  const h = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(url)));
  return 'sha256:' + btoa(String.fromCharCode(...h));
}

// The phone copies chat media into the vault under `msg_<message id>`, so the backup and the
// chats overlap. The backup wins, including its record of what the user deleted.
async function merge(saved, chats) {
  const ids = new Set(saved.map((s) => s.id));
  const urls = new Set(saved.map((s) => s.url).filter(Boolean)); // deleted links: hashes
  const out = saved.filter((s) => !s.deleted).map((s) => ({
    id: s.id, kind: s.type, name: s.name, url: s.url, path: s.path, key: s.key, bucket: 'vault',
    mime: mimeFor(s.name, s.type),
  }));
  for (const c of chats) {
    if (ids.has(c.id)) continue;
    if (c.kind === 'link') {
      if (urls.has(c.url) || urls.has(await urlHash(c.url))) continue;
      urls.add(c.url);
    }
    out.push(c);
  }
  return out;
}

async function scanChats(me) {
  const out = [];
  const { data: convs, error } = await supa.from('conversations').select('id').order('created_at', { ascending: false });
  if (error) throw error;
  for (const c of convs || []) {
    const { data: members } = await supa.from('conversation_members').select('user_id').eq('conversation_id', c.id).neq('user_id', me);
    const peerId = members?.[0]?.user_id;
    const dev = peerId ? await peerDevice(peerId) : null;
    const { data: rows } = await supa.from('messages').select('id, sender_id, body_enc, media_path, created_at')
      .eq('conversation_id', c.id).order('created_at', { ascending: false }).limit(200);
    const cache = cacheObj();
    for (const r of rows || []) {
      let text = cache[r.id];
      if (text == null) {
        try { text = await decryptFrom(r.sender_id, dev, r.body_enc); putPlain(r.id, text); backupMessage(r.id, text); }
        catch (_) { continue; }
      }
      let content; try { content = JSON.parse(text); } catch (_) { content = { kind: 'text', text }; }
      if (content?.kind === 'media' && r.media_path && content.key) {
        if (content.fv && r.sender_id === me) continue; // I sent it out of the vault
        const mime = content.type || '';
        out.push({
          id: 'msg_' + r.id, kind: isImage(mime) ? 'image' : isVideo(mime) ? 'video' : 'document',
          name: content.name || 'file', mime, path: r.media_path, key: content.key, bucket: 'media',
        });
      } else if (content?.text) {
        for (const u of content.text.match(URL_RE) || []) {
          const url = u.replace(/[),.!?;:'"]+$/, '');
          out.push({ id: `link_${r.id}_${url}`, kind: 'link', name: url, url });
        }
      }
    }
  }
  return out;
}

/** Decrypted bytes of a vault item. */
export const vaultBytes = (item) => fetchMedia(item.path, item.key, item.bucket);

const _urls = new Map(); // item id -> object URL
async function objectUrl(item) {
  if (!_urls.has(item.id)) {
    _urls.set(item.id, URL.createObjectURL(new Blob([await vaultBytes(item)], { type: item.mime })));
  }
  return _urls.get(item.id);
}

// ───────────────────────── rendering ─────────────────────────

function renderTab(body, i, items, ctx) {
  body.innerHTML = '';
  const kind = ['image', 'video', 'document', 'link'][i];
  const mine = items.filter((it) => it.kind === kind);
  if (!mine.length) { body.innerHTML = `<div class="center">${EMPTY[i]}</div>`; return; }
  if (i < 2) renderGrid(body, mine, ctx); else renderRows(body, mine, ctx);
}

function renderGrid(body, items, ctx) {
  const grid = document.createElement('div'); grid.className = 'vgrid';
  // Photos are decrypted only as they scroll into view, a few at a time.
  const queue = []; let running = 0;
  const pump = () => {
    while (running < 4 && queue.length) {
      const [item, cell] = queue.shift(); running++;
      objectUrl(item).then((url) => {
        const img = document.createElement('img'); img.alt = item.name;
        img.onerror = () => { cell.textContent = '🖼'; cell.title = 'This browser can’t show ' + item.name; };
        img.src = url; cell.textContent = ''; cell.appendChild(img);
      }).catch(() => { cell.textContent = '⚠'; cell.title = 'Couldn’t load ' + item.name; })
        .finally(() => { running--; pump(); });
    }
  };
  const seen = new IntersectionObserver((entries) => {
    for (const e of entries) if (e.isIntersecting) { seen.unobserve(e.target); queue.push([e.target._item, e.target]); }
    pump();
  }, { root: body, rootMargin: '200px' });
  for (const item of items) {
    const cell = document.createElement('button'); cell.className = 'vcell'; cell._item = item;
    cell.setAttribute('aria-label', item.name || item.kind);
    cell.classList.toggle('vpicked', ctx.picked.has(item.id));
    if (item.kind === 'video') cell.textContent = '▶'; else seen.observe(cell);
    cell.onclick = async () => {
      if (ctx.pick) return ctx.toggle(item, cell);
      try {
        openViewer({ url: await objectUrl(item), name: item.name, video: item.kind === 'video', onSend: () => ctx.onSend([item]) });
      } catch (_) { toast('Couldn’t open this item'); }
    };
    grid.appendChild(cell);
  }
  body.appendChild(grid);
}

function renderRows(body, items, ctx) {
  for (const item of items) {
    const link = item.kind === 'link';
    const row = document.createElement('div'); row.className = 'conv'; row.style.position = 'relative';
    row.classList.toggle('vpicked', ctx.picked.has(item.id));
    row.innerHTML = `<div class="ava">${link ? '🔗' : '📄'}</div>
      <div style="flex:1;min-width:0"><div class="nm" style="word-break:break-word">${escapeHtml(item.name)}</div>
      ${link && item.url !== item.name ? `<div class="pv" style="word-break:break-all">${escapeHtml(item.url)}</div>` : ''}</div>`;
    row.onclick = async () => {
      if (ctx.pick) return ctx.toggle(item, row);
      if (link) { window.open(/^https?:\/\//i.test(item.url) ? item.url : 'https://' + item.url, '_blank', 'noopener'); return; }
      try { saveFile(await objectUrl(item), item.name); } catch (_) { toast('Couldn’t open this file'); }
    };
    if (!ctx.pick) {
      const send = document.createElement('button');
      send.className = 'btn ghost'; send.style.cssText = 'width:auto;margin:0;padding:6px 12px;font-size:13px'; send.textContent = 'Send';
      send.onclick = (e) => { e.stopPropagation(); ctx.onSend([item]); };
      row.appendChild(send);
    }
    body.appendChild(row);
  }
}
