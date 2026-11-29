import CryptoKit
import Foundation

/// 🔴 2026-11-27 授权码改回**纯本地计算**（用户要求：不要服务器）。
///
/// 授权码 = SHA256("密钥|设备码") 的前 16 位十六进制（大写），一机一码、永久有效、全程离线。
///  · 密钥由 CI 用 GitHub Actions Secret `LICENSE_SECRET` 注入 `KeyMaterial`
///    （源码里是占位全 0，照公开源码签不出能激活正式包的码）；
///  · 设备码规范形 = 大写 + 只留字母数字（去掉连字符 / 空格 / 全角符号）；
///  · 校验时把「规范形」和「保留连字符的旧写法」都算一遍，历史发出去的码继续有效；
///  · 输入框里的码同样先去掉分隔符再比对，用户粘贴 `12C0-E7FC-47AA-0743` 也能认。
///
/// 不再有凭证、不再有 90 天续签、不再有 /activate 请求 —— 断网也能激活。
enum LicenseCode {
    /// 密钥是否已注入（源码占位是全 0 时视为未配置，任何码都不给过）
    static var isConfigured: Bool {
        let v = KeyMaterial.value
        return !v.isEmpty && v.contains { $0 != "0" }
    }

    /// 设备码规范形：大写 + 只留 ASCII 字母数字
    static func canonical(_ device: String) -> String {
        device.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// 设备码可接受的写法：规范形 + 保留连字符的旧写法（去重）
    static func deviceVariants(_ device: String) -> [String] {
        let raw = device.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let compact = canonical(raw)
        var out: [String] = []
        if !compact.isEmpty { out.append(compact) }
        if !raw.isEmpty, raw != compact { out.append(raw) }
        return out
    }

    /// 单个设备字符串对应的授权码（不做任何规范化，调用方自己决定用哪种写法）
    static func code(for device: String) -> String {
        let raw = "\(KeyMaterial.value)|\(device)"
        let digest = SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined().uppercased()
        return String(digest.prefix(16))
    }

    /// 该设备全部合法的候选码（规范形 + 旧写法）
    static func codes(for device: String) -> [String] {
        deviceVariants(device).map { code(for: $0) }
    }

    /// 输入码是否属于这台设备（忽略大小写 / 空格 / 连字符）
    static func matches(_ input: String, device: String) -> Bool {
        let normalized = input.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        guard normalized.count == 16 else { return false }
        return codes(for: device).contains { $0 == normalized }
    }
}

/// 🔴 供音源解析等非 UI 代码调用的同步门禁（任意线程可用，不碰 UI 状态）。
///
/// 判定口径与 `SessionVault.unsealed` 一致：已激活 + 存下来的码仍属于本机设备码。
/// 设备码变化（换机 / 重装丢数据）→ 码自然失效，需要重新取码。
enum LicenseGate {
    static var isActive: Bool {
        // 没注入密钥的构建（本地裸构建）放行，避免把开发包锁死
        guard LicenseCode.isConfigured else { return true }
        let d = UserDefaults.standard

        var device = d.string(forKey: Entropy.unitDef)
        var code = d.string(forKey: Entropy.ticket)

        // 🔴 v3.0.18：UserDefaults 被清（重装 / 清数据）时，依次从
        //    Keychain → 激活文件兜底找回授权码，匹配当前设备码后回写默认值。
        if code == nil || code?.isEmpty == true {
            if let kc = VaultKeychain.read(svc: Entropy.svc, acct: Entropy.sealAcct + "2") {
                code = kc
            } else if let file = SessionVault.readActivationFile() {
                code = file.code
                if device == nil || device?.isEmpty == true { device = file.device }
            }
        }
        if device == nil || device?.isEmpty == true {
            device = SessionVault.shared.machineID
        }
        guard let device, !device.isEmpty, let code, !code.isEmpty else { return false }
        guard LicenseCode.matches(code, device: device) else { return false }

        // 兜底命中：补写回 UserDefaults，后续判定直接走默认值。
        if !d.bool(forKey: Entropy.actFlag) {
            d.set(true, forKey: Entropy.actFlag)
            d.set(code, forKey: Entropy.ticket)
            d.set(device, forKey: Entropy.unitDef)
        }
        return true
    }
}
