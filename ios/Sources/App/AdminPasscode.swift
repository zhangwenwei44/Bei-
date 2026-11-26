import CryptoKit
import Foundation

/// 🔴 2026-11-26：离线管理员口令（服务器不可用时的自救通道）。
///
/// 之前生成器入口被改成「必须用 Supabase 管理员云账号登录」，一旦服务器不可用，
/// 连拥有者自己都进不去生成器、拿不到授权码、无法激活 —— 这是加固时的误伤。
///
/// 本模块提供一条**完全离线**的验证通道：
///  · CI 把口令的加盐 SHA256 切段注入（见 workflow 的 Inject offline admin passcode 步骤），
///    包里只有哈希、没有口令明文，逆向也拿不到口令；
///  · 用户输入口令 → App 本地算同样的加盐哈希比对 → 通过即进生成器；
///  · 与云账号通道并存：服务器可用时两条都能进，服务器挂了这条仍可用。
///
/// 授权码算法本身（SHA256("密钥|设备ID")）从来都是离线的，不需要任何服务器。
enum AdminPasscode {
    /// 加盐哈希（64 位 hex），CI 注入真值；源码占位为全 0，本地裸构建无法验证。
    private static let parts = [
        "00000000",
        "00000000",
        "00000000",
        "00000000",
        "00000000",
        "00000000",
        "00000000",
        "00000000",
    ]

    private static let salt = "aurora.admin.gate.v1"

    private static var storedHash: String { parts.joined().lowercased() }

    /// CI 是否注入了真实哈希（本地裸构建为 false，可据此隐藏离线入口）。
    static var isConfigured: Bool {
        storedHash != String(repeating: "0", count: 64)
    }

    /// 校验输入口令（忽略大小写 / 空格 / 连字符，与授权码输入习惯一致）。
    static func verify(_ input: String) -> Bool {
        guard isConfigured else { return false }
        let normalized = input.uppercased().filter { $0.isLetter || $0.isNumber }
        guard !normalized.isEmpty else { return false }
        let raw = "\(salt)|\(normalized)"
        let digest = SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return digest == storedHash
    }
}
