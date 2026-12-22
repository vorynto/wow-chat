import _sodium from 'libsodium-wrappers';
import { supa } from './supa.js';
import { b64 } from './signal.js';
import { LS } from './app.js';

// ───────────────────────────────────────────────────────────────────────────
// Password-derived encrypted cloud backup — the web port of the mobile
// BackupService. Signal sessions are per-device, so this browser (a brand-new
// Signal device) can NOT decrypt messages that were encrypted for the user's
// phone — they render as "[sent]" / "[unable to decrypt]". Instead we recover
// the user's plaintext from the server backup, which every device shares.
//
// Envelope keys (identical to mobile):
//   • a random 32-byte data key (DK) encrypts every backup payload.
//   • DK is wrapped by a key (KEK) derived from the account password via
//     PBKDF2-HMAC-SHA256 (100k iterations, 256-bit) and stored server-side.
//   • Each blob is XChaCha20-Poly1305 (IETF): JSON { n:nonce, m:mac, c:cipher }.
// The server never sees DK or the password.
// ───────────────────────────────────────────────────────────────────────────

let sodium = null;
async function ready() { if (!sodium) { await _sodium.ready; sodium = _sodium; } return sodium; }

const DK_KEY = 'backup.dk'; // cached (base64) DK for this browser session
const VERIFY = 'mytodo-verify';
const PBKDF2_ITERS = 100000;

let _dk = null; // Uint8Array once unlocked
export function isUnlocked() { return _dk != null; }

export function lockBackup() {
  _dk = null;
  try { LS.del(DK_KEY); } catch (_) {}
}

// Restore a cached DK (so a reload doesn't need the password again).
export function loadCachedDk() {
  try {
    const v = LS.get(DK_KEY, null);
    if (v) _dk = new Uint8Array(b64.dec(v));
  } catch (_) {}
  return _dk != null;
}

function cacheDk(dk) {
  _dk = dk;
  try { LS.set(DK_KEY, b64.enc(dk.buffer)); } catch (_) {}
}

// KEK = PBKDF2-HMAC-SHA256(password, salt). WebCrypto has PBKDF2; libsodium does not.
async function kek(password, salt) {
  const material = await crypto.subtle.importKey(
    'raw', new TextEncoder().encode(password), 'PBKDF2', false, ['deriveBits']);
  const bits = await crypto.subtle.deriveBits(
    { name: 'PBKDF2', salt, iterations: PBKDF2_ITERS, hash: 'SHA-256' }, material, 256);
  return new Uint8Array(bits);
}

// Decrypt a { n, m, c } blob with a 32-byte key → Uint8Array plaintext.
async function decBlob(blob, key) {
  const s = await ready();
  const j = JSON.parse(blob);
  const nonce = new Uint8Array(b64.dec(j.n));
  const mac = new Uint8Array(b64.dec(j.m));
  const cipher = new Uint8Array(b64.dec(j.c));
  return s.crypto_aead_xchacha20poly1305_ietf_decrypt_detached(
    null, cipher, mac, null, nonce, key);
}

// Encrypt bytes with a 32-byte key → { n, m, c } JSON string (matches mobile _enc).
async function encBlob(bytes, key) {
  const s = await ready();
  const nonce = s.randombytes_buf(s.crypto_aead_xchacha20poly1305_ietf_NPUBBYTES);
  const { ciphertext, mac } = s.crypto_aead_xchacha20poly1305_ietf_encrypt_detached(
    new Uint8Array(bytes), null, null, nonce, key);
  return JSON.stringify({ n: b64.enc(nonce.buffer), m: b64.enc(mac.buffer), c: b64.enc(ciphertext.buffer) });
}

// Every row of one of my backup tables. The API caps a single response (1000 rows by default), so
// page through; otherwise older or newer entries silently go missing. Throws on error.
async function allRows(table, columns, key, userId) {
  const out = [];
  for (;;) {
    const { data, error } = await supa.from(table).select(columns)
      .eq('user_id', userId).order(key, { ascending: true }).range(out.length, out.length + 999);
    if (error) throw error;
    out.push(...data);
    if (!data.length) return out;
  }
}

/**
 * The user's vault as backed up by the phone, newest first, or null if the backup is locked here.
 * Each item: { id, deleted, type: 'image'|'video'|'document'|'link', name, url, key, path }.
 * `key` + `path` feed fetchMedia(path, key, 'vault'). Throws if the server can't be reached.
 */
export async function loadVaultBackup() {
  if (!_dk) return null;
  const { data: { user } } = await supa.auth.getUser();
  if (!user) return null;
  const rows = await allRows(
    'vault_backup', 'item_id, type, meta_enc, storage_path, created_at', 'item_id', user.id);
  const out = [];
  for (const r of rows) {
    try {
      const meta = JSON.parse(new TextDecoder().decode(await decBlob(r.meta_enc, _dk)));
      out.push({
        id: r.item_id, deleted: r.type === 'deleted', type: meta.type || r.type,
        name: meta.name || '', url: meta.url || '', key: meta.keymat, path: r.storage_path,
        at: r.created_at,
      });
    } catch (_) { /* skip an unreadable row */ }
  }
  return out.sort((a, b) => (a.at < b.at ? 1 : -1));
}

/**
 * Unlock the user's backup with their account password. Returns:
 *   'ok'       – DK recovered (history can now be restored)
 *   'nobackup' – this account has no backup identity yet (nothing to restore)
 *   'badpass'  – a backup exists but the password didn't unlock it
 *   'error'    – couldn't check (network/server problem); try again later
 * Never throws into the auth flow.
 */
export async function unlockBackup(password) {
  try {
    if (!password) return 'badpass';
    await ready();
    const { data: { user } } = await supa.auth.getUser();
    if (!user) return 'nobackup';
    const { data: row, error } = await supa
      .from('backup_keys').select('salt, wrapped_dk, verifier').eq('user_id', user.id).maybeSingle();
    // A failed lookup is NOT "no backup": treating it as one could replace the real key.
    if (error) return 'error';
    if (!row) return 'nobackup';

    const salt = new Uint8Array(b64.dec(row.salt));
    const k = await kek(password, salt);
    let dk;
    try {
      dk = await decBlob(row.wrapped_dk, k);
      const v = new TextDecoder().decode(await decBlob(row.verifier, dk));
      if (v !== VERIFY) return 'badpass';
    } catch (_) {
      return 'badpass';
    }
    cacheDk(dk);
    return 'ok';
  } catch (_) {
    return 'error';
  }
}

/**
 * Ensure a backup identity exists for this account, unlocking it with the
 * password. If none exists yet (e.g. an account created on the web), create one
 * so messages sent from here are backed up and future logins can read them.
 * Returns the same codes as unlockBackup, plus 'created'. Never throws.
 */
export async function ensureBackupIdentity(password) {
  const status = await unlockBackup(password);
  if (status !== 'nobackup') return status;
  try {
    if (!password) return 'nobackup';
    const s = await ready();
    const { data: { user } } = await supa.auth.getUser();
    if (!user) return 'nobackup';
    const salt = s.randombytes_buf(16);
    const dk = s.randombytes_buf(32);
    const k = await kek(password, salt);
    const wrapped = await encBlob(dk, k);
    const verifier = await encBlob(new TextEncoder().encode(VERIFY), dk);
    // insert, not upsert: overwriting an existing key would make the whole backup unreadable.
    const { error } = await supa.from('backup_keys').insert({
      user_id: user.id,
      salt: b64.enc(salt.buffer),
      wrapped_dk: wrapped,
      verifier,
    });
    if (error) return 'error';
    cacheDk(dk);
    return 'created';
  } catch (_) {
    return 'nobackup';
  }
}

/**
 * Pull every backed-up message that isn't already in the local plaintext cache
 * and write it there, so chat history is complete on this browser. Idempotent.
 * Returns the number of newly restored messages.
 */
export async function syncMessagesFromBackup() {
  if (!_dk) return 0;
  try {
    const { data: { user } } = await supa.auth.getUser();
    if (!user) return 0;
    const rows = await allRows('message_backup', 'message_id, body_enc', 'message_id', user.id);
    const cache = LS.get('chat.cache', {});
    let added = 0;
    for (const r of rows) {
      if (cache[r.message_id] != null) continue; // already readable locally
      try {
        cache[r.message_id] = new TextDecoder().decode(await decBlob(r.body_enc, _dk));
        added++;
      } catch (_) { /* skip undecryptable row */ }
    }
    if (added) LS.set('chat.cache', cache);
    return added;
  } catch (_) {
    return 0;
  }
}

/**
 * Re-wrap the current data key under a new password (keeps the same DK, so existing
 * backups stay readable). Call this right after the account password changes.
 * Mirrors mobile onPasswordChanged. Returns true on success.
 */
export async function rewrapBackup(newPassword) {
  try {
    if (!newPassword) return false;
    const s = await ready();
    const { data: { user } } = await supa.auth.getUser();
    if (!user) return false;
    if (!_dk) {
      // No key in hand — treat as first-time setup under the new password.
      const r = await ensureBackupIdentity(newPassword);
      return r === 'ok' || r === 'created';
    }
    const { data: row, error: readError } = await supa
      .from('backup_keys').select('salt').eq('user_id', user.id).maybeSingle();
    if (readError) return false;
    const salt = row ? new Uint8Array(b64.dec(row.salt)) : s.randombytes_buf(16);
    const k = await kek(newPassword, salt);
    const wrapped = await encBlob(_dk, k);
    const verifier = await encBlob(new TextEncoder().encode(VERIFY), _dk);
    const { error } = await supa.from('backup_keys').upsert({
      user_id: user.id, salt: b64.enc(salt.buffer), wrapped_dk: wrapped, verifier,
    });
    return !error;
  } catch (_) { return false; }
}

/**
 * Fetch + decrypt one backed-up message by id (caching the result), or null if it isn't
 * backed up yet. Recovers a message this browser couldn't Signal-decrypt because it was
 * encrypted for another of the user's devices (e.g. the phone).
 */
export async function fetchBackupMessage(messageId) {
  if (!_dk || !messageId) return null;
  try {
    const { data: { user } } = await supa.auth.getUser();
    if (!user) return null;
    const { data: row } = await supa
      .from('message_backup').select('body_enc').eq('user_id', user.id).eq('message_id', messageId).maybeSingle();
    if (!row) return null;
    const plain = new TextDecoder().decode(await decBlob(row.body_enc, _dk));
    try { const c = LS.get('chat.cache', {}); c[messageId] = plain; LS.set('chat.cache', c); } catch (_) {}
    return plain;
  } catch (_) { return null; }
}

/**
 * Back up one message's plaintext for this user (fire-and-forget), so future
 * logins on any device can read it. Mirrors mobile backupMessage.
 */
export async function backupMessage(messageId, plaintext) {
  if (!_dk) return;
  try {
    const { data: { user } } = await supa.auth.getUser();
    if (!user) return;
    const enc = await encBlob(new TextEncoder().encode(plaintext), _dk);
    await supa.from('message_backup').upsert({ user_id: user.id, message_id: messageId, body_enc: enc });
  } catch (_) {}
}
