#!/usr/bin/env bash
# Build standalone Codeg Island Debug (.app + WidgetKit Live Activity .appex)
# and package a RootHide iphoneos-arm64e .deb (standard Applications/ layout,
# no hardcoded /var/jb, sandboxed public entitlements only), plus an isomorphic
# unsigned .ipa for side-by-side WidgetKit/PlugInKit registration diagnostics.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$ROOT/CodegIslandDebug.xcodeproj"
SCHEME="CodegIslandDebug"
CONFIGURATION="${CONFIGURATION:-Release}"
XCODE_VERSION="${XCODE_VERSION:-16.4}"
BUILD_DIR="$ROOT/build"
DERIVED="${DERIVED_DATA_PATH:-$BUILD_DIR/DerivedData}"
DEB_COMPRESSION="${DEB_COMPRESSION:-gzip}"
ENTITLEMENTS="$ROOT/Supporting/IslandDebug.entitlements"

PACKAGE_ID="app.codeg.islanddebug"
APP_BUNDLE_ID="app.codeg.islanddebug"
WIDGET_BUNDLE_ID="app.codeg.islanddebug.panel223"
APP_GROUP_ID="group.app.codeg.islanddebug"
APP_NAME="CodegIslandDebug.app"

case "${RUN_TESTS:-false}" in
  true|1|yes|YES) RUN_TESTS=1 ;;
  *) RUN_TESTS=0 ;;
esac

case "${BUILD_IPA:-true}" in
  false|0|no|NO) BUILD_IPA=0 ;;
  *) BUILD_IPA=1 ;;
esac

require_tool() {
  local tool="$1"
  local hint="$2"
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: missing required tool '$tool' ($hint)" >&2
    exit 1
  fi
}

select_xcode() {
  local app="/Applications/Xcode_${XCODE_VERSION}.app"
  if [[ -d "$app" ]]; then
    export DEVELOPER_DIR="$app/Contents/Developer"
  fi
  xcodebuild -version
  xcrun --sdk iphoneos --show-sdk-version
}

require_raw() {
  local plist="$1"
  local key="$2"
  local expected="$3"
  local got
  got="$(plutil -extract "$key" raw -o - "$plist")"
  if [[ "$got" != "$expected" ]]; then
    echo "error: $plist $key is '$got', expected '$expected'" >&2
    exit 1
  fi
}

forbid_key() {
  local plist="$1"
  local key="$2"
  if plutil -extract "$key" raw -o - "$plist" >/dev/null 2>&1; then
    echo "error: $plist must not contain '$key'" >&2
    exit 1
  fi
}

require_arm64_only() {
  local binary="$1"
  local archs
  archs="$(lipo -archs "$binary")"
  echo "$binary: $archs"
  case " $archs " in
    *" arm64 "*) ;;
    *) echo "error: missing arm64 slice in $binary" >&2; exit 1 ;;
  esac
  case " $archs " in
    *" x86_64 "*) echo "error: device binary includes x86_64: $binary" >&2; exit 1 ;;
  esac
}

embed_and_verify_entitlements() {
  local binary="$1"
  xattr -cr "$binary" 2>/dev/null || true
  ldid -S"$ENTITLEMENTS" "$binary"
  local dumped
  dumped="$(ldid -e "$binary")"
  if ! grep -q "$APP_GROUP_ID" <<<"$dumped"; then
    echo "error: missing App Group entitlement ($APP_GROUP_ID) in $binary" >&2
    exit 1
  fi
  if grep -Eq "no-sandbox|platform-application|group\.app\.codeg\.mobile" <<<"$dumped"; then
    echo "error: forbidden entitlement detected in $binary" >&2
    exit 1
  fi
  echo "ldid verified (sandboxed + $APP_GROUP_ID): $binary"
}

pick_simulator_destination() {
  local udid=""
  if command -v python3 >/dev/null 2>&1; then
    udid="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
for runtime, devices in sorted(data.get("devices", {}).items(), reverse=True):
    if not any(f"iOS-{major}-" in runtime for major in (17, 18)):
        continue
    for d in devices:
        if d.get("isAvailable") and "iPhone" in d.get("name", ""):
            print(d["udid"])
            sys.exit(0)
' || true)"
  fi
  if [[ -n "$udid" ]]; then
    echo "platform=iOS Simulator,id=$udid"
  else
    echo "platform=iOS Simulator,name=iPhone 15 Pro Max"
  fi
}

if [[ ! -f "$ENTITLEMENTS" ]]; then
  echo "error: missing entitlements file: $ENTITLEMENTS" >&2
  exit 1
fi

require_tool xcodebuild "install Xcode 16.4 on macOS"
require_tool xcodegen "brew install xcodegen"
require_tool ldid "brew install ldid"
require_tool dpkg-deb "brew install dpkg"
require_tool plutil "macOS built-in"
require_tool lipo "Xcode Command Line Tools"
require_tool zip "macOS built-in"
require_tool shasum "macOS built-in"

select_xcode
xcodegen --version
dpkg-deb --version | head -n 1

mkdir -p "$BUILD_DIR"
(cd "$ROOT" && xcodegen generate --spec "$ROOT/project.yml")

EXTRA_XCODE_ARGS=()
if [[ -n "${BUILD_VERSION:-}" ]]; then
  EXTRA_XCODE_ARGS+=("CURRENT_PROJECT_VERSION=$BUILD_VERSION")
fi

if [[ "$RUN_TESTS" == "1" ]]; then
  DESTINATION="$(pick_simulator_destination)"
  echo "Running unit tests on simulator: $DESTINATION"
  xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "$DESTINATION" \
    -derivedDataPath "$DERIVED" \
    ${EXTRA_XCODE_ARGS[@]+"${EXTRA_XCODE_ARGS[@]}"} \
    test
fi

xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM="" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  PROVISIONING_PROFILE="" \
  ${EXTRA_XCODE_ARGS[@]+"${EXTRA_XCODE_ARGS[@]}"} \
  build

APP="$DERIVED/Build/Products/${CONFIGURATION}-iphoneos/$APP_NAME"
WIDGET="$APP/PlugIns/CodegIslandPanel223.appex"

if [[ ! -d "$APP" ]]; then
  echo "error: built app not found at $APP" >&2
  exit 1
fi
if [[ ! -d "$WIDGET" ]]; then
  echo "error: embedded widget extension not found at $WIDGET" >&2
  exit 1
fi

require_arm64_only "$APP/CodegIslandDebug"
require_arm64_only "$WIDGET/CodegIslandPanel223"

require_raw "$APP/Info.plist" CFBundleIdentifier "$APP_BUNDLE_ID"
require_raw "$APP/Info.plist" MinimumOSVersion 17.3
require_raw "$APP/Info.plist" NSSupportsLiveActivities true
require_raw "$APP/Info.plist" NSSupportsLiveActivitiesFrequentUpdates true
forbid_key "$APP/Info.plist" UIBackgroundModes
forbid_key "$APP/Info.plist" NSMicrophoneUsageDescription

require_raw "$WIDGET/Info.plist" CFBundleIdentifier "$WIDGET_BUNDLE_ID"
require_raw "$WIDGET/Info.plist" NSExtension.NSExtensionPointIdentifier com.apple.widgetkit-extension

APP_SHORT_VER="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Info.plist")"
APP_BUILD_VER="$(plutil -extract CFBundleVersion raw -o - "$APP/Info.plist")"
WIDGET_BUILD_VER="$(plutil -extract CFBundleVersion raw -o - "$WIDGET/Info.plist")"
if [[ "$APP_BUILD_VER" != "$WIDGET_BUILD_VER" ]]; then
  echo "error: CFBundleVersion mismatch: app=$APP_BUILD_VER widget=$WIDGET_BUILD_VER" >&2
  exit 1
fi

# Strip macOS metadata and apply ad-hoc signature with standalone sandboxed App Group entitlement.
export COPYFILE_DISABLE=1
xattr -cr "$APP" 2>/dev/null || true
find "$APP" -name ".DS_Store" -delete 2>/dev/null || true

embed_and_verify_entitlements "$APP/CodegIslandDebug"
embed_and_verify_entitlements "$WIDGET/CodegIslandPanel223"

# Ensure executable permissions on app and widget binaries.
chmod 0755 "$APP/CodegIslandDebug" "$WIDGET/CodegIslandPanel223"

# Stage RootHide iphoneos-arm64e .deb (standard Applications/ layout, NO /var/jb prefix).
DEB_VERSION="${PKG_VERSION:-${APP_SHORT_VER}-${APP_BUILD_VER}}"
DEB_STAGE="$BUILD_DIR/deb-stage"
rm -rf "$DEB_STAGE"
mkdir -p "$DEB_STAGE/DEBIAN" "$DEB_STAGE/Applications"
cp -R "$APP" "$DEB_STAGE/Applications/$APP_NAME"
find "$DEB_STAGE" -name ".DS_Store" -delete 2>/dev/null || true
xattr -cr "$DEB_STAGE" 2>/dev/null || true

INSTALLED_KB="$(du -sk "$DEB_STAGE/Applications" | awk '{print $1}')"

cat > "$DEB_STAGE/DEBIAN/control" <<EOF
Package: ${PACKAGE_ID}
Name: Codeg Island Debug
Version: ${DEB_VERSION}
Architecture: iphoneos-arm64e
Maintainer: Codeg Debug <debug@codeg.local>
Author: Codeg Debug <debug@codeg.local>
Section: Utilities
Depends: firmware (>= 17.3)
Installed-Size: ${INSTALLED_KB}
Description: Standalone iOS 17.3 Dynamic Island and Lock Screen Live Activity debug simulator (public APIs only, local simulated data, sandboxed, no credentials or background daemon).
EOF

cat > "$DEB_STAGE/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ] || [ "$1" = "triggered" ]; then
  APP_PATH="/Applications/CodegIslandDebug.app"
  if command -v jbroot >/dev/null 2>&1; then
    APP_PATH="$(jbroot /Applications/CodegIslandDebug.app)"
  fi
  if command -v uicache >/dev/null 2>&1; then
    uicache -p "$APP_PATH" || echo "Island Debug: app registration failed; refresh the icon cache" >&2
  fi
fi
exit 0
EOF

cat > "$DEB_STAGE/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "remove" ] || [ "$1" = "purge" ]; then
  APP_PATH="/Applications/CodegIslandDebug.app"
  if command -v jbroot >/dev/null 2>&1; then
    APP_PATH="$(jbroot /Applications/CodegIslandDebug.app)"
  fi
  if command -v uicache >/dev/null 2>&1; then
    uicache -u "$APP_PATH" || true
  fi
fi
exit 0
EOF

chmod 0644 "$DEB_STAGE/DEBIAN/control"
chmod 0755 "$DEB_STAGE/DEBIAN/postinst" "$DEB_STAGE/DEBIAN/prerm"

DEB_PATH="$BUILD_DIR/${PACKAGE_ID}_${DEB_VERSION}_iphoneos-arm64e.deb"
rm -f "$DEB_PATH" "$DEB_PATH.sha256"

DPKG_ARGS=(-Z"$DEB_COMPRESSION")
if dpkg-deb --help 2>&1 | grep -q -- "--root-owner-group"; then
  DPKG_ARGS+=(--root-owner-group)
fi
dpkg-deb "${DPKG_ARGS[@]}" -b "$DEB_STAGE" "$DEB_PATH"

echo "--- Verifying RootHide .deb metadata ---"
dpkg-deb -I "$DEB_PATH"
dpkg-deb -I "$DEB_PATH" | grep -q "Architecture: iphoneos-arm64e"
dpkg-deb -I "$DEB_PATH" | grep -q "Package: ${PACKAGE_ID}"

DEB_CONTENTS="$(dpkg-deb -c "$DEB_PATH")"
grep -q "Applications/${APP_NAME}/Info.plist" <<<"$DEB_CONTENTS"
grep -q "Applications/${APP_NAME}/PlugIns/CodegIslandPanel223.appex/Info.plist" <<<"$DEB_CONTENTS"
if grep -q "var/jb" <<<"$DEB_CONTENTS"; then
  echo "error: .deb archive must not contain hardcoded var/jb paths" >&2
  exit 1
fi
if grep -q "/var/jb" "$DEB_STAGE/DEBIAN/postinst" "$DEB_STAGE/DEBIAN/prerm"; then
  echo "error: maintainer scripts must not hardcode /var/jb" >&2
  exit 1
fi

shasum -a 256 "$DEB_PATH" | tee "$DEB_PATH.sha256"

IPA_PATH=""
IPA_SHA="skipped"
if [[ "$BUILD_IPA" == "1" ]]; then
  IPA_STAGE="$BUILD_DIR/ipa-stage"
  rm -rf "$IPA_STAGE"
  mkdir -p "$IPA_STAGE/Payload"
  cp -R "$APP" "$IPA_STAGE/Payload/$APP_NAME"
  IPA_PATH="$BUILD_DIR/CodegIslandDebug-unsigned.ipa"
  rm -f "$IPA_PATH" "$IPA_PATH.sha256"
  (cd "$IPA_STAGE" && zip -X -r -y "$IPA_PATH" Payload)
  unzip -l "$IPA_PATH" | grep -q "Payload/${APP_NAME}/PlugIns/CodegIslandPanel223.appex/Info.plist"
  shasum -a 256 "$IPA_PATH" | tee "$IPA_PATH.sha256"
  IPA_SHA="$(cut -d' ' -f1 "$IPA_PATH.sha256")"
fi

{
  echo "xcode=$(xcodebuild -version | tr '\n' ' ')"
  echo "sdk=$(xcrun --sdk iphoneos --show-sdk-version)"
  echo "xcodegen=$(xcodegen --version)"
  echo "dpkg=$(dpkg-deb --version | head -n 1)"
  echo "configuration=$CONFIGURATION"
  echo "package_id=$PACKAGE_ID"
  echo "deb_version=$DEB_VERSION"
  echo "deb_arch=iphoneos-arm64e"
  echo "bundle_id=$APP_BUNDLE_ID"
  echo "widget_bundle_id=$WIDGET_BUNDLE_ID"
  echo "app_group=$APP_GROUP_ID"
  echo "cf_bundle_version=$APP_BUILD_VER"
  echo "deb_path=$DEB_PATH"
  echo "deb_sha256=$(cut -d' ' -f1 "$DEB_PATH.sha256")"
  echo "ipa_path=${IPA_PATH:-none}"
  echo "ipa_sha256=$IPA_SHA"
} | tee "$BUILD_DIR/build-info.txt"

echo "Built RootHide deb: $DEB_PATH"
if [[ -n "$IPA_PATH" ]]; then
  echo "Built isomorphic unsigned IPA: $IPA_PATH"
fi
