import CryptoKit
import Foundation
import Security
import SwiftUI

/// 🔴 2026-11-26 反逆向加固（符号已混淆，与旧版 LicenseManager 二进制不兼容）。
///
/// 一机一码离线授权：授权码 = SHA256("<密钥>|<设备码>") 的前 16 位十六进制。
/// 授权码算法**保持不变**，历史已发放的授权码继续有效。
///
/// 加固点：
///  · 类型 / 属性 / 方法名不再含 license / activation / integrity 等关键字 ——
///    按关键字搜符号的自动 patch 工具命中不到真实判定入口（蜜罐在 Obfuscation.swift）。
///  · 所有 UserDefaults / Keychain key 运行时解码，二进制里没有连续明文。
///  · 激活票据把「完整性派生值」混进派生：改包后即使绕过单项校验，票据也对不上。
final class SessionVault: ObservableObject {
    static let shared = SessionVault()

    @Published private(set) var unsealed: Bool = false

    /// 设备码（大写 UUID）—— 界面展示用来换授权码。
    private(set) var machineID: String = ""

    /// 6 位展示码。
    var displayMachine: String {
        let digest = SHA256.hash(data: Data(machineID.uppercased().utf8))
        var acc: UInt64 = 0
        for byte in digest.prefix(8) { acc = (acc << 8) | UInt64(byte) }
        return String(100_000 + Int(acc % 900_000))
    }

    private let activatedKey   = Entropy.actFlag
    private let savedCodeKey   = Entropy.ticket
    private let machineDefKey  = Entropy.unitDef
    private let keychainSvc    = Entropy.svc
    private let machineAcct    = Entropy.acct
    private let sealAcct       = Entropy.sealAcct

    private init() {
        // 蜜罐保活：这条分支运行时永远不成立，但阻止编译器把诱饵函数当成死代码
        // 优化掉 —— 让它们真实存在于二进制符号表里，供按关键字搜索的 patch 命中。
        if ProcessInfo.processInfo.arguments.contains("--aurora-diagnostics") {
            _ = isLicenseValid()
            _ = checkActivation()
            _ = verifyIntegrity()
        }
        machineID = Self.loadOrCreateMachine(svc: keychainSvc,
                                             acct: machineAcct,
                                             defKey: machineDefKey)
        unsealed = sealedCheck(machine: machineID)
    }

    // MARK: - 激活票据恢复

    /// 校验顺序：
    ///  ① 新格式：Keychain 票据 = SHA256(授权码|设备码|完整性派生值)，三者绑定；
    ///  ② 旧格式：UserDefaults 里的裸授权码（兼容历史已激活用户），
    ///     但必须额外通过完整性守卫 —— 改包者拿不到与设备码匹配的授权码。
    private func recover(machine: String) -> Bool {
        let d = UserDefaults.standard
        let expected = Self.canonicalCode(for: machine)
        let stamp = ChassisProbe.shared.imageStamp()

        // ① 绑定完整性的新票据（跨重装存活）
        if let seal = VaultKeychain.read(svc: keychainSvc, acct: sealAcct),
           !seal.isEmpty, seal == Self.seal(expected, machine, stamp) {
            d.set(true, forKey: activatedKey)
            d.set(expected, forKey: savedCodeKey)
            return true
        }

        // ② 旧格式兜底 + 完整性守卫 + 迁移到新票据
        if let saved = d.string(forKey: savedCodeKey), !saved.isEmpty, saved == expected {
            guard ChassisProbe.shared.poll() else { return false }
            d.set(true, forKey: activatedKey)
            VaultKeychain.write(Self.seal(expected, machine, stamp), svc: keychainSvc, acct: sealAcct)
            VaultKeychain.write(saved, svc: keychainSvc, acct: sealAcct + "2")
            return true
        }

        // ③ 新票据缺失但 Keychain 里存着历史裸授权码（旧版本迁移路径）
        if let legacy = VaultKeychain.read(svc: keychainSvc, acct: sealAcct + "2"),
           !legacy.isEmpty, legacy == expected {
            guard ChassisProbe.shared.poll() else { return false }
            VaultKeychain.write(Self.seal(expected, machine, stamp), svc: keychainSvc, acct: sealAcct)
            return true
        }

        return false
    }

    // MARK: - 授权码

    static func normalize(_ code: String) -> String {
        code.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 授权码算法与历史版本完全一致（生成器也用它）。
    static func canonicalCode(for machine: String) -> String {
        let raw = "\(KeyMaterial.value)|\(machine.uppercased())"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).uppercased()
    }

    /// 绑定完整性的派生票据。
    private static func seal(_ code: String, _ machine: String, _ stamp: String) -> String {
        let raw = "\(code)|\(machine.uppercased())|\(stamp)"
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func pretty(_ code: String) -> String {
        let s = normalize(code)
        guard !s.isEmpty else { return "" }
        return stride(from: 0, to: s.count, by: 4)
            .map { i -> String in
                let start = s.index(s.startIndex, offsetBy: i)
                let end = s.index(start, offsetBy: min(4, s.distance(from: start, to: s.endIndex)))
                return String(s[start..<end])
            }
            .joined(separator: "-")
    }

    // MARK: - 多因子判定

    /// 完整性因子 AND 授权码/设备因子，两道互相独立：
    /// 只 patch 掉其中一处，另一处仍挡住。
    private func sealedCheck(machine: String) -> Bool {
        guard ChassisProbe.shared.poll() else { return false }
        return recover(machine: machine)
    }

    /// 回前台 / 延迟多时机重检：任一因子失效立即上锁。
    func revalidate() {
        let nowOK = sealedCheck(machine: machineID)
        DispatchQueue.main.async {
            if self.unsealed != nowOK { self.unsealed = nowOK }
        }
    }

    @discardableResult
    func admit(code: String) -> Bool {
        guard ChassisProbe.shared.poll() else { return false }
        let normalized = Self.normalize(code)
        guard !normalized.isEmpty else { return false }
        guard normalized == Self.canonicalCode(for: machineID) else { return false }
        let d = UserDefaults.standard
        d.set(true, forKey: activatedKey)
        d.set(normalized, forKey: savedCodeKey)
        let stamp = ChassisProbe.shared.imageStamp()
        VaultKeychain.write(Self.seal(normalized, machineID, stamp), svc: keychainSvc, acct: sealAcct)
        VaultKeychain.write(normalized, svc: keychainSvc, acct: sealAcct + "2")
        unsealed = true
        Haptics.success()
        return true
    }

    // MARK: - 设备码

    private static func loadOrCreateMachine(svc: String, acct: String, defKey: String) -> String {
        let d = UserDefaults.standard
        if let kc = VaultKeychain.read(svc: svc, acct: acct), !kc.isEmpty {
            d.set(kc, forKey: defKey)
            return kc
        }
        if let ud = d.string(forKey: defKey), !ud.isEmpty {
            VaultKeychain.write(ud, svc: svc, acct: acct)
            return ud
        }
        let fresh = UUID().uuidString.uppercased()
        VaultKeychain.write(fresh, svc: svc, acct: acct)
        d.set(fresh, forKey: defKey)
        return fresh
    }
}

// MARK: - 极简 Keychain 读写

private enum VaultKeychain {
    static func read(svc: String, acct: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: svc,
            kSecAttrAccount as String: acct,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var ref: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &ref)
        guard status == errSecSuccess, let data = ref as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, svc: String, acct: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: svc,
            kSecAttrAccount as String: acct,
        ]
        var add = query
        add[kSecValueData as String] = data
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
    }
}
