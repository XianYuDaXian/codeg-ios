#!/usr/bin/env bash
# Generate the XcodeGen project, optionally run simulator tests, then package
# an unsigned arm64 IPA. Does not sign, notarize, or publish a release.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
IOS="$ROOT/ios"
PROJECT="$IOS/Codeg.xcodeproj"
SCHEME="Codeg"
CONFIGURATION="${CONFIGURATION:-Release}"
XCODE_VERSION="${XCODE_VERSION:-16.4}"
XCODEGEN_VERSION="${XCODEGEN_VERSION:-2.49.1}"
DERIVED="${DERIVED_DATA_PATH:-$IOS/build/DerivedData}"
IPA_DIR="$IOS/build/ipa"

case "${RUN_TESTS:-true}" in
  false|0|no|NO) RUN_TESTS=0 ;;
  *) RUN_TESTS=1 ;;
esac

select_xcode() {
  local app="/Applications/Xcode_${XCODE_VERSION}.app"
  if [[ -d "$app" ]]; then
    export DEVELOPER_DIR="$app/Contents/Developer"
  fi
  xcodebuild -version
  xcrun --sdk iphoneos --show-sdk-version
}

ensure_xcodegen() {
  if command -v xcodegen >/dev/null 2>&1; then
    local got
    got="$(xcodegen --version | awk '{print $NF}')"
    if [[ "$got" == "$XCODEGEN_VERSION" ]]; then
      return
    fi
    echo "replacing xcodegen $got with $XCODEGEN_VERSION"
  fi
  local dest="$IOS/build/tools/xcodegen-$XCODEGEN_VERSION"
  local zip="$IOS/build/tools/xcodegen-$XCODEGEN_VERSION.zip"
  mkdir -p "$IOS/build/tools"
  if [[ ! -x "$dest/xcodegen/bin/xcodegen" ]]; then
    curl -fsSL -o "$zip" "https://github.com/yonaskolb/XcodeGen/releases/download/${XCODEGEN_VERSION}/xcodegen.zip"
    echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  $zip" | shasum -a 256 -c -
    rm -rf "$dest"
    mkdir -p "$dest"
    unzip -q "$zip" -d "$dest"
  fi
  local bin=""
  if [[ -x "$dest/xcodegen/bin/xcodegen" ]]; then
    bin="$dest/xcodegen/bin/xcodegen"
  else
    bin="$(find "$dest" -type f -name xcodegen -print)"
    bin="${bin%%$'\n'*}"
  fi
  if [[ ! -x "$bin" ]]; then
    echo "xcodegen $XCODEGEN_VERSION archive has no executable" >&2
    exit 1
  fi
  export PATH="$(dirname "$bin"):$PATH"
}

pick_simulator() {
  xcrun simctl list runtimes >&2
  local id
  id="$(xcrun simctl create CodegTest com.apple.CoreSimulator.SimDeviceType.iPhone-16 com.apple.CoreSimulator.SimRuntime.iOS-18-5)"
  echo "platform=iOS Simulator,id=$id"
}

require_raw() {
  local plist="$1"
  local key="$2"
  local expected="$3"
  local got
  got="$(plutil -extract "$key" raw -o - "$plist")"
  if [[ "$got" != "$expected" ]]; then
    echo "$plist $key is '$got', expected '$expected'" >&2
    exit 1
  fi
}

require_arm64() {
  local binary="$1"
  local archs
  archs="$(lipo -archs "$binary")"
  echo "$binary: $archs"
  case " $archs " in
    *" arm64 "*) ;;
    *) echo "missing arm64" >&2; exit 1 ;;
  esac
  case " $archs " in
    *" x86_64 "*) echo "device build includes x86_64" >&2; exit 1 ;;
  esac
}

ensure_ldid() {
  if command -v ldid >/dev/null 2>&1; then
    return
  fi
  local arch url sha dest="$IOS/build/tools/ldid"
  arch="$(uname -m)"
  case "$arch" in
    arm64)
      url="https://github.com/ProcursusTeam/ldid/releases/download/v2.1.5-procursus8/ldid_macosx_arm64"
      sha="99b8c3052c188184e259b9c512f8ceb7c40ca89e44c99bb96b38c4bd635ff4df"
      ;;
    x86_64)
      url="https://github.com/ProcursusTeam/ldid/releases/download/v2.1.5-procursus8/ldid_macosx_x86_64"
      sha="d15baf446b7908b202210f3d852e8ba794c6fba4d7f83fe55f9db89b2a2ff9f6"
      ;;
    *)
      echo "unsupported macOS architecture for ldid: $arch" >&2
      exit 1
      ;;
  esac
  mkdir -p "$dest"
  if [[ ! -x "$dest/ldid" ]]; then
    curl -fsSL --retry 3 --connect-timeout 20 --max-time 60 -o "$dest/ldid" "$url"
    echo "$sha  $dest/ldid" | shasum -a 256 -c -
    chmod +x "$dest/ldid"
  fi
  export PATH="$dest:$PATH"
  if [[ -n "${GITHUB_PATH:-}" ]]; then
    echo "$dest" >> "$GITHUB_PATH"
  fi
  if ! command -v ldid >/dev/null 2>&1; then
    echo "ldid is required to embed the App Group entitlements" >&2
    exit 1
  fi
}

# TrollStore / TrollStore Lite keep the entitlements carried by the binary's
# ad-hoc signature. Embed the App Group so the app and both extensions can
# share the inbox container without an Apple-signed provisioning profile.
embed_entitlements() {
  local binary="$1"
  local entitlements="$2"
  xattr -cr "$binary" 2>/dev/null || true
  ldid -S"$entitlements" "$binary"
  if ! ldid -e "$binary" | grep -q "group.app.codeg.mobile"; then
    echo "entitlement missing after ldid: $binary" >&2
    exit 1
  fi
  echo "signed with App Group: $binary"
}

node "$IOS/scripts/check-ios-config.mjs"
select_xcode
ensure_xcodegen
xcodegen --version
(cd "$IOS" && xcodegen generate --spec "$IOS/project.yml")

if [[ "$RUN_TESTS" == "1" ]]; then
  DESTINATION="$(pick_simulator)"
  echo "simulator destination: $DESTINATION"
  xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination "$DESTINATION" \
    -derivedDataPath "$DERIVED" \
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
  build

APP="$DERIVED/Build/Products/${CONFIGURATION}-iphoneos/Codeg.app"
if [[ ! -d "$APP" ]]; then
  echo "missing $APP" >&2
  exit 1
fi
for plugin in CodegShare.appex CodegWidget.appex; do
  if [[ ! -d "$APP/PlugIns/$plugin" ]]; then
    echo "missing PlugIns/$plugin" >&2
    exit 1
  fi
done

require_arm64 "$APP/Codeg"
require_arm64 "$APP/PlugIns/CodegShare.appex/CodegShare"
require_arm64 "$APP/PlugIns/CodegWidget.appex/CodegWidget"
require_raw "$APP/Info.plist" CFBundleIdentifier app.codeg.mobile
require_raw "$APP/Info.plist" MinimumOSVersion 17.3
require_raw "$APP/Info.plist" NSAppTransportSecurity.NSAllowsLocalNetworking true
require_raw "$APP/Info.plist" NSSupportsLiveActivities true
require_raw "$APP/PlugIns/CodegShare.appex/Info.plist" CFBundleIdentifier app.codeg.mobile.share
require_raw "$APP/PlugIns/CodegShare.appex/Info.plist" NSExtension.NSExtensionPrincipalClass ShareViewController
require_raw "$APP/PlugIns/CodegShare.appex/Info.plist" NSExtension.NSExtensionPointIdentifier com.apple.share-services
require_raw "$APP/PlugIns/CodegWidget.appex/Info.plist" CFBundleIdentifier app.codeg.mobile.widget
require_raw "$APP/PlugIns/CodegWidget.appex/Info.plist" NSExtension.NSExtensionPointIdentifier com.apple.widgetkit-extension

rule="$(plutil -extract NSExtension.NSExtensionAttributes.NSExtensionActivationRule raw -o - "$APP/PlugIns/CodegShare.appex/Info.plist")"
for uti in public.item public.data public.content public.file-url public.image public.movie public.audio public.plain-text public.url; do
  case "$rule" in
    *"$uti"*) ;;
    *) echo "built activation rule missing $uti" >&2; exit 1 ;;
  esac
done

ENTITLEMENTS="$IOS/Supporting/AppGroup.entitlements"
if [[ ! -f "$ENTITLEMENTS" ]]; then
  echo "missing $ENTITLEMENTS" >&2
  exit 1
fi
ensure_ldid
embed_entitlements "$APP/Codeg" "$ENTITLEMENTS"
embed_entitlements "$APP/PlugIns/CodegShare.appex/CodegShare" "$ENTITLEMENTS"
embed_entitlements "$APP/PlugIns/CodegWidget.appex/CodegWidget" "$ENTITLEMENTS"

export COPYFILE_DISABLE=1
rm -rf "$IPA_DIR/stage"
mkdir -p "$IPA_DIR/stage/Payload"
cp -R "$APP" "$IPA_DIR/stage/Payload/Codeg.app"
IPA="$IPA_DIR/Codeg-unsigned.ipa"
rm -f "$IPA"
(cd "$IPA_DIR/stage" && zip -X -r -y "$IPA" Payload)
unzip -l "$IPA" | grep -q "Payload/Codeg.app/PlugIns/CodegShare.appex/Info.plist"
unzip -l "$IPA" | grep -q "Payload/Codeg.app/PlugIns/CodegWidget.appex/Info.plist"
shasum -a 256 "$IPA" | tee "$IPA.sha256"

{
  echo "xcode=$(xcodebuild -version | tr '\n' ' ')"
  echo "sdk=$(xcrun --sdk iphoneos --show-sdk-version)"
  echo "xcodegen=$(xcodegen --version)"
  echo "configuration=$CONFIGURATION"
  echo "bundle=app.codeg.mobile"
  echo "group=group.app.codeg.mobile"
  echo "entitlements=ldid:group.app.codeg.mobile"
  echo "sha256=$(cut -d' ' -f1 "$IPA.sha256")"
} | tee "$IPA_DIR/build-info.txt"

echo "unsigned IPA: $IPA"
