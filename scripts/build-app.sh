#!/bin/zsh
# Builds the app (APP_NAME in app.env) and wraps it in a .app in ./build/app.noindex. Its name, identifiers and
# version come from app.env (app.env in public snapshots).
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${1:-release}
if [ -n "${APP_SETTINGS_FILE:-}" ]; then source "$APP_SETTINGS_FILE"
elif [ -f ./app.env ]; then source ./app.env
else source ./app.env; fi

# At most BUILD_JOBS compilers at once (default 2), at low priority, so the build doesn't take over the Mac.
JOBS="${BUILD_JOBS:-2}"
nice -n 15 swift build -c "$CONFIG" -j "$JOBS"
BIN_DIR="$(swift build -c "$CONFIG" -j "$JOBS" --show-bin-path)"

# Built in a folder whose name ends in .noindex: Spotlight skips it, so macOS doesn't register the build as a PDF
# viewer in the developer's own account. Whatever got registered anyway is unregistered at the end.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
OUT_DIR="build/app.noindex"
APP="$OUT_DIR/$APP_NAME.app"
[ -d "$APP" ] && "$LSREGISTER" -u "$APP" 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MacApp" "$APP/Contents/MacOS/$EXECUTABLE_NAME"
# Drop debug symbols and local symbol names: they carry the build machine's folder paths, which must not ship.
strip -S -x "$APP/Contents/MacOS/$EXECUTABLE_NAME"

if [ ! -f Packaging/AppIcon.icns ]; then
  mkdir -p Packaging build
  swift scripts/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o Packaging/AppIcon.icns
  rm -rf build/AppIcon.iconset
fi
cp Packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Licences of the open-source libraries linked into the app (Help › Acknowledgements shows them).
if [ -f Vendor/CTesseract.versions.txt ] && ls Vendor/LICENSE-*.txt >/dev/null 2>&1; then
  mkdir -p "$APP/Contents/Resources/Licenses"
  cp Vendor/LICENSE-*.txt "$APP/Contents/Resources/Licenses/"
  cp Vendor/CTesseract.versions.txt "$APP/Contents/Resources/Licenses/versions.txt"
fi

xml() { print -r -- "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$(xml "$APP_NAME")</string>
  <key>CFBundleDisplayName</key><string>$(xml "$APP_NAME")</string>
  <key>CFBundleIdentifier</key><string>$(xml "$BUNDLE_ID")</string>
  <key>CFBundleExecutable</key><string>$(xml "$EXECUTABLE_NAME")</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleShortVersionString</key><string>$(xml "$VERSION")</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppleEventsUsageDescription</key><string>$(xml "$APP_NAME") asks Microsoft Office, Pages, Numbers or Keynote to save documents you convert as PDF. Nothing is sent anywhere.</string>
  <key>NSMicrophoneUsageDescription</key><string>$(xml "$APP_NAME") records the voice notes you add as comments. The recording is kept in the document only.</string>
  <key>NSHumanReadableCopyright</key><string>$(xml "${COPYRIGHT:-}")</string>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>$(xml "$BUNDLE_ID").commands</string><key>CFBundleURLSchemes</key><array><string>$(xml "$URL_SCHEME")</string></array></dict></array>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>PDF document</string>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array>
    <key>NSDocumentClass</key><string>MacApp.PDFFileDocument</string>
  </dict><dict>
    <key>CFBundleTypeName</key><string>Form data</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>com.adobe.fdf</string><string>com.adobe.xfdf</string></array>
    <key>NSDocumentClass</key><string>MacApp.PDFFileDocument</string>
  </dict></array>
  <key>UTImportedTypeDeclarations</key><array><dict>
    <key>UTTypeIdentifier</key><string>com.adobe.fdf</string>
    <key>UTTypeDescription</key><string>Form data (FDF)</string>
    <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>fdf</string></array></dict>
  </dict><dict>
    <key>UTTypeIdentifier</key><string>com.adobe.xfdf</string>
    <key>UTTypeDescription</key><string>Form data (XFDF)</string>
    <key>UTTypeConformsTo</key><array><string>public.xml</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>xfdf</string></array></dict>
  </dict></array>
  <key>NSServices</key><array>
    <dict><key>NSMenuItem</key><dict><key>default</key><string>$(xml "$APP_NAME"): Add to Batch Actions</string></dict>
      <key>NSMessage</key><string>addToBatch</string><key>NSPortName</key><string>$(xml "$APP_NAME")</string>
      <key>NSRequiredContext</key><dict/><key>NSSendFileTypes</key><array><string>com.adobe.pdf</string><string>public.image</string><string>public.text</string><string>public.folder</string></array></dict>
    <dict><key>NSMenuItem</key><dict><key>default</key><string>$(xml "$APP_NAME"): Combine into One PDF</string></dict>
      <key>NSMessage</key><string>combineFiles</string><key>NSPortName</key><string>$(xml "$APP_NAME")</string>
      <key>NSRequiredContext</key><dict/><key>NSSendFileTypes</key><array><string>com.adobe.pdf</string><string>public.image</string></array></dict>
    <dict><key>NSMenuItem</key><dict><key>default</key><string>$(xml "$APP_NAME"): Summarise with AI</string></dict>
      <key>NSMessage</key><string>summariseWithAI</string><key>NSPortName</key><string>$(xml "$APP_NAME")</string>
      <key>NSRequiredContext</key><dict/><key>NSSendFileTypes</key><array><string>com.adobe.pdf</string></array></dict>
    <dict><key>NSMenuItem</key><dict><key>default</key><string>$(xml "$APP_NAME"): Translate with AI</string></dict>
      <key>NSMessage</key><string>translateWithAI</string><key>NSPortName</key><string>$(xml "$APP_NAME")</string>
      <key>NSRequiredContext</key><dict/><key>NSSendFileTypes</key><array><string>com.adobe.pdf</string></array></dict>
  </array>
  <key>AppHomePage</key><string>$(xml "${HOME_URL:-}")</string>
  <key>AppRepository</key><string>$(xml "${SOURCE_URL:-}")</string>
  <key>UpdateFeedURL</key><string>$(xml "${UPDATE_FEED_URL:-}")</string>
  <key>AppURLScheme</key><string>$(xml "${URL_SCHEME:-}")</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Shortcuts and Siri actions (M21): SwiftPM doesn't extract App Intents metadata, so the self-contained actions file
# is compiled once more on its own (module name MacApp, so the type names match the app's) to get its constant
# values, and Xcode's metadata tool writes Contents/Resources/Metadata.appintents from them. Needs Xcode; without it
# the app still works, only the Shortcuts actions are missing. WITHOUT_SHORTCUTS=1 skips it.
if [ -z "${WITHOUT_SHORTCUTS:-}" ] && xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
  AI="build/app-intents"
  rm -rf "$AI"; mkdir -p "$AI"
  SDK="$(xcrun --show-sdk-path --sdk macosx)"
  SRC="$PWD/Sources/MacApp/ShortcutsActions.swift"
  xcrun swiftc -module-name MacApp -parse-as-library -target arm64-apple-macos14.0 -sdk "$SDK" -wmo -c -o "$AI/actions.o" "$SRC" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$PWD/Packaging/app-intents-protocols.json" \
    -emit-const-values -emit-const-values-path "$PWD/$AI/MacApp.swiftconstvalues"
  print -r -- "$SRC" > "$AI/sources.txt"
  print -r -- "$PWD/$AI/MacApp.swiftconstvalues" > "$AI/consts.txt"
  xcrun appintentsmetadataprocessor --output "$APP/Contents/Resources" \
    --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")" --module-name MacApp --sdk-root "$SDK" \
    --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" --platform-family macOS --deployment-target 14.0 \
    --target-triple arm64-apple-macos14.0 --source-file-list "$AI/sources.txt" --swift-const-vals-list "$AI/consts.txt" \
    --binary-file "$APP/Contents/MacOS/$EXECUTABLE_NAME" --force --quiet-warnings >/dev/null 2>"$AI/log.txt" \
    || { echo "Shortcuts actions left out (see $AI/log.txt)"; }
  rm -rf "$AI"/actions.o
fi

# Signing: our self-signed "Grabwell Utilities" certificate when this Mac has it (permissions survive updates),
# otherwise ad hoc. Setup and backup of the certificate: ~/.grabwell-signing/README.txt.
SIGN_DIR="${GRABWELL_SIGNING_DIR:-$HOME/.grabwell-signing}"
SIGN_KC="$HOME/Library/Keychains/grabwell-signing.keychain-db"
if [ -f "$SIGN_DIR/keychain-password.txt" ] && [ -f "$SIGN_KC" ]; then
  security unlock-keychain -p "$(cat "$SIGN_DIR/keychain-password.txt")" "$SIGN_KC"
  SIGN_ARGS=(--keychain "$SIGN_KC" --sign "Grabwell Utilities")
else
  SIGN_ARGS=(--sign -)
fi
# Nested libraries (PDFium and others from later milestones, in Contents/Frameworks) are signed first.
for lib in "$APP"/Contents/Frameworks/*.dylib(N); do codesign --force "${SIGN_ARGS[@]}" "$lib" >/dev/null; done
codesign --force "${SIGN_ARGS[@]}" "$APP" >/dev/null
# Never leave the build registered in this account (see OUT_DIR above).
"$LSREGISTER" -u "$APP" 2>/dev/null || true
echo "Built $APP"
