#!/bin/sh
# Build outside the synced checkout to avoid Finder metadata in code signatures.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BUILD=${VR_STUDIO_BUILD:-/tmp/vibrareveal-studio-build}
APP=${VR_STUDIO_APP:-$BUILD/VibraReveal Studio.app}
CONFIGURATION=${VR_STUDIO_CONFIGURATION:-release}
case "$CONFIGURATION" in release|debug) ;; *) echo 'Use release or debug configuration' >&2; exit 1;; esac
mkdir -p "$BUILD"
export CLANG_MODULE_CACHE_PATH="$BUILD/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$BUILD/module-cache"
# For macOS 13 distribution set PKG_CONFIG_PATH to a libusb built with
# CFLAGS/LDFLAGS=-mmacosx-version-min=13.0. The Homebrew bottle may require 26+.
SDK=$(xcrun --sdk macosx --show-sdk-path)
SDK_VERSION=$(xcrun --sdk macosx --show-sdk-version)
# Compile and link against the installed SDK while preserving macOS 13 deployment.
# Explicit platform_version avoids a SwiftPM driver path recording sdk=deployment.
swift build -c "$CONFIGURATION" --disable-sandbox --sdk "$SDK" --package-path "$ROOT" --scratch-path "$BUILD/swift" --product VibraRevealStudio \
    -Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "$SDK_VERSION"
BIN=$(swift build -c "$CONFIGURATION" --disable-sandbox --package-path "$ROOT" --scratch-path "$BUILD/swift" --show-bin-path)
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/VibraRevealStudio" "$APP/Contents/MacOS/VibraRevealStudio"
# Both current SwiftPM resource-bundle layouts are supported.
if [ -d "$BIN/VibraReveal_VibraRevealBackend.bundle" ]; then
    ditto --norsrc "$BIN/VibraReveal_VibraRevealBackend.bundle" "$APP/Contents/Resources/VibraReveal_VibraRevealBackend.bundle"
else
    echo 'Missing Metal resource bundle' >&2
    exit 1
fi
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>cool.cnb.vibrareveal.studio</string>
<key>CFBundleName</key><string>VibraReveal Studio</string>
<key>CFBundleDisplayName</key><string>VibraReveal Studio</string>
<key>CFBundleExecutable</key><string>VibraRevealStudio</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>VibraReveal RAW Archive</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>CFBundleTypeExtensions</key><array><string>vri</string></array>
</dict><dict>
<key>CFBundleTypeName</key><string>VibraReveal Project</string>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>CFBundleTypeExtensions</key><array><string>vrproject</string></array>
<key>LSTypeIsPackage</key><true/>
</dict></array>
</dict></plist>
PLIST
# Prevent accidentally shipping a machine-specific Homebrew dylib dependency.
if otool -L "$APP/Contents/MacOS/VibraRevealStudio" | grep -q '/opt/homebrew'; then
    echo 'Refusing app package with Homebrew runtime dependency; use a static macOS 13 libusb build.' >&2
    exit 1
fi
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
printf '%s\n' "$APP"
