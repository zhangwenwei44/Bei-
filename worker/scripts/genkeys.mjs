/**
 * 一次性生成部署 Worker 所需的全部密钥/配置值。
 * 运行：node worker/scripts/genkeys.mjs [管理员口令]
 *
 * 输出：
 *  - 终端打印需要填进 Cloudflare Worker 的 secret（MASTER_KEY / ISSUER_PRIVATE_KEY /
 *    ISSUER_PUBLIC_KEY / ADMIN_HASH）以及填进 iOS CI 的 Secret（ENTITLEMENT_BASE_URL /
 *    ISSUER_PUBLIC_KEY / ENTITLEMENT_MASTER_KEY）。
 *  - 同时写一份 worker/.secrets.local.json（已在 .gitignore，勿提交）。
 */
import { webcrypto, generateKeyPairSync, createHash, randomBytes } from 'node:crypto';
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const __dir = dirname(fileURLToPath(import.meta.url));
const adminPasscode = process.argv[2] || '5200134';

// —— Ed25519 密钥对 ——
// 私钥 PKCS8 DER -> base64（Worker crypto.subtle.importKey 用）
// 公钥 raw 32 字节 -> base64（App CryptoKit Curve25519.PublicKey(rawRepresentation:) 用）
const { publicKey, privateKey } = generateKeyPairSync('ed25519');
const privPkcs8 = privateKey.export({ type: 'pkcs8', format: 'der' });
const pubSpki = publicKey.export({ type: 'spki', format: 'der' });
// SPKI DER 的最后 32 字节就是 raw public key
const pubRaw = pubSpki.subarray(pubSpki.length - 32);

const ISSUER_PRIVATE_KEY = privPkcs8.toString('base64');
const ISSUER_PUBLIC_KEY = pubRaw.toString('base64');

// —— 主密钥（授权码算法）：沿用历史密钥，保证已发放的码继续有效 ——
const MASTER_KEY = 'f2a616a64ed2f1865e21c8dac03c000116ce5aedbcbeea86cbe23f6f379d3420';

// —— 管理员口令哈希：与 AdminPasscode.swift 同算法 sha256("aurora.admin.gate.v1|<归一化口令>") ——
const normalized = adminPasscode.toUpperCase().replace(/[^A-Z0-9]/g, '');
const ADMIN_HASH = createHash('sha256').update(`aurora.admin.gate.v1|${normalized}`).digest('hex');

// —— App 内置校验盐：把历史主密钥也下发给 App 仅用于「本地预校验」是不行的（等于泄露算法）。
//     这里 App 不存主密钥，只存 Worker URL + 公钥。 ——
const out = { MASTER_KEY, ISSUER_PRIVATE_KEY, ISSUER_PUBLIC_KEY, ADMIN_HASH };
const localPath = join(__dir, '..', '.secrets.local.json');
writeFileSync(localPath, JSON.stringify(out, null, 2) + '\n', { mode: 0o600 });

console.log('===== Cloudflare Worker Secrets（wrangler secret put <NAME>，逐条粘贴）=====');
for (const [k, v] of Object.entries(out)) console.log(`${k}=${v}`);
console.log('\n===== iOS CI Repository Secrets（Settings → Secrets → Actions）=====');
console.log(`ENTITLEMENT_BASE_URL=<你的 Worker 地址，例如 https://aurora-entitlement.xxx.workers.dev>`);
console.log(`ISSUER_PUBLIC_KEY=${ISSUER_PUBLIC_KEY}`);
console.log('\n已写入 worker/.secrets.local.json（勿提交）。');
console.log('提示：换公钥 = 所有旧凭证失效（需重新激活）；换主密钥 = 所有历史激活码失效。');
