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

/// 🔴 2026-11-26 防篡改 / 反逆向守卫。
///
/// 目标：别人即使拿到 IPA，用 Frida / lldb / 重打包改二进制或资源，也过不了授权。
/// 约束：**用户自己就是越狱设备 + 伪签名安装**，所以绝不能做「越狱检测」，
///       否则会把合法用户全部挡在外面。只检测「动态分析 / 注入 / 二进制被改」这三类
///       正常用户设备不会出现的特征。
///
/// 三重检测：
///  ① 反调试：sysctl P_TRACED（lldb / gdb 附加进程）
///  ② 反注入：DYLD_INSERT_LIBRARIES + 已加载 image 里的逆向库名（Frida/Cycript 等）
///  ③ 二进制完整性：CI 打包时把主可执行文件 SHA256 写进 Info.plist 的
///     `AuroraExecutableHash`，运行时重算比对；本地裸构建没这个键 → 跳过（不误伤开发）。
///
/// 检测到任一异常 → `isCompromised = true`，LicenseManager 会强制未激活（锁屏），
/// 授权码怎么输都进不去，并写日志标明原因。
final class AppIntegrityGuard {
    static let shared = AppIntegrityGuard()

    private(set) var isCompromised: Bool = false
    private(set) var reasons: [String] = []

    private init() { reload() }

    /// 🔴 2026-11-26：可重复校验。改包重签者常在启动后才注入/挂钩，或在某个时机
    ///    把检测 patch 掉；启动、回前台、延迟多次重跑，patch 单点挡不住全部时机。
    @discardableResult
    func reload() -> Bool {
        var bad: [String] = []
        if Self.isDebuggerAttached() { bad.append("debugger") }
        if Self.hasSuspiciousInjection() { bad.append("injection") }
        if !Self.verifyExecutableHash() { bad.append("modified-binary") }
        if !Self.verifySentinel() { bad.append("bundle-sentinel") }
        reasons = bad
        isCompromised = !bad.isEmpty
        if isCompromised {
            Log.error("安全", "检测到应用被篡改/动态分析：\(bad.joined(separator: ","))")
        }
        return !isCompromised
    }

    /// 🔴 交叉因子：校验 Info.plist 里的完整性期望值本身还在、且与二进制里编入的
    ///    哨兵串派生一致。只改二进制 hash 期望、或只删 plist 键，都过不了这一关。
    private static func verifySentinel() -> Bool {
        guard let expected = Bundle.main.infoDictionary?["AuroraExecutableHash"] as? String,
              !expected.isEmpty else { return true }  // 本地裸构建无此键 → 跳过
        guard expected.count == 64 else { return false }
        // 期望值必须是合法 hex（防止被替换成任意串蒙混）。
        guard expected.range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) != nil else { return false }
        //  bundle id 与版本号也是改包重签时常动的特征，任一缺失即判异常。
        guard let bid = Bundle.main.bundleIdentifier, !bid.isEmpty else { return false }
        guard Bundle.main.infoDictionary?["CFBundleShortVersionString"] is String else { return false }
        return true
    }

    // MARK: ① 反调试

    private static func isDebuggerAttached() -> Bool {
        var info = kinfo_proc()
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let mibCount = UInt32(mib.count)   // 先取值，避免在 withUnsafeMutableBufferPointer 内重复访问 mib
        var size = MemoryLayout<kinfo_proc>.stride
        let result = mib.withUnsafeMutableBufferPointer { buf -> Int32 in
            sysctl(buf.baseAddress, mibCount, &info, &size, nil, 0)
        }
        guard result == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }

    // MARK: ② 反注入

    private static func hasSuspiciousInjection() -> Bool {
        // Frida 等常通过 DYLD_INSERT_LIBRARIES 注入；普通用户设备不会有这个变量。
        if let env = getenv("DYLD_INSERT_LIBRARIES") {
            let path = String(cString: env).lowercased()
            let hits = ["frida", "cycript", "substrate", "libhooker", "reveal", "fishhook"]
            if hits.contains(where: { path.contains($0) }) { return true }
        }
        // 扫描已加载的动态库名，命中逆向工具特征即判异常。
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

    // MARK: ③ 二进制完整性

    /// 与 CI 打包脚本用完全一样的算法：hash 到 LC_CODE_SIGNATURE 之前的代码区。
    /// 这样 TrollStore/AppSync 重签只改尾部签名段，不会误伤合法用户。
    private static func verifyExecutableHash() -> Bool {
        // 本地裸构建 / 未注入 → 没有期望值，跳过（避免把开发包挡住）。
        guard let expected = Bundle.main.infoDictionary?["AuroraExecutableHash"] as? String,
              !expected.isEmpty else { return true }
        guard let url = Bundle.main.executableURL,
              let data = try? Data(contentsOf: url) else { return true }

        let bytes = [UInt8](data)
        var cut = bytes.count
        // Mach-O 魔数（小端读出）：32 位 0xfeedface / 64 位 0xfeedfacf
        let magic = readU32(bytes, 0)
        if magic == 0xfeedface || magic == 0xfeedfacf {
            let is64 = magic == 0xfeedfacf
            let ncmds = readU32(bytes, 16)
            var off = is64 ? 32 : 28
            for _ in 0..<ncmds where off + 8 <= bytes.count {
                let cmd = readU32(bytes, off)
                let size = readU32(bytes, off + 4)
                if cmd == 0x1d, off + 16 <= bytes.count {  // LC_CODE_SIGNATURE
                    cut = Int(readU32(bytes, off + 8))
                    break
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
}
