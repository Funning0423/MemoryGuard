#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_NAME="内存守护.app"
APP_BUNDLE="$BUILD_DIR/$APP_NAME"
BUNDLE_ID="com.funning0423.memory-guard"
VERSION="2.5.0"
BUILD_NUM="250"

echo "==> [1/4] Preparing clean build directory..."
rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" \
         "$APP_BUNDLE/Contents/Resources/scripts" \
         "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj" \
         "$APP_BUNDLE/Contents/Resources/en.lproj"

echo "==> [2/4] Generating Light & Dark adaptive liquid-glass AppIcons..."
/usr/bin/swift "$ROOT_DIR/scripts/generate_icons.swift" \
    "$BUILD_DIR/AppIconLight.iconset" \
    "$BUILD_DIR/AppIconDark.iconset"

/usr/bin/iconutil -c icns "$BUILD_DIR/AppIconLight.iconset" -o "$APP_BUNDLE/Contents/Resources/AppIconLight.icns"
/usr/bin/iconutil -c icns "$BUILD_DIR/AppIconDark.iconset" -o "$APP_BUNDLE/Contents/Resources/AppIconDark.icns"

if defaults read -g AppleInterfaceStyle 2>/dev/null | grep -qi "dark"; then
    cp "$APP_BUNDLE/Contents/Resources/AppIconDark.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
else
    cp "$APP_BUNDLE/Contents/Resources/AppIconLight.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cp "$ROOT_DIR/Resources/scripts/mac_cleaner.py" "$APP_BUNDLE/Contents/Resources/scripts/mac_cleaner.py"
cp "$ROOT_DIR/Resources/scripts/disk_guard_gate.c" "$APP_BUNDLE/Contents/Resources/scripts/disk_guard_gate.c"
chmod +x "$APP_BUNDLE/Contents/Resources/scripts/mac_cleaner.py"

cat > "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<'EOF'
"CFBundleName" = "内存守护";
"CFBundleDisplayName" = "内存守护";
EOF

cat > "$APP_BUNDLE/Contents/Resources/en.lproj/InfoPlist.strings" <<'EOF'
"CFBundleName" = "Memory Guard";
"CFBundleDisplayName" = "Memory Guard";
EOF

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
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
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUM}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
EOF

echo "==> [3/4] Compiling Swift 6 sources..."
/usr/bin/swiftc -O -parse-as-library \
    -framework AppKit \
    -framework SwiftUI \
    -framework SystemConfiguration \
    "$ROOT_DIR"/Sources/*.swift \
    -o "$APP_BUNDLE/Contents/MacOS/MemoryGuard"

echo "==> [4/4] Signing bundle..."
/usr/bin/codesign --force --deep --sign - "$APP_BUNDLE"

echo "✓ Built standalone bundle: $APP_BUNDLE"

if [[ "${1:-}" == "--install" ]]; then
    TARGET_APP="/Applications/$APP_NAME"
    echo "==> Installing to $TARGET_APP ..."
    pkill -x "MemoryGuard" 2>/dev/null || true
    sleep 0.4
    rm -rf "$TARGET_APP"
    cp -R "$APP_BUNDLE" "$TARGET_APP"
    xattr -cr "$TARGET_APP" 2>/dev/null || true
    echo "✓ Installed: $TARGET_APP"
fi
