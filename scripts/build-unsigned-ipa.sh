#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DIR="$ROOT/ios"
BUNDLE_ID="com.aurora.music"
SCHEME="AuroraMusic"
CONFIG="Release"

cd "$IOS_DIR"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "缺少 XcodeGen：brew install xcodegen" >&2
  exit 1
fi

echo "==> 生成 Xcode 工程"
xcodegen generate

echo "==> 编译（无签名）"
xcodebuild \
  -project AuroraMusic.xcodeproj \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -sdk iphoneos \
  -derivedDataPath build \
  -destination 'generic/platform=iOS' \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGN_ENTITLEMENTS="" \
  DEVELOPMENT_TEAM="" \
  build

APP="build/Build/Products/Release-iphoneos/AuroraMusic.app"
test -d "$APP" || { echo "未找到 $APP" >&2; exit 1; }

echo "==> 打包无签名 IPA"
rm -rf Payload "$APP/_CodeSignature" "$APP/embedded.mobileprovision"
mkdir -p Payload
cp -R "$APP" Payload/

if command -v ldid >/dev/null 2>&1; then
  ldid -S"Payload/AuroraMusic.app" && echo "==> ldid 伪签名完成"
else
  echo "!! 未安装 ldid，包未伪签名。安装 AppSync 时请在设备上用 ldid 处理：ldid -S AuroraMusic.app"
fi

# 🔴 2026-11-27 防篡改 hash 注入（与 CI 完全同一口径）：
#   区间 = 「__TEXT 里 __text 段数据起点 → __TEXT 段末尾」，不含 mach header / load commands，
#   所以重签名（ldid / TrollStore / AppSync）不会误伤；必须在 ldid 之后算，
#   本地包和 CI 包的判定逻辑才一致。
BIN="Payload/AuroraMusic.app/AuroraMusic"
PLIST="Payload/AuroraMusic.app/Info.plist"
if command -v python3 >/dev/null 2>&1; then
  HASHES=$(python3 - "$BIN" <<'PY'
import sys, struct, hashlib
data = open(sys.argv[1], 'rb').read()
start, end = 0, len(data)
magic = struct.unpack_from('<I', data, 0)[0]
if magic in (0xfeedface, 0xfeedfacf):
    is64 = magic == 0xfeedfacf
    ncmds = struct.unpack_from('<I', data, 16)[0]
    off = 32 if is64 else 28
    for _ in range(ncmds):
        if off + 8 > len(data): break
        cmd, size = struct.unpack_from('<II', data, off)
        if cmd == (0x19 if is64 else 0x1):
            segname = data[off+8:off+24].split(b'\0',1)[0]
            if segname == b'__TEXT':
                if is64:
                    fo = struct.unpack_from('<Q', data, off+40)[0]
                    fs = struct.unpack_from('<Q', data, off+48)[0]
                    nsects = struct.unpack_from('<I', data, off+64)[0]
                    sec_base, sec_stride, off_field = off + 72, 80, 48
                else:
                    fo = struct.unpack_from('<I', data, off+32)[0]
                    fs = struct.unpack_from('<I', data, off+36)[0]
                    nsects = struct.unpack_from('<I', data, off+48)[0]
                    sec_base, sec_stride, off_field = off + 56, 68, 40
                end = fo + fs
                start = fo
                for i in range(nsects):
                    s = sec_base + i * sec_stride
                    if s + sec_stride > len(data): break
                    if data[s:s+16].split(b'\0',1)[0] == b'__text':
                        start = struct.unpack_from('<I', data, s + off_field)[0]
                        break
                break
        if size == 0: break
        off += size
print(hashlib.sha256(data[:end]).hexdigest(), hashlib.sha256(data[start:end]).hexdigest())
PY
)
  LEGACY_HASH=$(printf '%s' "$HASHES" | awk '{print $1}')
  REGION_HASH=$(printf '%s' "$HASHES" | awk '{print $2}')
  if [ -n "$REGION_HASH" ]; then
    /usr/libexec/PlistBuddy -c "Set :AuroraCodeRegionHash $REGION_HASH" "$PLIST" 2>/dev/null \
      || /usr/libexec/PlistBuddy -c "Add :AuroraCodeRegionHash string $REGION_HASH" "$PLIST"
    /usr/libexec/PlistBuddy -c "Set :AuroraExecutableHash $LEGACY_HASH" "$PLIST" 2>/dev/null \
      || /usr/libexec/PlistBuddy -c "Add :AuroraExecutableHash string $LEGACY_HASH" "$PLIST"
    echo "==> 代码区 hash: $REGION_HASH"
  else
    echo "!! hash 计算失败，跳过注入（App 会跳过完整性比对）"
  fi
else
  echo "!! 没有 python3，跳过 hash 注入（App 会跳过完整性比对）"
fi

VERSION="$(git describe --tags --always 2>/dev/null || echo dev)"
OUT="$ROOT/dist/AuroraMusic-${VERSION}-unsigned.ipa"
mkdir -p "$ROOT/dist"
rm -f "$OUT"
# -X 让 zip 忽略额外属性
zip -qryX "$OUT" Payload
rm -rf Payload

echo "==> 完成: $OUT"
shasum -a 256 "$OUT" || sha256sum "$OUT"
echo "bundle id: $BUNDLE_ID | 最低系统: iOS 16.0"
