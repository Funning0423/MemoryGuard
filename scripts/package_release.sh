#!/usr/bin/env bash
# Create a universal drag-to-Applications disk image, never touch the installed copy.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" != --use-build ]]; then
  UNIVERSAL=1 ./scripts/build_app.sh
fi
app="build/内存守护.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
name="MemoryGuard-${version}-macOS-universal"
out="build/release"
mkdir -p "$out"
[[ ! -e "$out/$name.dmg" && ! -e "$out/$name.zip" ]] || { echo "Release artifacts already exist." >&2; exit 1; }
for bin in MemoryGuard disk_guard_gate; do
  path="$app/Contents/MacOS/$bin"
  slices="$(lipo -archs "$path")"
  [[ "$slices" == "arm64 x86_64" || "$slices" == "x86_64 arm64" ]] || exit 1
  for arch in arm64 x86_64; do
    minimum="$(otool -arch "$arch" -l "$path" | awk '/ minos / {print $2}')"
    [[ "$minimum" == 14.0 || "$minimum" == 14.0.0 ]] || { echo "Unexpected target: $minimum ($bin, $arch)" >&2; exit 1; }
  done
done
codesign --verify --all-architectures --strict --deep "$app"
cmp "$app/Contents/Resources/scripts/mac_cleaner.py" Resources/scripts/mac_cleaner.py
# Explicit UTF-8 flag for non-ASCII names. ZipFile.write preserves Unix modes.
python3 - "$app" "$out/$name.zip" <<'ZIP'
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import sys
app = Path(sys.argv[1])
with ZipFile(sys.argv[2], "x", compression=ZIP_DEFLATED) as z:
    for p in sorted(app.rglob("*")):
        if p.is_symlink():
            raise ValueError("Unsupported symbolic link in the application")
        z.write(p, p.relative_to(app.parent))
ZIP
volume="$(mktemp -d build/volume.XXXXXX)"
cleanup(){
  if [[ -d "$volume/内存守护.app" && ! -e "$app" ]]; then
    mv "$volume/内存守护.app" "$app"
  fi
  if [[ ! -e "$volume/内存守护.app" ]]; then rm -rf "$volume"; fi
}
trap cleanup EXIT
mv "$app" "$volume/内存守护.app"
ln -s /Applications "$volume/Applications"
cat > "$volume/安装说明 · Read Me.txt" <<'TXT'
内存守护 · Memory Guard

适用于 Apple 芯片和 Intel Mac，要求 macOS 14 或更高版本。
将内存守护拖到 Applications，弹出磁盘映像，从「应用程序」打开。
更新时请先退出旧版。系统如提示无法验证开发者，请停止并核实来源。
本版本使用临时签名，未经过 Apple 公证。请在发行页核对 SHA-256。
内存和网速监测不需要编译。磁盘清理功能需要可用的系统 Python 3.9+。
首次安装默认关闭自动清理，更新保留已有设置。开启前请确认范围。

Drag the app to Applications, eject the disk image, then open the installed copy.
Quit any previous version before updating. Requires macOS 14 or later on Apple silicon or Intel.
Ad hoc signed, not notarized by Apple. If blocked, stop and verify the source.
Disk cleanup requires system Python 3.9+. Automatic cleanup is off on new installs.
The license is included in Contents/Resources/LICENSE.

https://github.com/Funning0423/MemoryGuard/releases
TXT
hdiutil create -quiet -fs HFS+ -volname "内存守护 $version" -format UDZO -srcfolder "$volume" "$out/$name.dmg"
hdiutil verify -quiet "$out/$name.dmg"
(cd "$out" && shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt)
