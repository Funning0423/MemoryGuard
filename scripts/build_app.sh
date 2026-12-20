#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_NAME="内存守护.app"
APP_BUNDLE="$BUILD_DIR/$APP_NAME"
BUNDLE_ID="com.funning0423.memory-guard"
VERSION="2.7.3"
BUILD_NUM="273"
MINIMUM_SYSTEM="14.0"
ARCHS=("$(uname -m)")
if [[ "${UNIVERSAL:-0}" == "1" ]]; then ARCHS=(arm64 x86_64); fi
export MACOSX_DEPLOYMENT_TARGET="$MINIMUM_SYSTEM"

echo "==> [1/5] Preparing clean build directory..."
rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" \
         "$APP_BUNDLE/Contents/Resources/scripts" \
         "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj" \
         "$APP_BUNDLE/Contents/Resources/en.lproj"

echo "==> [2/5] Generating Light & Dark adaptive liquid-glass AppIcons..."
/usr/bin/swift "$ROOT_DIR/scripts/generate_icons.swift" \
    "$BUILD_DIR/AppIconLight.iconset" \
    "$BUILD_DIR/AppIconDark.iconset"

/usr/bin/iconutil -c icns "$BUILD_DIR/AppIconLight.iconset" -o "$APP_BUNDLE/Contents/Resources/AppIconLight.icns"
/usr/bin/iconutil -c icns "$BUILD_DIR/AppIconDark.iconset" -o "$APP_BUNDLE/Contents/Resources/AppIconDark.icns"

# Deterministic bundle icon (Dock switches dynamically in-memory without mutating signed bundle)
cp "$APP_BUNDLE/Contents/Resources/AppIconLight.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

cp "$ROOT_DIR/Resources/scripts/mac_cleaner.py" "$APP_BUNDLE/Contents/Resources/scripts/mac_cleaner.py"
cp "$ROOT_DIR/Resources/scripts/disk_guard_gate.c" "$APP_BUNDLE/Contents/Resources/scripts/disk_guard_gate.c"
chmod +x "$APP_BUNDLE/Contents/Resources/scripts/mac_cleaner.py"

cat > "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<'EOF'
"CFBundleName" = "内存守护";
"CFBundleDisplayName" = "内存守护";
"NSHumanReadableCopyright" = "Copyright © 2026 内存守护 · Non-Commercial License";
EOF

cat > "$APP_BUNDLE/Contents/Resources/en.lproj/InfoPlist.strings" <<'EOF'
"CFBundleName" = "Memory Guard";
"CFBundleDisplayName" = "Memory Guard";
"NSHumanReadableCopyright" = "Copyright © 2026 Memory Guard · Non-Commercial License";
EOF

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>en</string>
    </array>
    <key>CFBundleName</key>
    <string>内存守护</string>
    <key>CFBundleDisplayName</key>
    <string>内存守护</string>
    <key>CFBundleExecutable</key>
    <string>MemoryGuard</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUM}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MINIMUM_SYSTEM}</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Memory Guard. Non-Commercial License.</string>
</dict>
</plist>
EOF

cp "$ROOT_DIR/LICENSE" "$APP_BUNDLE/Contents/Resources/LICENSE"
echo "==> [3/5] Building native disk guard for ${ARCHS[*]}..."
for arch in "${ARCHS[@]}"; do
    /usr/bin/clang -target "$arch-apple-macosx$MINIMUM_SYSTEM" -O2 -Wall -Wextra \
        "$ROOT_DIR/Resources/scripts/disk_guard_gate.c" -o "$BUILD_DIR/disk_guard_gate-$arch"
done
echo "==> [4/5] Compiling Swift sources for ${ARCHS[*]}..."
for arch in "${ARCHS[@]}"; do
    /usr/bin/swiftc -target "$arch-apple-macosx$MINIMUM_SYSTEM" \
        -Osize -whole-module-optimization -num-threads 2 -parse-as-library \
        -module-name MemoryGuard -file-prefix-map "$ROOT_DIR"=. \
        -framework AppKit -framework SwiftUI -framework SystemConfiguration -framework Security \
        "$ROOT_DIR"/Sources/*.swift -o "$BUILD_DIR/MemoryGuard-$arch"
done
for bin in disk_guard_gate MemoryGuard; do
    /usr/bin/lipo -create "$BUILD_DIR/$bin-"* -output "$APP_BUNDLE/Contents/MacOS/$bin"
    actual="$(/usr/bin/lipo -archs "$APP_BUNDLE/Contents/MacOS/$bin")"
    for arch in "${ARCHS[@]}"; do
        [[ " $actual " == *" $arch "* ]] || { echo "$bin missing $arch" >&2; exit 1; }
    done
done

echo "==> [5/5] Inside-out signing & strict verification..."
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
/usr/bin/codesign --force --sign - "$APP_BUNDLE/Contents/MacOS/disk_guard_gate"
/usr/bin/codesign --force --sign - "$APP_BUNDLE"
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"

echo "✓ Built & verified standalone bundle: $APP_BUNDLE"

if [[ "${1:-}" == "--install" ]]; then
    TARGET_APP="/Applications/$APP_NAME"
    echo "==> Installing to $TARGET_APP ..."
    if [[ -e "$TARGET_APP" || -L "$TARGET_APP" ]]; then
        echo "An application already exists. Quit it and use Finder to replace it manually." >&2
        exit 1
    fi
    /usr/bin/ditto "$APP_BUNDLE" "$TARGET_APP"
    /usr/bin/codesign --verify --deep --strict "$TARGET_APP"
    echo "✓ Installed & verified: $TARGET_APP"
fi
