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
  python3 - "$PROJECT" "$SCHEME" <<'PY'
import re
import subprocess
import sys

project, scheme = sys.argv[1], sys.argv[2]
out = subprocess.check_output(
    ["xcodebuild", "-project", project, "-scheme", scheme, "-showdestinations"],
    text=True,
    stderr=subprocess.STDOUT,
)

def version(value):
    return tuple(int(part) if part.isdigit() else 0 for part in value.split("."))

found = []
for line in out.splitlines():
    if "platform:iOS Simulator" not in line or "name:iPhone" not in line:
        continue
    if "placeholder" in line.lower():
        continue
    name = re.search(r"name:([^,}]+)", line)
    system = re.search(r"OS:([^,}]+)", line)
    ident = re.search(r"id:([^,}]+)", line)
    if name and system and ident:
        found.append((
            version(system.group(1).strip()),
            name.group(1).strip(),
            ident.group(1).strip(),
        ))
if not found:
    sys.stderr.write(out)
    raise SystemExit("no iPhone simulator is installed")
found.sort()
print(f"platform=iOS Simulator,id={found[-1][2]}")
PY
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
  echo "sha256=$(cut -d' ' -f1 "$IPA.sha256")"
} | tee "$IPA_DIR/build-info.txt"

echo "unsigned IPA: $IPA"
