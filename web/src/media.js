import _sodium from 'libsodium-wrappers';
import { supa, currentTenantId } from './supa.js';
import { b64 } from './signal.js';

let sodium = null;
async function ready() { if (!sodium) { await _sodium.ready; sodium = _sodium; } return sodium; }

const MEDIA_BUCKET = 'media';

// Matches the mobile app's E2EService.encryptMedia: XChaCha20-Poly1305 (IETF), with the key,
// 24-byte nonce and 16-byte Poly1305 tag carried (base64) inside the E2E message.
export async function encryptMedia(bytes) {
  const s = await ready();
  const key = s.crypto_aead_xchacha20poly1305_ietf_keygen();
  const nonce = s.randombytes_buf(s.crypto_aead_xchacha20poly1305_ietf_NPUBBYTES);
  const { ciphertext, mac } = s.crypto_aead_xchacha20poly1305_ietf_encrypt_detached(
    new Uint8Array(bytes), null, null, nonce, key);
  const keymat = JSON.stringify({ k: b64.enc(key.buffer), n: b64.enc(nonce.buffer), m: b64.enc(mac.buffer) });
  return { cipher: ciphertext, keymat };
}

export async function decryptMedia(cipher, keymat) {
  const s = await ready();
  const j = JSON.parse(keymat);
  const key = new Uint8Array(b64.dec(j.k));
  const nonce = new Uint8Array(b64.dec(j.n));
  const mac = new Uint8Array(b64.dec(j.m));
  return s.crypto_aead_xchacha20poly1305_ietf_decrypt_detached(
    null, new Uint8Array(cipher), mac, null, nonce, key);
}

// Upload encrypted bytes to the shared media bucket; returns the storage path.
export async function uploadMedia(conversationId, cipher) {
  const tenant = await currentTenantId();
  const path = `${tenant}/${conversationId}/${Date.now()}_${Math.random().toString(36).slice(2, 8)}.bin`;
  const { error } = await supa.storage.from(MEDIA_BUCKET).upload(path, new Blob([cipher]), {
    contentType: 'application/octet-stream', upsert: false,
  });
  if (error) throw error;
  return path;
}

const _cache = new Map();
export async function fetchMedia(path, keymat, bucket = MEDIA_BUCKET) {
  if (_cache.has(path)) return _cache.get(path);
  const { data, error } = await supa.storage.from(bucket).download(path);
  if (error) throw error;
  const cipher = new Uint8Array(await data.arrayBuffer());
  const plain = await decryptMedia(cipher, keymat);
  _cache.set(path, plain);
  return plain;
}

export function mimeFor(name, kind) {
  const ext = (name.split('.').pop() || '').toLowerCase();
  const map = { jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', gif: 'image/gif', webp: 'image/webp',
    bmp: 'image/bmp', heic: 'image/heic', mp4: 'video/mp4', m4v: 'video/mp4', webm: 'video/webm',
    mov: 'video/quicktime', mkv: 'video/x-matroska', '3gp': 'video/3gpp', avi: 'video/x-msvideo',
    pdf: 'application/pdf', txt: 'text/plain' };
  // Vault items without a usable extension still know what they are.
  const byKind = { image: 'image/jpeg', video: 'video/mp4' };
  return map[ext] || byKind[kind] || 'application/octet-stream';
}
export const isImage = (t) => (t || '').startsWith('image/');
export const isVideo = (t) => (t || '').startsWith('video/');
