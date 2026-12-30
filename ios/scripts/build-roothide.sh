#!/usr/bin/env bash
# Apply RootHide signing only to the staged DEB copy.
set -euo pipefail
export COPYFILE_DISABLE=1
BUILD_DIR="$(cd "$(dirname "$0")/../build/ipa" && pwd)"
TOOLS_LDID="$(cd "$(dirname "$0")/.." && pwd)/build/tools/ldid"
if ! command -v ldid >/dev/null 2>&1 && [[ -x "$TOOLS_LDID/ldid" ]]; then
  export PATH="$TOOLS_LDID:$PATH"
fi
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

if command -v dpkg-deb >/dev/null 2>&1; then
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
else
  echo "dpkg-deb not found; building standard .deb archive with Python"
  python3 - "$DEB_STAGE" "$DEB_PATH" "$PACKAGE_ID" "$APP_NAME" <<'PY'
import io, os, stat, sys, tarfile, time

stage, deb_path, pkg_id, app_name = sys.argv[1:]
now = int(time.time())

def make_tar_gz(root_dir, include_dir):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", format=tarfile.GNU_FORMAT) as tf:
        base = os.path.join(root_dir, include_dir) if include_dir else root_dir
        def add_entry(full_path, arcname):
            st = os.lstat(full_path)
            ti = tarfile.TarInfo(name=arcname)
            ti.mtime = now
            ti.uid = 0
            ti.gid = 0
            ti.uname = "root"
            ti.gname = "root"
            ti.mode = stat.S_IMODE(st.st_mode)
            if stat.S_ISLNK(st.st_mode):
                ti.type = tarfile.SYMTYPE
                ti.linkname = os.readlink(full_path)
                tf.addfile(ti)
            elif stat.S_ISDIR(st.st_mode):
                ti.type = tarfile.DIRTYPE
                tf.addfile(ti)
                for name in sorted(os.listdir(full_path)):
                    if name == ".DS_Store" or name.startswith("._"):
                        continue
                    if not include_dir and name == "DEBIAN":
                        continue
                    child_full = os.path.join(full_path, name)
                    child_arc = "./" + name if arcname == "." else arcname.rstrip("/") + "/" + name
                    add_entry(child_full, child_arc)
            elif stat.S_ISREG(st.st_mode):
                ti.type = tarfile.REGTYPE
                ti.size = st.st_size
                with open(full_path, "rb") as f:
                    tf.addfile(ti, f)
        add_entry(base, ".")
    return buf.getvalue()

def ar_member(name, data):
    header = f"{name:<16}{now:<12}{0:<6}{0:<6}{'100644':<8}{len(data):<10}`\n".encode("ascii")
    assert len(header) == 60
    pad = b"\n" if len(data) % 2 else b""
    return header + data + pad

debian_binary = b"2.0\n"
control_tgz = make_tar_gz(stage, "DEBIAN")
data_tgz = make_tar_gz(stage, "")

with open(deb_path, "wb") as out:
    out.write(b"!<arch>\n")
    out.write(ar_member("debian-binary", debian_binary))
    out.write(ar_member("control.tar.gz", control_tgz))
    out.write(ar_member("data.tar.gz", data_tgz))

# Verify generated .deb structure and metadata.
with open(deb_path, "rb") as f:
    raw = f.read()
if not raw.startswith(b"!<arch>\n"):
    raise SystemExit("error: invalid ar magic")
pos = 8
members = {}
while pos < len(raw):
    hdr = raw[pos:pos + 60]
    name = hdr[:16].decode("ascii").strip()
    size = int(hdr[48:58].decode("ascii").strip())
    pos += 60
    members[name] = raw[pos:pos + size]
    pos += size + (size % 2)
assert list(members.keys()) == ["debian-binary", "control.tar.gz", "data.tar.gz"], f"unexpected members: {list(members.keys())}"
assert members["debian-binary"] == b"2.0\n"

with tarfile.open(fileobj=io.BytesIO(members["control.tar.gz"]), mode="r:gz") as ctf:
    ctrl_names = ctf.getnames()
    assert "./control" in ctrl_names, f"missing ./control in {ctrl_names}"
    ctrl_text = ctf.extractfile("./control").read().decode("utf-8")
print("--- Verifying RootHide .deb metadata ---")
print(ctrl_text)
assert "Architecture: iphoneos-arm64e" in ctrl_text
assert f"Package: {pkg_id}" in ctrl_text

with tarfile.open(fileobj=io.BytesIO(members["data.tar.gz"]), mode="r:gz") as dtf:
    names = set(dtf.getnames())
for required in [
    f"./Applications/{app_name}/Info.plist",
    f"./Applications/{app_name}/PlugIns/CodegShare.appex/Info.plist",
    f"./Applications/{app_name}/PlugIns/CodegWidget.appex/Info.plist",
]:
    if required not in names:
        raise SystemExit(f"error: .deb archive missing {required}")
if any("var/jb" in n for n in names):
    raise SystemExit("error: .deb archive must not contain hardcoded var/jb paths")
PY
fi

if grep -q "/var/jb" "$DEB_STAGE/DEBIAN/postinst" "$DEB_STAGE/DEBIAN/prerm"; then
  echo "error: maintainer scripts must not hardcode /var/jb" >&2
  exit 1
fi

shasum -a 256 "$DEB_PATH" | tee "$DEB_PATH.sha256"
