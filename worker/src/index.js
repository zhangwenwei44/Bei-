/**
 * AuroraMusic 授权服务（Cloudflare Worker）
 *
 * 信任根全部在服务端：Ed25519 私钥 + 主密钥 + 管理员口令哈希都只存在于 Worker Secret，
 * 客户端二进制里没有任何「能算出正确码 / 能签发凭证」的能力。静态 patch 客户端的
 * unsealed 开关只能让锁屏消失，拿不到服务端签名的凭证 = 播放/音源门禁拿不到放行数据。
 *
 * 端点：
 *   GET  /health              健康检查
 *   POST /activate  {d, c}    设备码 + 激活码 -> 签名凭证（credential）
 *   POST /verify    {t}       凭证 -> 验签/时效/撤销 -> {ok, until}
 *   POST /issue     {token,d} 管理员口令 + 设备码 -> 激活码（签发权在服务端）
 *
 * Secret：
 *   MASTER_KEY          历史授权码主密钥（与 App 旧 KeyMaterial.value 相同，兼容已发码）
 *   ISSUER_PRIVATE_KEY  Ed25519 私钥，PKCS8 DER 的 base64
 *   ADMIN_HASH          管理员口令加盐哈希（64 hex，与 AdminPasscode 同算法）
 *   REVOKED             （可选）逗号分隔的撤销设备码 / 凭证 nonce
 */

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET,POST,OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type',
  'Content-Type': 'application/json; charset=utf-8',
};

const enc = new TextEncoder();
const ADMIN_SALT = 'aurora.admin.gate.v1';
const CRED_TTL = 90 * 24 * 3600; // 凭证 90 天有效（期内可离线）

function json(obj, status = 200) {
  return new Response(JSON.stringify(obj), { status, headers: CORS });
}

function b64url(buf) {
  const b = new Uint8Array(buf);
  let s = '';
  for (const x of b) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function b64urlToBytes(str) {
  let s = str.replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4) s += '=';
  const raw = atob(s);
  const out = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
  return out;
}

function b64ToBytes(str) {
  const raw = atob(str.trim());
  const out = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
  return out;
}

async function sha256Hex(text) {
  const d = await crypto.subtle.digest('SHA-256', enc.encode(text));
  return [...new Uint8Array(d)].map((x) => x.toString(16).padStart(2, '0')).join('');
}

function normalizeCode(input) {
  return String(input || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
}

function normalizeDevice(input) {
  return String(input || '').trim().toUpperCase();
}

/**
 * 🔴 2026-11-27：设备码的所有等价写法。
 *
 * 事故：App 展示/上报的是带连字符的 UUID（7A3770CC-C30B-401C-B229-512184E3293A），
 * 而管理员在生成器里粘贴、或从群里复制时，常常变成不带连字符、带空格/换行、
 * 大小写不一的形式。旧实现 `normalizeDevice` 只做 trim+大写、连字符原样保留，
 * 于是「签发时用的设备码」和「激活时上报的设备码」不是同一个字符串，
 * SHA256 结果自然不同 → 用户输对码也永远 invalid code（「设备码无效」）。
 *
 * 现在：签发和激活都按**规范形**（只留 A-Z0-9）算码；同时为兼容已发出的旧码，
 * 激活时把几种等价写法都算一遍，命中任一即通过。
 */
function deviceVariants(input) {
  const raw = normalizeDevice(input);            // 大写 + trim，连字符原样保留（兼容旧码）
  const compact = raw.replace(/[^A-Z0-9]/g, ''); // 规范形：去掉连字符/空格/全角符号
  return [...new Set([compact, raw].filter(Boolean))];
}

// —— Ed25519 ——

async function importPrivate(env) {
  return crypto.subtle.importKey('pkcs8', b64ToBytes(env.ISSUER_PRIVATE_KEY),
    { name: 'Ed25519' }, false, ['sign']);
}

async function importPublic(env) {
  return crypto.subtle.importKey('raw', b64ToBytes(env.ISSUER_PUBLIC_KEY),
    { name: 'Ed25519' }, false, ['verify']);
}

async function signPayload(payloadB64, env) {
  const key = await importPrivate(env);
  const sig = await crypto.subtle.sign('Ed25519', key, enc.encode(payloadB64));
  return b64url(sig);
}

async function verifyPayload(payloadB64, sig, env) {
  try {
    const key = await importPublic(env);
    return await crypto.subtle.verify('Ed25519', key, b64urlToBytes(sig), enc.encode(payloadB64));
  } catch {
    return false;
  }
}

/** 激活码 = SHA256("MASTER_KEY|设备码") 前 16 位大写 —— 与 App 历史算法完全一致。 */
async function expectedCode(device, env) {
  const raw = `${env.MASTER_KEY}|${device}`;
  return (await sha256Hex(raw)).slice(0, 16).toUpperCase();
}

/**
 * 设备码规范化后应得的全部候选授权码（规范形 + 原来的带连字符写法）。
 * 兼容历史：老版本 App / 老式发码机用的是带连字符的 UUID，新码用规范形。
 */
async function expectedCodes(device, env) {
  const list = [];
  for (const variant of deviceVariants(device)) {
    list.push(await expectedCode(variant, env));
  }
  return list;
}

function isRevoked(value, env) {
  const list = (env.REVOKED || '').split(',').map((s) => s.trim().toUpperCase()).filter(Boolean);
  return list.includes(String(value || '').toUpperCase());
}

async function handle(request, env) {
  const url = new URL(request.url);
  const path = url.pathname;

  if (request.method === 'OPTIONS') return new Response(null, { headers: CORS });

  if (path === '/health') {
    return json({ ok: true, service: 'aurora-entitlement', ver: 1 });
  }

  if (path === '/issue' && request.method === 'POST') {
    // 管理员签发：口令哈希校验 + 设备码 -> 激活码
    const body = await request.json().catch(() => ({}));
    const token = normalizeCode(body.token);
    const device = normalizeDevice(body.d);
    if (!device) return json({ ok: false, err: 'missing device' }, 400);
    // 🔴 MASTER_KEY 没注入时，旧实现会拿字符串 "undefined" 去算码 ——
    //    签出来的码看起来是 16 位 hex，实际跟谁都对不上，排查起来极难。
    //    这里直接报配置错误。
    if (!env.MASTER_KEY) {
      return json({ ok: false, err: 'server misconfigured: MASTER_KEY missing' }, 500);
    }
    const digest = await sha256Hex(`${ADMIN_SALT}|${token}`);
    if (!env.ADMIN_HASH || digest !== env.ADMIN_HASH.toLowerCase()) {
      return json({ ok: false, err: 'forbidden' }, 403);
    }
    // 🔴 一律按规范形（无连字符）签发：管理员怎么粘贴（带不带连字符、大小写）
    //    都不会签出对不上的码。激活端两种写法都认，老码继续有效。
    const canonical = deviceVariants(device)[0];
    const code = await expectedCode(canonical, env);
    return json({ ok: true, d: device, dc: canonical, c: code });
  }

  if (path === '/activate' && request.method === 'POST') {
    const body = await request.json().catch(() => ({}));
    const device = normalizeDevice(body.d);
    const code = normalizeCode(body.c);
    if (!device || !code) return json({ ok: false, err: 'missing args' }, 400);
    if (!env.MASTER_KEY) {
      return json({ ok: false, err: 'server misconfigured: MASTER_KEY missing' }, 500);
    }
    if (isRevoked(device, env)) return json({ ok: false, err: 'revoked' }, 403);
    // 设备码的几种等价写法都算一遍，命中任一即通过（兼容已发出的旧码）
    const candidates = await expectedCodes(device, env);
    if (!candidates.includes(code)) return json({ ok: false, err: 'invalid code' }, 401);
    const now = Math.floor(Date.now() / 1000);
    const nonce = b64url(crypto.getRandomValues(new Uint8Array(12)));
    // 凭证里存规范形设备码：App 端比对也走规范化，带不带连字符都能对上
    const storedDevice = deviceVariants(device)[0];
    const payload = { v: 1, d: storedDevice, iat: now, exp: now + CRED_TTL, n: nonce };
    const payloadB64 = b64url(enc.encode(JSON.stringify(payload)));
    const sig = await signPayload(payloadB64, env);
    return json({ ok: true, credential: `${payloadB64}.${sig}` });
  }

  if (path === '/verify' && request.method === 'POST') {
    const body = await request.json().catch(() => ({}));
    const cred = String(body.t || '');
    const dot = cred.lastIndexOf('.');
    if (dot <= 0) return json({ ok: false, err: 'malformed' }, 400);
    const payloadB64 = cred.slice(0, dot);
    const sig = cred.slice(dot + 1);
    const validSig = await verifyPayload(payloadB64, sig, env);
    if (!validSig) return json({ ok: false, err: 'bad signature' }, 401);
    let payload;
    try {
      payload = JSON.parse(new TextDecoder().decode(b64urlToBytes(payloadB64)));
    } catch {
      return json({ ok: false, err: 'bad payload' }, 400);
    }
    const now = Math.floor(Date.now() / 1000);
    if (payload.v !== 1 || typeof payload.exp !== 'number' || payload.exp < now) {
      return json({ ok: false, err: 'expired' }, 401);
    }
    if (isRevoked(payload.d, env) || isRevoked(payload.n, env)) {
      return json({ ok: false, err: 'revoked' }, 403);
    }
    return json({ ok: true, until: payload.exp, d: payload.d });
  }

  return json({ ok: false, err: 'not found' }, 404);
}

export default {
  async fetch(request, env, ctx) {
    try {
      return await handle(request, env);
    } catch (e) {
      return json({ ok: false, err: 'internal', msg: String(e) }, 500);
    }
  },
};
