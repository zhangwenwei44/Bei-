import CryptoKit
import Foundation
import Security
import SwiftUI

/// 🔴 2026-11-27 服务端根治（符号已混淆）。
///
/// 旧方案把「授权码算法 + 密钥」打进 App，豆包反汇编把 `unsealed` getter 改成
/// `mov w0,#1; ret` 就能永久解锁 —— 因为判定所需的一切都在包里，patch 一处即通。
///
/// 新方案：**客户端没有任何签发能力**。
///  · 解锁态 = 服务端 Ed25519 签名凭证（RemoteGate）+ 完整性守卫（ChassisProbe）。
///    凭证只在服务端签发，App 只有公钥可验签。静态 patch `unsealed` 只能骗过锁屏视图，
///    播放 / 音源门禁会再次校验 `RemoteGate.isEntitled()`，破解版是空壳。
///  · 激活码算法 + 主密钥只在 Worker；本地 `canonicalCode` 已删除。
///  · 历史已激活用户：启动时把 Keychain 里的旧裸码自动发服务端换签名凭证（无感迁移）。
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
        machineID = Self.loadOrCreateMachine(svc: keychainSvc,
                                             acct: machineAcct,
                                             defKey: machineDefKey)
        unsealed = sealedSync()
    }

    // MARK: - 解锁判定（同步，无网络，可高频）

    /// 完整性 AND 服务端凭证 AND 设备绑定。多道互相独立，patch 一处另一处仍挡住。
    private func sealedSync() -> Bool {
        guard ChassisProbe.shared.poll() else { return false }
        guard RemoteGate.isEntitled() else { return false }
        // 设备绑定：凭证里的设备码必须属于本机，防止把一个设备的凭证 copy 到别的设备安装。
        if let d = RemoteGate.credentialDevice,
           d.uppercased() != machineID.uppercased() { return false }
        return true
    }

    /// 启动后异步：先做服务端撤销确认，再尝试把历史旧码迁移成新凭证。
    func bootstrapAsync() async {
        // 老用户迁移：本地有历史裸码但还没有服务端凭证 -> 把旧码发服务端换凭证。
        if !RemoteGate.isEntitled(), let legacy = legacyCode(), !legacy.isEmpty {
            _ = await RemoteGate.activate(code: legacy, device: machineID)
        }
        await revalidate()
    }

    /// 回前台 / 延迟重检：服务端确认撤销 + 完整性 + 凭证，任一失效立即上锁。
    /// 网络不可达时 checkRemote 返回 nil -> 保留本地缓存凭证（90 天内离线可用）。
    func revalidate() async {
        _ = await RemoteGate.checkRemote()
        let nowOK = sealedSync()
        if self.unsealed != nowOK { self.unsealed = nowOK }
    }

    // MARK: - 激活

    /// 用激活码向服务端换凭证（签发在服务端，本地算不出码）。
    @discardableResult
    func admit(code: String) async -> Bool {
        guard ChassisProbe.shared.poll() else { return false }
        let result = await RemoteGate.activate(code: code, device: machineID)
        switch result {
        case .ok:
            let d = UserDefaults.standard
            d.set(true, forKey: activatedKey)
            d.set(Self.normalize(code), forKey: savedCodeKey)
            unsealed = true
            Haptics.success()
            return true
        default:
            return false
        }
    }

    // MARK: - 历史码迁移

    /// 读旧版 UserDefaults 裸码 / Keychain 裸码，仅用作「向服务端换凭证」的输入。
    private func legacyCode() -> String? {
        let d = UserDefaults.standard
        if let saved = d.string(forKey: savedCodeKey), !saved.isEmpty { return saved }
        if let legacy = VaultKeychain.read(svc: keychainSvc, acct: sealAcct + "2"),
           !legacy.isEmpty { return legacy }
        return nil
    }

    // MARK: - 激活码格式化（纯展示，无算法）

    static func normalize(_ code: String) -> String {
        code.uppercased().filter { $0.isLetter || $0.isNumber }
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

enum VaultKeychain {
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

    static func delete(svc: String, acct: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: svc,
            kSecAttrAccount as String: acct,
        ]
        _ = SecItemDelete(query as CFDictionary)
    }
}
