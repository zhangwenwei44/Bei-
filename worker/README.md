# AuroraMusic 授权服务（Cloudflare Worker）

> 🔴 **2026-11-27 起已停用（仅保留备查）**：客户端授权全部改回**纯本地计算**
> （`ios/Sources/App/LicenseCode.swift`，码 = SHA256(密钥|设备码) 前 16 位），
> 不再有 `/activate` 请求、不再有凭证与续签，App 里也没有 `RemoteGate` / `GateConfig` 了。
> 本目录保留只是因为它的 `expectedCode` 算法与客户端一致，可以拿来做「批量发码」的离线工具；
> 若不需要，删掉整个 `worker/` 不影响打包。

服务端根治的核心：**签发能力全部在服务端**，App 本地没有算法、没有私钥。静态 patch 掉客户端的锁屏开关只能让界面出现，播放/下载会再次校验服务端签名凭证，破解版是空壳。而且服务端可以随时撤销凭证——这是纯客户端方案做不到的。

## 一、一次性部署（约 10 分钟）

### 1. 准备 Cloudflare 账号 + Node.js

```bash
cd worker
npm install -g wrangler
wrangler login          # 浏览器授权你的 Cloudflare 账号
```

### 2. 生成密钥对

```bash
node scripts/genkeys.mjs 5200134
```

它会打印两类值并写入 `worker/.secrets.local.json`（已被 gitignore，**绝不提交**）：

- Worker Secrets：`MASTER_KEY` / `ISSUER_PRIVATE_KEY` / `ISSUER_PUBLIC_KEY` / `ADMIN_HASH`
- iOS CI Secrets：`ENTITLEMENT_BASE_URL` / `ISSUER_PUBLIC_KEY`

Python 版本（无 node 时）见本文件末尾。

### 3. 部署 Worker

```bash
cd worker
wrangler secret put MASTER_KEY          # 粘贴 genkeys 输出的值
wrangler secret put ISSUER_PRIVATE_KEY
wrangler secret put ISSUER_PUBLIC_KEY
wrangler secret put ADMIN_HASH
wrangler secret put REVOKED             # 可留空直接回车
wrangler deploy
```

记下部署后的地址，形如 `https://aurora-entitlement.<你的账号>.workers.dev`。

### 4. 配置 GitHub Actions Secrets

在仓库 `Settings → Secrets and actions → Secrets → Actions` 新增：

- `ENTITLEMENT_BASE_URL` = 上一步的 Worker 地址（不要带结尾 `/`）
- `ISSUER_PUBLIC_KEY` = genkeys 输出的 `ISSUER_PUBLIC_KEY`

然后重新构建 App。构建时会把这两个值注入 `GateConfig.swift`。

## 二、日常使用

- **签码**：管理员在 App 内连点版本号 7 次进生成器 → 输入离线口令 `5200134` → 粘贴对方设备码 → 点「生成授权码」。码由服务端签发。
- **激活**：用户输码 → App 把「码 + 设备码」发给 Worker `/activate` → 服务端验码 → 签发 Ed25519 凭证 → App 存 Keychain。
- **离线**：凭证 90 天有效，期内无需联网（本地用公钥验签）。
- **撤销某台设备**：在 Worker Secret `REVOKED` 里加入该设备码（逗号分隔），重启生效；或改主密钥让所有旧凭证/码失效（全体重新激活）。

## 三、安全说明

- 私钥、主密钥、管理员口令哈希**只在 Worker Secret**，App 二进制里没有。
- 公钥可公开（只用于验签）。
- 历史激活码继续有效：`MASTER_KEY` 用的是原先的密钥，旧码拿到服务端照样能换凭证。
- 换 `ISSUER_PUBLIC_KEY`（密钥对）会让所有**已签发凭证**失效（需重新激活一次）；不要轻易换。
- 静态 patch 客户端无法伪造凭证：没有私钥就签不出服务端认可的凭证，而播放/下载门禁会验签。

## 四、端点

| 端点 | 鉴权 | 用途 |
| --- | --- | --- |
| `POST /activate` | 激活码 | `{d:设备码, c:激活码}` → `{credential}` |
| `POST /verify` | 凭证 | `{t:凭证}` → `{ok, until}`，撤销检查 |
| `POST /issue` | 管理员口令 | `{token:口令, d:设备码}` → `{c:激活码}` |
| `GET /health` | 无 | 健康检查 |

## 五、备用：无 Node 时用 Python 生成密钥

需要 `cryptography` 库：`pip install cryptography`。生成 Ed25519 私钥 PKCS8-DER-base64、公钥 raw-32B-base64，主密钥与管理哈希同 genkeys 脚本里的算法（`sha256("aurora.admin.gate.v1|5200134")`）。把值填进上面的 Secret 即可。
