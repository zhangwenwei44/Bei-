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

/// 🔴 2026-11-27 反篡改 / 反逆向守卫（符号已混淆）。
///
/// 合法用户是越狱设备 + 伪签名安装，绝不能做越狱检测，只检测正常设备
/// 不会出现的特征：① 反调试 P_TRACED；② 反注入（DYLD_INSERT_LIBRARIES /
/// 逆向库 image）；③ 二进制代码区 SHA256 与打包时写入的期望值不符。
///
/// 🔴🔴 2026-11-27 事故复盘（「设备码 / 授权码永远无效」的真实根因）：
///   旧实现 hash 的是 `[文件开头 … __TEXT 段末尾]`，而 Mach-O 的
///   **mach_header + 全部 load commands 正好位于文件开头，也正好落在 __TEXT 段里**
///   （__TEXT 的 fileoff = 0）。任何一次重签名都会改写 load commands：
///     · `ldid -S` 追加 LC_CODE_SIGNATURE（ncmds +1、sizeofcmds +16）
///     · TrollStore / AppSync / 自签源安装时还会再签一次，并追加 entitlements
///   load commands 一变，`[:cut]` 这段字节就变 → hash 必然失配 →
///   `poll()` 返回 false → `admit()` 直接失败、服务端连请求都没收到 →
///   界面上一律显示「授权码无效」。结果就是：CI 原始的包正常，
///   **凡是经过自签 / 重签分发出去的包（几乎全部真实用户）都激活不了**。
///
/// 修复：
///   1. hash 区间改成「__TEXT 里 __text 段的数据起点 → __TEXT 段末尾」。
///      重签名只动 header / __LINKEDIT，既不移动也不改写 __text 段内容，
///      所以这一区间对重签免疫，但对真正的代码篡改依然敏感。
///      打包脚本（CI 与本地）用完全相同的区间算 hash 并写进 Info.plist
///      `AuroraCodeRegionHash`；旧的 `AuroraExecutableHash` 仍保留兼容旧包。
///   2. 二进制校验失败不再一票否决激活。激活的真门禁是本地授权码
///      （`LicenseGate.isActive` 重算 SHA256 比对），二进制比对降级为日志 / 诊断信号 ——
///      误杀合法用户的代价远高于它能多挡住的破解（码本来就挡在更前面）。
final class ChassisProbe {
    static let shared = ChassisProbe()

    /// 一次自检的全部结论，供界面 / 日志定位问题用。
    struct Findings {
        var debugger = false
        var injected = false
        var binaryIntact = true
        var anchorOK = true
        var note = ""

        /// 硬门禁：只保留「正常安装绝不会出现」的运行时特征。
        /// 二进制 hash 失配不再参与硬门禁（重签必然失配，见上方复盘）。
        var blocking: Bool { debugger || injected || !anchorOK }

        var summary: String {
            var parts: [String] = []
            if debugger { parts.append("调试器") }
            if injected { parts.append("注入") }
            if !anchorOK { parts.append("锚点缺失") }
            if !binaryIntact { parts.append("代码区hash不符") }
            return parts.isEmpty ? "通过" : parts.joined(separator: "/")
        }
    }

    private(set) var last = Findings()

    private init() { _ = poll() }

    /// 可重复校验。启动、回前台、延迟多次重跑，patch 单点挡不住全部时机。
    @discardableResult
    func poll() -> Bool {
        let f = inspect()
        last = f
        return !f.blocking
    }

    /// 二进制代码区是否与打包时一致（软信号，不参与门禁，只用于日志/诊断）。
    var binaryIntact: Bool { last.binaryIntact }

    /// 人类可读的自检结论，直接拼进报错文案。
    func diagnose() -> String { last.summary }

    private func inspect() -> Findings {
        var f = Findings()
        f.debugger = Self.traced()
        f.injected = Self.injected()
        f.anchorOK = Self.anchor()
        f.binaryIntact = Self.imageIntact()
        return f
    }

    /// 供授权票据绑定的「完整性派生值」：把期望 hash 再做一次单向派生，
    /// 改包（hash 变 / 期望值被改 / plist 键被删）都会让派生值变化 → 票据对不上。
    func imageStamp() -> String {
        guard let expected = Self.expectation(),
              expected.count == 64 else { return "0" }
        let d = SHA256.hash(data: Data(("stamp|" + expected).utf8))
        return String(d.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// 期望 hash：优先新键（代码区），回落到旧键（整段 __TEXT）。
    static func expectation() -> String? {
        let info = Bundle.main.infoDictionary
        if let v = info?[Entropy.codeHashKey] as? String, v.count == 64 { return v }
        if let v = info?[Entropy.hashKey] as? String, v.count == 64 { return v }
        return nil
    }

    /// 交叉因子：期望值本身还在、是合法 hex，且 bundle id / 版本未缺失。
    private static func anchor() -> Bool {
        guard let info = Bundle.main.infoDictionary,
              let expected = info[Entropy.codeHashKey] as? String
                ?? info[Entropy.hashKey] as? String,
              !expected.isEmpty else { return true }  // 本地裸构建无此键 → 跳过
        guard expected.count == 64 else { return false }
        guard expected.range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) != nil else { return false }
        guard let bid = Bundle.main.bundleIdentifier, !bid.isEmpty else { return false }
        guard info["CFBundleShortVersionString"] is String else { return false }
        return true
    }

    // MARK: - 反调试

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

    // MARK: - 反注入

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

    // MARK: - 二进制完整性

    /// 只 hash「__text 段数据起点 → __TEXT 段末尾」。
    /// 打包脚本用完全一致的口径，见 scripts/build-unsigned-ipa.sh 与 CI workflow。
    /// 重签名改动的是 header 与 __LINKEDIT，落不进这个区间 → 合法重签不再误杀。
    private static func imageIntact() -> Bool {
        guard let info = Bundle.main.infoDictionary else { return true }
        let codeKey = info[Entropy.codeHashKey] as? String
        let legacyKey = info[Entropy.hashKey] as? String
        guard let expected = (codeKey?.count == 64 ? codeKey : nil)
                ?? (legacyKey?.count == 64 ? legacyKey : nil) else { return true }

        guard let url = Bundle.main.executableURL,
              let data = try? Data(contentsOf: url) else { return true }
        let bytes = [UInt8](data)

        // 新键：代码区；旧键：整段 __TEXT（兼容老包，重签包会失配，此时仅记日志）
        let range: (Int, Int)
        if codeKey?.count == 64, let r = Self.codeRegion(bytes) {
            range = r
        } else if let e = Self.textSegmentEnd(bytes) {
            range = (0, e)
        } else {
            return true
        }

        let lower = max(0, min(range.0, bytes.count))
        let upper = max(lower, min(range.1, bytes.count))
        guard upper > lower else { return true }
        let digest = SHA256.hash(data: Data(bytes[lower..<upper]))
            .map { String(format: "%02x", $0) }.joined()
        return digest.caseInsensitiveCompare(expected) == .orderedSame
    }

    /// (起始偏移, 结束偏移)：起始 = __TEXT 里 __text 段的 file offset，结束 = __TEXT.fileoff + filesize。
    private static func codeRegion(_ bytes: [UInt8]) -> (Int, Int)? {
        guard let seg = textSegment(bytes) else { return nil }
        let end = seg.fileoff + seg.filesize
        var start = seg.fileoff
        if seg.nsects > 0 {
            for i in 0..<Int(seg.nsects) {
                let s = seg.sectionBase + i * seg.sectionStride
                guard s + seg.sectionStride <= bytes.count else { break }
                let name = String(decoding: bytes[s..<s+16], as: UTF8.self)
                    .split(separator: "\0").first.map(String.init) ?? ""
                if name == "__text" {
                    start = seg.is64 ? Int(readU32(bytes, s + 48)) : Int(readU32(bytes, s + 40))
                    break
                }
            }
        }
        return (start, end)
    }

    /// 旧口径：__TEXT 段末尾（fileoff + filesize）。
    private static func textSegmentEnd(_ bytes: [UInt8]) -> Int? {
        guard let seg = textSegment(bytes) else { return nil }
        return seg.fileoff + seg.filesize
    }

    private struct TextSegment {
        var is64 = true
        var fileoff = 0
        var filesize = 0
        var nsects: UInt32 = 0
        var sectionBase = 0
        var sectionStride = 80
    }

    private static func textSegment(_ bytes: [UInt8]) -> TextSegment? {
        guard bytes.count > 32 else { return nil }
        let magic = readU32(bytes, 0)          // 小端：32 位 0xfeedface / 64 位 0xfeedfacf
        guard magic == 0xfeedface || magic == 0xfeedfacf else { return nil }
        let is64 = magic == 0xfeedfacf
        let ncmds = Int(readU32(bytes, 16))
        var off = is64 ? 32 : 28
        // 上限 4096 只是防坏包把循环拖死；正常 Mach-O 的 ncmds 远小于这个数
        for _ in 0..<min(max(ncmds, 0), 4096) {
            guard off + 8 <= bytes.count else { return nil }
            let cmd = readU32(bytes, off)
            let size = Int(readU32(bytes, off + 4))
            if size == 0 { return nil }
            if cmd == (is64 ? 0x19 : 0x1), off + (is64 ? 72 : 56) <= bytes.count {
                // LC_SEGMENT(_64)：segname 从 cmd 起始 +8 起，16 字节
                let seg = String(decoding: bytes[off+8..<off+24], as: UTF8.self)
                    .split(separator: "\0").first.map(String.init) ?? ""
                if seg == "__TEXT" {
                    var t = TextSegment()
                    t.is64 = is64
                    if is64 {
                        t.fileoff  = Int(readU64(bytes, off + 40))
                        t.filesize = Int(readU64(bytes, off + 48))
                        t.nsects   = readU32(bytes, off + 64)
                        t.sectionBase = off + 72
                        t.sectionStride = 80
                    } else {
                        t.fileoff  = Int(readU32(bytes, off + 32))
                        t.filesize = Int(readU32(bytes, off + 36))
                        t.nsects   = readU32(bytes, off + 48)
                        t.sectionBase = off + 56
                        t.sectionStride = 68
                    }
                    return t
                }
            }
            off += size
        }
        return nil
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
