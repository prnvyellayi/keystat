#!/bin/sh
# Builds build/Keystat.app: the menu-bar agent, the keystat CLI, keystat-sync (the leaderboard
# sync tool the other two start as a child process) and the widget extension.
#
# The app is signed for this Mac only and is not notarized. Run scripts/dev-signing.sh once to get
# a fixed local identity; without it each build is ad-hoc signed and macOS asks for Input
# Monitoring again after every rebuild.
#
# Environment:
#   KEYSTAT_APP_DIR          Folder to put Keystat.app in (default build). `make release` uses
#                            build/release, so a release build never replaces the app you run.
#   KEYSTAT_BUNDLE_ID        The app's bundle identifier (default app.keystat.Keystat). A copy built
#                            under another identifier can be registered beside an installed Keystat.
#   KEYSTAT_WIDGET_SNAPSHOT  Where the widget extension reads its snapshot, relative to the home
#                            folder (default: beside the database). Only for a copy whose agent is
#                            run with KEYSTAT_DB pointing somewhere else.
set -eu
cd "$(dirname "$0")/.."

VERSION="0.1.1"
BUILD="2"
APP="${KEYSTAT_APP_DIR:-build}/Keystat.app"
BUNDLE_ID="${KEYSTAT_BUNDLE_ID:-app.keystat.Keystat}"
WIDGET_SNAPSHOT="${KEYSTAT_WIDGET_SNAPSHOT:-Library/Application Support/Keystat/widget.json}"
WIDGETS="$APP/Contents/PlugIns/KeystatWidgets.appex"

# Both values go into property lists as they are.
case "$BUNDLE_ID$WIDGET_SNAPSHOT" in
    *[\<\>\&]*) echo "bundle.sh: KEYSTAT_BUNDLE_ID and KEYSTAT_WIDGET_SNAPSHOT must not contain <, > or &" >&2; exit 2 ;;
esac
case "$WIDGET_SNAPSHOT" in
    /*|*..*|"") echo "bundle.sh: KEYSTAT_WIDGET_SNAPSHOT is a path inside the home folder, without a leading / or .." >&2; exit 2 ;;
esac

# Built once per processor type and joined, so one app runs on Apple Silicon and Intel Macs.
# Paths are kept relative: the checkout's own path may contain spaces.
for ARCH in arm64 x86_64; do
    swift build -c release --triple "$ARCH-apple-macosx14.0" --product KeystatAgent
    swift build -c release --triple "$ARCH-apple-macosx14.0" --product keystat
    swift build -c release --triple "$ARCH-apple-macosx14.0" --product keystat-sync
    swift build -c release --triple "$ARCH-apple-macosx14.0" --product KeystatWidgets
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
for TOOL in KeystatAgent keystat keystat-sync; do
    lipo -create ".build/arm64-apple-macosx/release/$TOOL" ".build/x86_64-apple-macosx/release/$TOOL" \
        -output "$APP/Contents/MacOS/$TOOL"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>Keystat</string>
    <key>CFBundleDisplayName</key><string>Keystat</string>
    <key>CFBundleExecutable</key><string>KeystatAgent</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# The editor extension ships inside the app so `keystat setup` can install it. Building it needs
# Node.js; without it the app is still built, and setup says the extension is missing.
mkdir -p "$APP/Contents/Resources"
if command -v npm >/dev/null 2>&1; then
    (cd editor-extension && { [ -d node_modules ] || npm install --no-audit --no-fund >/dev/null 2>&1; } && npm run package >/dev/null 2>&1)
fi
VSIX="$(ls editor-extension/keystat-editor-*.vsix 2>/dev/null | tail -1 || true)"
if [ -n "$VSIX" ]; then
    cp "$VSIX" "$APP/Contents/Resources/keystat-editor.vsix"
else
    echo "WARNING: editor extension not bundled (Node.js not found and no packaged .vsix present)." >&2
fi

# The widget extension: a bundle of its own inside the app, found by macOS through its Info.plist.
# Its version numbers must match the app's.
mkdir -p "$WIDGETS/Contents/MacOS"
lipo -create ".build/arm64-apple-macosx/release/KeystatWidgets" ".build/x86_64-apple-macosx/release/KeystatWidgets" \
    -output "$WIDGETS/Contents/MacOS/KeystatWidgets"
cat > "$WIDGETS/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID.widgets</string>
    <key>CFBundleName</key><string>KeystatWidgets</string>
    <key>CFBundleDisplayName</key><string>Keystat</string>
    <key>CFBundleExecutable</key><string>KeystatWidgets</string>
    <key>CFBundlePackageType</key><string>XPC!</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
        <key>NSExtensionPrincipalClass</key><string>KeystatWidgets.KeystatWidgetBundle</string>
    </dict>
    <key>KeystatWidgetSnapshotPath</key><string>$WIDGET_SNAPSHOT</string>
</dict>
</plist>
PLIST

# Widget extensions must be sandboxed. The sandbox lets this one read a single file outside its
# container, the snapshot the agent writes, and nothing else of Keystat's: not the database.
# An App Group container would be the usual way to share the file, but macOS refuses an ad-hoc
# signed build any access to one, so the file stays beside the database and is named here.
ENTITLEMENTS="build/KeystatWidgets.entitlements"
cat > "$ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key><true/>
    <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
    <array><string>/$WIDGET_SNAPSHOT</string></array>
</dict>
</plist>
PLIST

# Sign with the local identity from scripts/dev-signing.sh when there is one, so macOS treats every
# build as the same app and keeps the Input Monitoring grant. Otherwise ad-hoc ("-"), which works
# but loses the grant on each rebuild. KEYSTAT_SIGN_IDENTITY overrides both.
SIGN_ID="${KEYSTAT_SIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
    if security find-identity -p codesigning 2>/dev/null | grep -q '"Keystat Local Signing"'; then
        SIGN_ID="Keystat Local Signing"
    else
        SIGN_ID="-"
    fi
fi
# Inside out: the app's signature seals the extension's.
codesign --force --sign "$SIGN_ID" "$APP/Contents/MacOS/keystat"
codesign --force --sign "$SIGN_ID" "$APP/Contents/MacOS/keystat-sync"
codesign --force --sign "$SIGN_ID" --entitlements "$ENTITLEMENTS" "$WIDGETS"
codesign --force --sign "$SIGN_ID" "$APP"
codesign --verify --strict --deep "$APP"
codesign --verify --strict "$WIDGETS"
echo "Built $APP"
