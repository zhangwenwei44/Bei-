import CryptoKit
import Foundation
import Security
import SwiftUI

/// 🔴 2026-11-27 授权体系改为**纯本地离线校验**（用户明确要求：不要服务器）。
///
/// 历史包袱说明：中间版本做过「服务端 Ed25519 凭证」方案（RemoteGate / GateConfig），
/// 本次全部删除 —— 不联网、不续签、不依赖任何域名。现在的判定只有两条：
///  · 完整性守卫（ChassisProbe）：调试器 / 注入 / plist 锚点；
///  · 授权码本地重算：SHA256(密钥|本机设备码) 前 16 位 == 用户输入/已存下来的码。
///
/// 🔴🔴 2026-11-27 事故复盘（「设备码 / 授权码永远无效」）：
///   旧打包流程把「文件开头 → __TEXT 末尾」的 hash 写进 Info.plist，而 mach header
///   与 load commands 正好在文件开头（__TEXT 的 fileoff = 0）。任何一次重签名
///   （ldid -S / TrollStore / AppSync / 自签源）都会改写 load commands → hash 必然失配 →
///   `poll()` 返回 false → `admit()` 在第一行就失败、码根本没被校验过 → 界面一律提示
///   「授权码无效」。现在 hash 区间改成「__text 段数据起点 → __TEXT 末尾」，
///   重签免疫；并且二进制 hash 失配不再一票否决激活（只记日志）。
final class SessionVault: ObservableObject {
    static let shared = SessionVault()

    @Published private(set) var unsealed: Bool = false

    /// 设备码（大写 UUID）—— 界面展示用来换授权码。
    private(set) var machineID: String = ""

    /// 6 位展示码（给不方便复制长串的场景用）。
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
        // 🔴 v3.0.18：启动先从 Keychain / 激活文件兜底恢复已保存的授权码，
        //    回写 UserDefaults 后再判定 —— 冷启动 / 重装后只要兜底记录还在，
        //    就不用重新输入解锁码。
        restoreActivationIfNeeded()
        unsealed = offlineCheck()
    }

    // MARK: - 解锁判定（同步，无网络，可高频）

    /// 完整性 AND 本地授权码。任何一道不过即上锁。
    private func offlineCheck() -> Bool {
        guard ChassisProbe.shared.poll() else { return false }
        return LicenseGate.isActive
    }

    /// 回前台 / 延迟重检：只重跑本地校验，不发任何网络请求。
    func revalidate() async {
        let nowOK = offlineCheck()
        if unsealed != nowOK { unsealed = nowOK }
    }

    /// 保留给启动流程调用的入口（历史版本里这里要做服务端撤销确认，现已不再联网）。
    func bootstrapAsync() async {
        await revalidate()
    }

    // MARK: - 激活

    /// 激活结果：把「本机自检不过」和「码不匹配」分开报，用户才知道该找谁。
    /// 🔴 2026-11-27：之前 `admit` 只返回 Bool，所有失败都显示同一句
    ///   「授权码无效或网络不可用」—— 用户拿着正确的码怎么试都报无效，
    ///   实际原因可能是自检拦截 / 码与设备码不匹配 / 包内密钥没注入。
    enum Outcome {
        case ok
        /// 本机自检未通过（调试器 / 注入 / plist 锚点丢失）
        case selfCheck(String)
        /// 码与设备码对不上，或包内密钥未注入
        case rejected(String)

        var succeeded: Bool { if case .ok = self { return true } else { return false } }

        var message: String {
            switch self {
            case .ok: return ""
            case .selfCheck(let why): return "本机校验未通过（\(why)），请重新安装官方包后再试"
            case .rejected(let why): return why
            }
        }
    }

    /// 纯本地校验授权码，通过即永久解锁（断网可用）。
    @discardableResult
    func admit(code: String) async -> Outcome {
        let probe = ChassisProbe.shared
        guard probe.poll() else {
            Log.info("授权", "自检未通过：\(probe.diagnose())")
            return .selfCheck(probe.diagnose())
        }
        // 代码区 hash 与服务端比对只做信号，不再拦激活（详见 ChassisProbe 顶部复盘）
        if !probe.binaryIntact {
            Log.info("授权", "代码区 hash 与打包时不一致（多为自签/重签分发所致，不拦激活）")
        }
        guard LicenseCode.isConfigured else {
            Log.info("授权", "激活失败：包内未注入授权密钥")
            return .rejected("本包未注入授权密钥，本地无法校验，请联系维护者重新出包")
        }
        guard LicenseCode.matches(code, device: machineID) else {
            Log.info("授权", "激活失败：授权码与本机设备码不匹配")
            return .rejected("授权码与本机设备码不匹配，请把上方设备码发给管理员换码")
        }
        let d = UserDefaults.standard
        d.set(true, forKey: activatedKey)
        d.set(Self.normalize(code), forKey: savedCodeKey)
        // Keychain 里再存一份（重装后能找回授权码，也方便排查）
        VaultKeychain.write(Self.normalize(code), svc: keychainSvc, acct: sealAcct + "2")
        // 沙盒文件再存一份（Keychain 在自签 / TrollStore 环境静默失败时兜底）
        Self.writeActivationFile(device: machineID, code: Self.normalize(code))
        unsealed = true
        Haptics.success()
        Log.info("授权", "本地激活成功")
        return .ok
    }

    // MARK: - 隐藏自助激活（锁屏长按盾牌）

    /// 🔴 v3.0.72：锁屏页长按锁图标 = 隐藏入口。
    /// 用本机设备码按同一套算法直接算出授权码并写入激活态（UserDefaults + Keychain + 兜底文件），
    /// 不需要输入任何密码 —— 仅供维护者自家机器 / 内部测试机快速放行。
    @discardableResult
    func forceActivateHidden() -> String {
        guard let code = LicenseCode.codes(for: machineID).first, !code.isEmpty else { return "" }
        let d = UserDefaults.standard
        d.set(true, forKey: activatedKey)
        d.set(code, forKey: savedCodeKey)
        d.set(machineID, forKey: machineDefKey)
        VaultKeychain.write(code, svc: keychainSvc, acct: sealAcct + "2")
        Self.writeActivationFile(device: machineID, code: code)
        unsealed = true
        Haptics.success()
        Log.info("授权", "长按隐藏入口：已用本机设备码直接生成授权码并激活")
        return Self.pretty(code)
    }

    // MARK: - 激活码格式化（纯展示，无算法）

    static func normalize(_ code: String) -> String {
        code.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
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
        // 🔴 2026-11-27：三重兜底 —— Keychain → UserDefaults → 沙盒文件。
        //   TrollStore / 自签安装的包没有 keychain-access-groups 授权，
        //   SecItemAdd 会返回 -34018 静默失败；此时若只依赖 Keychain，
        //   换一次安装 / 清一次数据就会生成新设备码，用户手里的授权码立刻失效
        //   （表现就是「设备码变了」「授权码无效」）。文件兜底能多扛一轮重装。
        let stored = VaultKeychain.read(svc: svc, acct: acct)
            ?? d.string(forKey: defKey)
            ?? readMachineFile()
        if let id = stored, !id.isEmpty {
            let normalized = id.uppercased()
            VaultKeychain.write(normalized, svc: svc, acct: acct)
            d.set(normalized, forKey: defKey)
            writeMachineFile(normalized)
            return normalized
        }
        let fresh = UUID().uuidString.uppercased()
        VaultKeychain.write(fresh, svc: svc, acct: acct)
        d.set(fresh, forKey: defKey)
        writeMachineFile(fresh)
        return fresh
    }

    // MARK: - 设备码文件兜底（Library/Application Support，不进「文件」App 可见目录）

    private static func machineFileURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("session.bin")
    }

    private static func readMachineFile() -> String? {
        guard let url = machineFileURL(),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private static func writeMachineFile(_ value: String) {
        guard let url = machineFileURL() else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? value.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - 激活态兜底文件（Application Support，不进「文件」App 可见目录）

    private static func activationFileURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("activation.bin")
    }

    /// 读取兜底文件里保存的「设备码 | 授权码」。
    static func readActivationFile() -> (device: String, code: String)? {
        guard let url = activationFileURL(),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        return (device: String(parts[0]), code: String(parts[1]))
    }

    private static func writeActivationFile(device: String, code: String) {
        guard let url = activationFileURL() else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? "\(device)|\(code)".write(to: url, atomically: true, encoding: .utf8)
    }

    /// 启动兜底：UserDefaults 被清（重装 / 清数据）时，从 Keychain → 激活文件
    /// 找回已保存的授权码；与当前设备码匹配就回写默认值，避免重复输解锁码。
    private func restoreActivationIfNeeded() {
        let d = UserDefaults.standard
        let saved = d.string(forKey: savedCodeKey)
        if d.bool(forKey: activatedKey), let saved, !saved.isEmpty { return }

        var code = VaultKeychain.read(svc: keychainSvc, acct: sealAcct + "2")

        if code == nil || code?.isEmpty == true {
            if let file = Self.readActivationFile() {
                code = file.code
            }
        }
        guard let code, !code.isEmpty else { return }
        // 兜底记录必须属于当前设备码，否则（换机 / 设备码重置）不放行。
        guard LicenseCode.matches(code, device: machineID) else { return }
        d.set(true, forKey: activatedKey)
        d.set(code, forKey: savedCodeKey)
        d.set(machineID, forKey: machineDefKey)
        Self.writeActivationFile(device: machineID, code: code)
        VaultKeychain.write(code, svc: keychainSvc, acct: sealAcct + "2")
        Log.info("授权", "已从兜底记录恢复激活态，无需重新输入解锁码")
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

    @discardableResult
    static func write(_ value: String, svc: String, acct: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: svc,
            kSecAttrAccount as String: acct,
        ]
        var add = query
        add[kSecValueData as String] = data
        // 只在本机可用、首次解锁后可读：重装/迁移不应该把设备码带走
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let updated = SecItemUpdate(query as CFDictionary, update as CFDictionary)
            if updated != errSecSuccess {
                // 🔴 自签安装常见 -34018（缺 keychain-access-groups 授权）。不致命，
                //    已由 UserDefaults / 文件兜底，只留一条日志便于排查。
                Log.info("授权", "Keychain 更新失败 status=\(updated)")
            }
            return updated == errSecSuccess
        }
        if status != errSecSuccess {
            Log.info("授权", "Keychain 写入失败 status=\(status)，已回落到本地存储")
        }
        return status == errSecSuccess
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
