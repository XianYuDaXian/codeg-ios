#!/usr/bin/env bash
# Apply RootHide signing only to the staged DEB copy.
set -euo pipefail
export COPYFILE_DISABLE=1
BUILD_DIR="$(cd "$(dirname "$0")/../build/ipa" && pwd)"
APP_NAME=Codeg.app
APP="$BUILD_DIR/stage/Payload/$APP_NAME"
APP_SHORT_VER="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Info.plist")"
APP_BUILD_VER="$(plutil -extract CFBundleVersion raw -o - "$APP/Info.plist")"
PACKAGE_ID=app.codeg.mobile
DEB_COMPRESSION=gzip
for exe in Codeg PlugIns/CodegWidget.appex/CodegWidget PlugIns/CodegShare.appex/CodegShare; do
  lipo "$APP/$exe" -verify_arch arm64
  test -x "$APP/$exe"
done

# Stage RootHide iphoneos-arm64e .deb (standard Applications/ layout, NO /var/jb prefix).
DEB_VERSION="${PKG_VERSION:-${APP_SHORT_VER}-${APP_BUILD_VER}}"
DEB_STAGE="$BUILD_DIR/deb-stage"
rm -rf "$DEB_STAGE"
mkdir -p "$DEB_STAGE/DEBIAN" "$DEB_STAGE/Applications"
cp -R "$APP" "$DEB_STAGE/Applications/$APP_NAME"
find "$DEB_STAGE" -name ".DS_Store" -delete 2>/dev/null || true
xattr -cr "$DEB_STAGE" 2>/dev/null || true

# Preserve the IPA entitlements and keep the audio updater grant local to the DEB host.
python3 - "$APP/Codeg" "$DEB_STAGE/Applications/$APP_NAME/Codeg" <<'PY'
import pathlib, plistlib, subprocess, sys, tempfile

def read(binary):
    return plistlib.loads(subprocess.check_output(['ldid', '-e', binary]))

source, host = sys.argv[1:]
key = 'com.apple.private.sessionkit.backgroundAudioUpdater'
expected = read(source)
if key in expected or 'group.app.codeg.mobile' not in expected.get('com.apple.security.application-groups', []):
    raise SystemExit('Unexpected IPA entitlements')
expected[key] = True
with tempfile.TemporaryDirectory() as directory:
    plist = pathlib.Path(directory) / 'RootHide.plist'
    plist.write_bytes(plistlib.dumps(expected))
    subprocess.run(['ldid', '-S' + str(plist), host], check=True)
if read(host) != expected:
    raise SystemExit('RootHide host entitlement verification failed')
PY

INSTALLED_KB="$(du -sk "$DEB_STAGE/Applications" | awk '{print $1}')"

cat > "$DEB_STAGE/DEBIAN/control" <<EOF
Package: ${PACKAGE_ID}
Name: Codeg
Version: ${DEB_VERSION}
Architecture: iphoneos-arm64e
Maintainer: Codeg <debug@codeg.local>
Author: Codeg <debug@codeg.local>
Section: Utilities
Depends: firmware (>= 17.3)
Installed-Size: ${INSTALLED_KB}
Description: Codeg mobile client with Share and Live Activity extensions for RootHide.
EOF

cat > "$DEB_STAGE/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ] || [ "$1" = "triggered" ]; then
  APP_PATH="/Applications/Codeg.app"
  if command -v jbroot >/dev/null 2>&1; then
    APP_PATH="$(jbroot /Applications/Codeg.app)"
  fi
  if command -v uicache >/dev/null 2>&1; then
    uicache -p "$APP_PATH" || echo "Codeg: app registration failed; refresh the icon cache" >&2
  fi
fi
exit 0
EOF

cat > "$DEB_STAGE/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "remove" ] || [ "$1" = "purge" ]; then
  APP_PATH="/Applications/Codeg.app"
  if command -v jbroot >/dev/null 2>&1; then
    APP_PATH="$(jbroot /Applications/Codeg.app)"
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
grep -q "Applications/${APP_NAME}/PlugIns/CodegShare.appex/Info.plist" <<<"$DEB_CONTENTS"
grep -q "Applications/${APP_NAME}/PlugIns/CodegWidget.appex/Info.plist" <<<"$DEB_CONTENTS"
if grep -q "var/jb" <<<"$DEB_CONTENTS"; then
  echo "error: .deb archive must not contain hardcoded var/jb paths" >&2
  exit 1
fi
if grep -q "/var/jb" "$DEB_STAGE/DEBIAN/postinst" "$DEB_STAGE/DEBIAN/prerm"; then
  echo "error: maintainer scripts must not hardcode /var/jb" >&2
  exit 1
fi

shasum -a 256 "$DEB_PATH" | tee "$DEB_PATH.sha256"
