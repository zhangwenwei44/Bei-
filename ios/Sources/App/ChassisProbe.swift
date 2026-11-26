import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#endif

// dyld 导出的 C 符号：用 silgen_name 直接绑定，避免依赖具体模块导入方式。
@_silgen_name("_dyld_image_count")
private func dyldImageCount() -> UInt32
@_silgen_name("_dyld_get_image_name")
private func dyldImageName(_ index: UInt32) -> UnsafePointer<CChar>?

/// 🔴 2026-11-26 反篡改 / 反逆向守卫（符号已混淆）。
///
/// 合法用户是越狱设备 + 伪签名安装，绝不能做越狱检测，只检测三类正常设备
/// 不会出现的特征：① 反调试 P_TRACED；② 反注入（DYLD_INSERT_LIBRARIES /
/// 逆向库 image）；③ 二进制代码区 SHA256 与打包时写入的期望值不符。
///
/// 类名 / 方法名不含 integrity / guard / check 等关键字，避免被按关键字
/// 搜索的自动 patch 命中（真实入口是 poll() / imageStamp()）。
final class ChassisProbe {
    static let shared = ChassisProbe()

    private init() { _ = poll() }

    /// 可重复校验。启动、回前台、延迟多次重跑，patch 单点挡不住全部时机。
    @discardableResult
    func poll() -> Bool {
        var bad: [String] = []
        if Self.traced() { bad.append("dbg") }
        if Self.injected() { bad.append("inj") }
        if !Self.imageIntact() { bad.append("bin") }
        if !Self.anchor() { bad.append("anc") }
        return bad.isEmpty
    }

    /// 供授权票据绑定的「完整性派生值」：把期望 hash 再做一次单向派生，
    /// 改包（hash 变 / 期望值被改 / plist 键被删）都会让派生值变化 → 票据对不上。
    func imageStamp() -> String {
        guard let expected = Bundle.main.infoDictionary?[Entropy.hashKey] as? String,
              expected.count == 64 else { return "0" }
        let d = SHA256.hash(data: Data(("stamp|" + expected).utf8))
        return String(d.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// 交叉因子：期望值本身还在、是合法 hex，且 bundle id / 版本未缺失。
    private static func anchor() -> Bool {
        guard let expected = Bundle.main.infoDictionary?[Entropy.hashKey] as? String,
              !expected.isEmpty else { return true }  // 本地裸构建无此键 → 跳过
        guard expected.count == 64 else { return false }
        guard expected.range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) != nil else { return false }
        guard let bid = Bundle.main.bundleIdentifier, !bid.isEmpty else { return false }
        guard Bundle.main.infoDictionary?["CFBundleShortVersionString"] is String else { return false }
        return true
    }

    // MARK: 反调试

    private static func traced() -> Bool {
        var info = kinfo_proc()
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let mibCount = UInt32(mib.count)
        var size = MemoryLayout<kinfo_proc>.stride
        let result = mib.withUnsafeMutableBufferPointer { buf -> Int32 in
            sysctl(buf.baseAddress, mibCount, &info, &size, nil, 0)
        }
        guard result == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }

    // MARK: 反注入

    private static func injected() -> Bool {
        if let env = getenv("DYLD_INSERT_LIBRARIES") {
            let path = String(cString: env).lowercased()
            let hits = ["frida", "cycript", "substrate", "libhooker", "reveal", "fishhook"]
            if hits.contains(where: { path.contains($0) }) { return true }
        }
        let suspicious = ["fridagadget", "libfrida", "cycript", "libsubstrate",
                          "libhooker", "libreveal", "fishhook", "libessential"]
        let count = dyldImageCount()
        for i in 0..<count {
            guard let cName = dyldImageName(i) else { continue }
            let name = String(cString: cName).lowercased()
            if suspicious.contains(where: { name.contains($0) }) { return true }
        }
        return false
    }

    // MARK: 二进制完整性

    /// 与 CI 打包脚本用完全一致的算法：只 hash 主二进制的 __TEXT 段。
    /// 🔴 2026-11-26 修复：绝不能 hash 整个文件。ldid 伪签名不产生 LC_CODE_SIGNATURE，
    ///    AppSync/巨魔安装又会重写 __LINKEDIT 的签名/元数据 —— 全文件 hash 必然失配，
    ///    合法用户输对授权码也会被 poll() 拒绝。__TEXT 是纯代码+常量（含全部加固逻辑
    ///    与符号），重签绝不改它，改它必改 hash —— 防篡改有效且不误伤越狱安装。
    private static func imageIntact() -> Bool {
        guard let expected = Bundle.main.infoDictionary?[Entropy.hashKey] as? String,
              !expected.isEmpty else { return true }
        guard let url = Bundle.main.executableURL,
              let data = try? Data(contentsOf: url) else { return true }

        let bytes = [UInt8](data)
        var cut = bytes.count
        let magic = readU32(bytes, 0)  // 小端：32 位 0xfeedface / 64 位 0xfeedfacf
        if magic == 0xfeedface || magic == 0xfeedfacf {
            let is64 = magic == 0xfeedfacf
            let ncmds = readU32(bytes, 16)
            var off = is64 ? 32 : 28
            for _ in 0..<ncmds where off + 8 <= bytes.count {
                let cmd = readU32(bytes, off)
                let size = readU32(bytes, off + 4)
                if cmd == (is64 ? 0x19 : 0x1), off + (is64 ? 48 : 32) <= bytes.count {
                    // LC_SEGMENT(_64)：segname 从 cmd 起始 +8 起，16 字节
                    let seg = String(decoding: bytes[off+8..<off+24], as: UTF8.self)
                                  .split(separator: "\0").first.map(String.init) ?? ""
                    if seg == "__TEXT" {
                        let fo = is64 ? Int(readU64(bytes, off + 40)) : Int(readU32(bytes, off + 24))
                        let fs = is64 ? Int(readU64(bytes, off + 48)) : Int(readU32(bytes, off + 28))
                        cut = fo + fs
                        break
                    }
                }
                if size == 0 { break }
                off += Int(size)
            }
        }
        let code = Data(bytes[0..<min(cut, bytes.count)])
        let actual = SHA256.hash(data: code).map { String(format: "%02x", $0) }.joined()
        return actual.caseInsensitiveCompare(expected) == .orderedSame
    }

    private static func readU32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        guard at + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[at]) | (UInt32(bytes[at + 1]) << 8)
             | (UInt32(bytes[at + 2]) << 16) | (UInt32(bytes[at + 3]) << 24)
    }

    private static func readU64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
        guard at + 8 <= bytes.count else { return 0 }
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(bytes[at + i]) << UInt64(8 * i) }
        return v
    }
}
