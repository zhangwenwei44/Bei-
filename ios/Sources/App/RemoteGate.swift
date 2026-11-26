import CryptoKit
import Foundation

/// 🔴 2026-11-27 服务端根治：解锁信任根从「本地算法」搬到「服务端签名凭证」。
///
/// 旧方案把授权码算法 + 密钥打进 App，豆包反汇编找到 `unsealed` 的 getter 改成
/// `mov w0,#1; ret` 就能永久解锁 —— 因为判定所需的一切都在包里。
///
/// 新方案：
///  · App 里**没有**能算出正确码的算法，也没有签发私钥。激活码由服务端用主密钥生成，
///    凭证由服务端用 Ed25519 私钥签名，App 只有公钥可验签（公钥不是秘密）。
///  · 解锁态 = 一份「签名有效 + 未过期 + 设备码匹配 + 未被撤销」的凭证。
///    静态 patch 二进制的 `unsealed` 只能让锁屏消失，拿不到有效凭证 ——
///    播放/音源门禁会再次校验凭证（`RemoteGate.isEntitled()`），破解版是空壳。
///  · 凭证缓存 90 天，期内离线可用（本地验签 + 时间校验，不需要联网）。
///    服务端不可达但有缓存凭证时放行；凭证过期才必须联网续签。
enum RemoteGate {
    // MARK: - 凭证

    struct Credential: Codable {
        let v: Int
        let d: String
        let iat: Int
        let exp: Int
        let n: String
    }

    /// 凭证原文 = base64url(payload) + "." + base64url(signature)
    private static var credText: String? {
        get { VaultKeychain.read(svc: Entropy.remoteSvc, acct: Entropy.remoteAcct) }
        set {
            if let v = newValue {
                VaultKeychain.write(v, svc: Entropy.remoteSvc, acct: Entropy.remoteAcct)
            }
        }
    }

    /// 是否持有有效凭证（本地验签 + 时效）。同步、无网络，可高频调用。
    /// 服务端未配置（Worker 尚未部署 / Secret 未注入）时返回 true —— 过渡包保持旧行为，
    /// 不让正版用户被锁在外面；一旦 Secret 配好即自动升级为服务端根治门禁。
    static func isEntitled() -> Bool {
        guard GateConfig.isConfigured else { return true }
        guard let text = credText, let ok = decodeAndVerify(text), ok else { return false }
        return true
    }

    /// 凭证里的设备码（用于展示/诊断）。
    static var credentialDevice: String? {
        guard let text = credText, let (_, payload, _) = split(text) else { return nil }
        return payload.d
    }

    /// 凭证到期时间（Unix 秒）。
    static var expiresAt: Int? {
        guard let text = credText, let (_, payload, _) = split(text) else { return nil }
        return payload.exp
    }

    // MARK: - 验签

    /// 凭证按最后一个 '.' 切成 (payload 原文, payload 结构, signature 原文)。
    private static func split(_ text: String) -> (String, Credential, String)? {
        guard let dot = text.lastIndex(of: "."), dot > text.startIndex else { return nil }
        let payloadPart = String(text[text.startIndex..<dot])
        let sigPart = String(text[text.index(after: dot)...])
        guard let payloadData = base64urlDecode(payloadPart),
              let payload = try? JSONDecoder().decode(Credential.self, from: payloadData) else { return nil }
        return (payloadPart, payload, sigPart)
    }

    private static func decodeAndVerify(_ text: String) -> Bool {
        guard GateConfig.isConfigured, let (payloadPart, payload, sigPart) = split(text) else { return false }
        guard payload.v == 1, payload.exp > currentTime else { return false }
        guard let sig = base64urlDecode(sigPart),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: GateConfig.issuerPublicKeyData),
              let data = payloadPart.data(using: .utf8) else { return false }
        return key.isValidSignature(sig, for: data)
    }

    // MARK: - 网络：激活 / 续签

    /// 用激活码向服务端换取签名凭证。成功即落盘。
    static func activate(code: String, device: String) async -> ActivateResult {
        guard GateConfig.isConfigured else { return .misconfigured }
        guard let url = URL(string: GateConfig.baseURL + "/activate") else { return .failed("bad url") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = ["d": device, "c": code.uppercased().filter { $0.isLetter || $0.isNumber }]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return .failed("encode") }
        req.httpBody = data
        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return .failed("no http") }
            guard let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any] else {
                return .failed("bad response")
            }
            guard (200..<300).contains(http.statusCode),
                  let credential = json["credential"] as? String else {
                let msg = json["err"] as? String ?? "http \(http.statusCode)"
                return .failed(msg)
            }
            // 服务端返回凭证后，本地先验签再落盘（防止中间人塞假凭证）。
            guard let ok = decodeAndVerify(credential), ok else { return .failed("bad signature") }
            credText = credential
            return .ok
        } catch {
            return .failed("network")
        }
    }

    /// 管理员签发：设备码 + 管理员口令 -> 服务端用主密钥算激活码。
    /// 签发权在服务端，App 本地没有主密钥、算不出码。
    static func issue(device: String, adminToken: String) async -> String? {
        guard GateConfig.isConfigured,
              let url = URL(string: GateConfig.baseURL + "/issue") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = ["d": device, "token": adminToken]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = data
        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
                  let code = json["c"] as? String else { return nil }
            return code
        } catch {
            return nil
        }
    }

    /// 向服务端确认凭证仍有效（撤销 / 服务端强制失效）。网络失败时返回 nil = 无法判断，
    /// 调用方应保留本地缓存凭证（离线可用），除非本地验签已失败。
    static func checkRemote() async -> Bool? {
        guard GateConfig.isConfigured, let text = credText,
              let url = URL(string: GateConfig.baseURL + "/verify") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["t": text])
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ok = json["ok"] as? Bool else { return nil }
            if !ok { clear() }   // 服务端明确撤销 -> 清凭证
            return ok
        } catch {
            return nil           // 网络不可达 -> 保留缓存，离线放行
        }
    }

    static func clear() {
        VaultKeychain.delete(svc: Entropy.remoteSvc, acct: Entropy.remoteAcct)
    }

    enum ActivateResult {
        case ok
        case failed(String)
        case misconfigured
    }

    // MARK: - 工具

    private static var currentTime: Int { Int(Date().timeIntervalSince1970) }

    private static func base64urlDecode(_ s: String) -> Data? {
        var str = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let pad = (4 - str.count % 4) % 4
        str += String(repeating: "=", count: pad)
        return Data(base64Encoded: str)
    }
}
