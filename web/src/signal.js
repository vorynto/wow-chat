import {
  KeyHelper,
  SignalProtocolAddress,
  SessionBuilder,
  SessionCipher,
} from '@privacyresearch/libsignal-protocol-typescript';
import { supa, currentTenantId } from './supa.js';

// ───────────────────────── binary helpers ─────────────────────────
const b64 = {
  enc(buf) {
    const b = new Uint8Array(buf);
    let s = '';
    for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i]);
    return btoa(s);
  },
  dec(str) {
    const s = atob(str);
    const b = new Uint8Array(s.length);
    for (let i = 0; i < s.length; i++) b[i] = s.charCodeAt(i);
    return b.buffer;
  },
};
const binToBuf = (bin) => {
  const b = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) b[i] = bin.charCodeAt(i) & 0xff;
  return b.buffer;
};
const bufToBin = (buf) => {
  const b = new Uint8Array(buf);
  let s = '';
  for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i]);
  return s;
};
// A stable positive int device id from the random device string (local addressing only).
function devNum(deviceStr) {
  let h = 0;
  for (let i = 0; i < deviceStr.length; i++) h = (h * 31 + deviceStr.charCodeAt(i)) >>> 0;
  return (h % 2147483000) + 1;
}

// ───────────────────────── persistent store ─────────────────────────
const SKEY = 'mytodo.signal';
class Store {
  constructor() {
    this.m = {};
    try {
      const raw = localStorage.getItem(SKEY);
      if (raw) this.m = JSON.parse(raw);
    } catch (_) {}
  }
  _save() {
    try {
      localStorage.setItem(SKEY, JSON.stringify(this.m));
    } catch (_) {}
  }
  get(k) { return this.m[k]; }
  put(k, v) { this.m[k] = v; this._save(); }
  del(k) { delete this.m[k]; this._save(); }
  wipe() { this.m = {}; try { localStorage.removeItem(SKEY); } catch (_) {} }

  // identity / registration
  async getIdentityKeyPair() {
    const v = this.get('idKey');
    if (!v) return undefined;
    return { pubKey: b64.dec(v.pub), privKey: b64.dec(v.priv) };
  }
  async getLocalRegistrationId() { return this.get('regId'); }

  async isTrustedIdentity() { return true; } // TOFU; we don't block on identity change in v1
  async saveIdentity(identifier, identityKey) {
    const prev = this.get('ident.' + identifier);
    this.put('ident.' + identifier, b64.enc(identityKey));
    return prev !== undefined && prev !== b64.enc(identityKey);
  }
  async loadIdentityKey(identifier) {
    const v = this.get('ident.' + identifier);
    return v ? b64.dec(v) : undefined;
  }

  // prekeys
  async loadPreKey(id) {
    const v = this.get('pre.' + id);
    return v ? { pubKey: b64.dec(v.pub), privKey: b64.dec(v.priv) } : undefined;
  }
  async storePreKey(id, kp) { this.put('pre.' + id, { pub: b64.enc(kp.pubKey), priv: b64.enc(kp.privKey) }); }
  async removePreKey(id) { this.del('pre.' + id); }

  async loadSignedPreKey(id) {
    const v = this.get('spre.' + id);
    return v ? { pubKey: b64.dec(v.pub), privKey: b64.dec(v.priv) } : undefined;
  }
  async storeSignedPreKey(id, kp) { this.put('spre.' + id, { pub: b64.enc(kp.pubKey), priv: b64.enc(kp.privKey) }); }
  async removeSignedPreKey(id) { this.del('spre.' + id); }

  // sessions (SessionRecordType is a string in this lib)
  async loadSession(id) { return this.get('sess.' + id); }
  async storeSession(id, record) { this.put('sess.' + id, record); }
  async removeSession(id) { this.del('sess.' + id); }

  setIdentity(kp, regId) {
    this.put('idKey', { pub: b64.enc(kp.pubKey), priv: b64.enc(kp.privKey) });
    this.put('regId', regId);
  }
}

export const store = new Store();

// ───────────────────────── device id ─────────────────────────
export function deviceId() {
  let d = store.get('deviceId');
  if (!d) {
    const r = crypto.getRandomValues(new Uint8Array(16));
    d = b64.enc(r.buffer).replace(/=+$/, '');
    store.put('deviceId', d);
  }
  return d;
}

// ───────────────────────── registration ─────────────────────────
let _registered = false;
export async function ensureRegistered() {
  // Create identity if missing.
  let idKey = await store.getIdentityKeyPair();
  let regId = await store.getLocalRegistrationId();
  if (!idKey || regId == null) {
    const kp = await KeyHelper.generateIdentityKeyPair();
    regId = KeyHelper.generateRegistrationId();
    store.setIdentity(kp, regId);
    idKey = kp;
  }
  await _publishIfNeeded(idKey, regId);
  _registered = true;
}

async function _publishIfNeeded(idKey, regId) {
  const dev = deviceId();
  const { data: { user } } = await supa.auth.getUser();
  if (!user) return;
  const existing = await supa
    .from('device_keys')
    .select('id')
    .eq('user_id', user.id)
    .eq('device_id', dev)
    .maybeSingle();
  if (existing.data) return;

  const tenantId = await currentTenantId();
  if (!tenantId) return;

  const spkId = 1;
  const signed = await KeyHelper.generateSignedPreKey(idKey, spkId);
  await store.storeSignedPreKey(spkId, signed.keyPair);

  // Publish bundle in the SAME base64(serialize) format the mobile app uses.
  await supa.from('device_keys').upsert({
    tenant_id: tenantId,
    user_id: user.id,
    device_id: dev,
    registration_id: regId,
    identity_key: b64.enc(idKey.pubKey),
    signed_prekey_id: spkId,
    signed_prekey_pub: b64.enc(signed.keyPair.pubKey),
    signed_prekey_sig: b64.enc(signed.signature),
  });

  const start = (Date.now() % 700000) + 1;
  const rows = [];
  for (let i = 0; i < 60; i++) {
    const pk = await KeyHelper.generatePreKey(start + i);
    await store.storePreKey(pk.keyId, pk.keyPair);
    rows.push({
      tenant_id: tenantId,
      user_id: user.id,
      device_id: dev,
      prekey_id: pk.keyId,
      prekey_pub: b64.enc(pk.keyPair.pubKey),
    });
  }
  await supa.from('one_time_prekeys').insert(rows);
}

// ───────────────────────── sessions ─────────────────────────
async function _primaryDevice(userId) {
  const { data } = await supa
    .from('device_keys')
    .select('device_id')
    .eq('user_id', userId)
    .order('created_at', { ascending: false })
    .limit(1)
    .maybeSingle();
  return data?.device_id ?? null;
}

async function _buildSession(userId, deviceStr) {
  const addr = new SignalProtocolAddress(userId, devNum(deviceStr));
  const existing = await store.loadSession(addr.toString());
  if (existing) return addr;

  const { data: dk } = await supa
    .from('device_keys')
    .select('*')
    .eq('user_id', userId)
    .eq('device_id', deviceStr)
    .maybeSingle();
  if (!dk) throw new Error('no device keys for peer');

  // Consume one unused one-time prekey.
  const { data: otps } = await supa
    .from('one_time_prekeys')
    .select('id, prekey_id, prekey_pub')
    .eq('user_id', userId)
    .eq('device_id', deviceStr)
    .eq('consumed', false)
    .limit(1);
  let preKey;
  if (otps && otps.length) {
    preKey = { keyId: otps[0].prekey_id, publicKey: b64.dec(otps[0].prekey_pub) };
    await supa.from('one_time_prekeys').update({ consumed: true }).eq('id', otps[0].id);
  }

  const bundle = {
    identityKey: b64.dec(dk.identity_key),
    registrationId: dk.registration_id,
    signedPreKey: {
      keyId: dk.signed_prekey_id,
      publicKey: b64.dec(dk.signed_prekey_pub),
      signature: b64.dec(dk.signed_prekey_sig),
    },
    ...(preKey ? { preKey } : {}),
  };
  const builder = new SessionBuilder(store, addr);
  await builder.processPreKey(bundle);
  return addr;
}

/** Device id of the peer we should send to (their most recent registered device). */
export async function peerDevice(userId) {
  return _primaryDevice(userId);
}

// Every registered device id of a user, newest first (capped). Used for fan-out.
async function _devicesOf(userId, limit = 10) {
  const { data } = await supa
    .from('device_keys').select('device_id')
    .eq('user_id', userId).order('created_at', { ascending: false }).limit(limit);
  return (data || []).map((r) => r.device_id);
}

/**
 * Encrypt [plaintext] for EVERY device of the recipient and of my own other devices, so each
 * can read it natively. Returns a v2 envelope { v, s, e }: s = this device's id (so the reader
 * knows which session to use), e = { deviceId: { t, b } } — one Double-Ratchet ciphertext per
 * device. Matches the mobile app's format. [deviceStr] is a last-resort fallback target.
 */
export async function encryptFor(userId, deviceStr, plaintext) {
  const myDev = deviceId();
  let meId = null;
  try { const { data: { user } } = await supa.auth.getUser(); meId = user?.id || null; } catch (_) {}

  const targets = [];
  const seen = new Set();
  const add = (uid, dev) => { if (uid === meId && dev === myDev) return; if (!seen.has(dev)) { seen.add(dev); targets.push([uid, dev]); } };
  try { for (const d of await _devicesOf(userId)) add(userId, d); } catch (_) {}
  if (meId) { try { for (const d of await _devicesOf(meId)) add(meId, d); } catch (_) {} }

  const e = {};
  for (const [uid, dev] of targets) {
    try {
      const addr = await _buildSession(uid, dev);
      const cipher = new SessionCipher(store, addr);
      const msg = await cipher.encrypt(new TextEncoder().encode(plaintext).buffer);
      e[dev] = { t: msg.type, b: btoa(msg.body) };
    } catch (_) { /* skip an unreachable device */ }
  }
  if (Object.keys(e).length === 0) {
    const addr = await _buildSession(userId, deviceStr);
    const cipher = new SessionCipher(store, addr);
    const msg = await cipher.encrypt(new TextEncoder().encode(plaintext).buffer);
    e[deviceStr] = { t: msg.type, b: btoa(msg.body) };
  }
  return JSON.stringify({ v: 2, s: myDev, e });
}

/**
 * Decrypt an envelope. [senderUserId] is the message's sender. Handles both the v2 multi-device
 * format (pick the copy for this device; the sender device id comes from the envelope) and the
 * legacy single-envelope format (sender device = [deviceStr]).
 */
export async function decryptFrom(senderUserId, deviceStr, envelope) {
  const myDev = deviceId();
  const j = JSON.parse(envelope);
  let env, senderDev;
  if (j && j.v === 2) {
    senderDev = j.s;
    env = (j.e && j.e[myDev]) ? j.e[myDev] : null;
    if (!env || !senderDev) throw new Error('message not addressed to this device');
  } else {
    env = j; senderDev = deviceStr; // legacy
  }
  const addr = new SignalProtocolAddress(senderUserId, devNum(senderDev));
  const cipher = new SessionCipher(store, addr);
  const buf = binToBuf(atob(env.b));
  let plain;
  if (env.t === 3) {
    plain = await cipher.decryptPreKeyWhisperMessage(buf, 'binary');
  } else {
    plain = await cipher.decryptWhisperMessage(buf, 'binary');
  }
  return new TextDecoder().decode(new Uint8Array(plain));
}

export { b64, bufToBin };
