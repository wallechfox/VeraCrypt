#!/bin/bash
# Build VeraCrypt GUI for Ubuntu 16.04 arm64.
# Runs INSIDE the ubuntu:16.04 (arm64) container as root; the repo is mounted at /src.
set -euxo pipefail

export DEBIAN_FRONTEND=noninteractive
echo "Container: $(uname -m) $(. /etc/os-release; echo "$PRETTY_NAME")"
gcc --version | head -1

STAGE=/src/.ci-stage
rm -rf "$STAGE"
mkdir -p "$STAGE/root" "$STAGE/dist"

# ---- apt: xenial arm64 packages live on ports.ubuntu.com ----
if ! grep -q 'ports.ubuntu.com' /etc/apt/sources.list; then
  sed -i \
    -e 's#http://archive.ubuntu.com/ubuntu/#http://ports.ubuntu.com/ubuntu-ports/#g' \
    -e 's#http://security.ubuntu.com/ubuntu/#http://ports.ubuntu.com/ubuntu-ports/#g' \
    /etc/apt/sources.list
fi
apt-get update
apt-get install -y --no-install-recommends \
  build-essential pkg-config ca-certificates \
  libfuse-dev libpcsclite-dev libgtk-3-dev \
  libx11-dev libxext-dev libxinerama-dev libxtst-dev libxrender-dev libxi-dev libsm-dev libice-dev \
  file xz-utils gettext dpkg-dev python3 bzip2
# makeself (xenial universe) is optional: only needed for the self-extracting installer
apt-get install -y --no-install-recommends makeself || echo "WARN: makeself not installed"

WX_ROOT=/src/.ci/wxWidgets-3.2.5
[ -f "$WX_ROOT/configure" ] || { echo "ERROR: wxWidgets sources missing at $WX_ROOT"; exit 1; }

cd /src/src

# GCC 5.4 (16.04) defaults to gnu++98. VeraCrypt's Makefile only sets -std for
# GCC <4.8, ==4.8 and >=11, so GCC 5.x would compile wxWidgets 3.2 headers as
# C++98 and fail. Force C++11 explicitly.
EXTRA_CXXFLAGS="-std=gnu++11"

echo "== Building minimal static wxWidgets 3.2.5 (GTK3) =="
make WXSTATIC=1 WX_ROOT="$WX_ROOT" -j"$(nproc)" wxbuild

echo "== Building VeraCrypt GUI (static wxWidgets) =="
make WXSTATIC=1 NOTEST=1 TC_EXTRA_CXXFLAGS="$EXTRA_CXXFLAGS" INSTALL_APPIMAGE_FILES=0 -j"$(nproc)"

echo "== Self-test =="
./Main/veracrypt --text --test
./Main/veracrypt --text --version

VER=$(awk -F'"' '/^[[:space:]]*#define[[:space:]]+VERSION_STRING[[:space:]]*"/ {print $2; exit}' Common/Tcdefs.h)
echo "VeraCrypt version: $VER"

echo "== Staging install & packages =="
make WXSTATIC=1 NOTEST=1 TC_EXTRA_CXXFLAGS="$EXTRA_CXXFLAGS" INSTALL_APPIMAGE_FILES=0 install DESTDIR="$STAGE/root"
make WXSTATIC=1 NOTEST=1 TC_EXTRA_CXXFLAGS="$EXTRA_CXXFLAGS" INSTALL_APPIMAGE_FILES=0 package

OUT=/src/out/dist
rm -rf "$OUT"
mkdir -p "$OUT"

cp -v Main/veracrypt "$OUT/veracrypt"
cp -v Setup/Linux/veracrypt_"${VER}"_*.tar.gz "$OUT/"
if [ -f "Setup/Linux/veracrypt-${VER}-setup-gui-arm64" ]; then
  cp -v "Setup/Linux/veracrypt-${VER}-setup-gui-arm64" "$OUT/"
fi
ls -l Setup/Linux/ || true

# ---- .deb built from the staged /usr tree ----
DEBROOT="$STAGE/deb"
rm -rf "$DEBROOT"
mkdir -p "$DEBROOT/DEBIAN"
cp -a "$STAGE/root/usr" "$DEBROOT/usr"
SIZE=$(du -sk "$DEBROOT/usr" | cut -f1)
cat > "$DEBROOT/DEBIAN/control" <<EOF
Package: veracrypt
Version: ${VER}-1~16.04
Architecture: arm64
Maintainer: wallech <wallech@foxmail.com>
Installed-Size: ${SIZE}
Depends: libc6 (>= 2.23), libstdc++6, libgtk-3-0 (>= 3.10), libfuse2, libpcsclite1, libglib2.0-0, libpango-1.0-0, libcairo2, libgdk-pixbuf2.0-0, libatk1.0-0, libx11-6, libxext6, libxrender1, libxinerama1, libxi6, libxtst6, libsm6, libice6, libxfixes3
Section: utils
Priority: optional
Description: VeraCrypt disk encryption (Ubuntu 16.04 arm64 GUI build)
 VeraCrypt is free open-source disk encryption software.
 Built inside Ubuntu 16.04 (glibc 2.23, GCC 5.4) for arm64/aarch64 with a
 statically linked minimal wxWidgets 3.2.5 (GTK3).
EOF
dpkg-deb --build -Zxz "$DEBROOT" "$OUT/veracrypt_${VER}-1~16.04_arm64.deb"
dpkg-deb --info "$OUT/veracrypt_${VER}-1~16.04_arm64.deb"

# ---- build info ----
{
  echo "VeraCrypt ${VER} - Ubuntu 16.04 arm64 (aarch64) GUI build"
  echo "Source commit: $(git -C /src rev-parse HEAD 2>/dev/null || echo unknown)"
  echo "Built (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Container: $(. /etc/os-release; echo "$PRETTY_NAME") ($(uname -m))"
  echo "GCC: $(gcc --version | head -1)"
  echo "glibc: $(ldd --version | head -1)"
  echo "wxWidgets: 3.2.5 static minimal (GTK3)"
  echo
  echo "== file =="
  file Main/veracrypt
  echo
  echo "== NEEDED =="
  readelf -d Main/veracrypt | grep NEEDED || true
  echo
  echo "== highest GLIBC symbol versions =="
  objdump -T Main/veracrypt | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -5 || true
  echo
  echo "== highest GLIBCXX symbol versions =="
  objdump -T Main/veracrypt | grep -o 'GLIBCXX_[0-9.]*' | sort -Vu | tail -5 || true
} > "$OUT/BUILD-INFO.txt" 2>&1

echo "== sha256 =="
( cd "$OUT" && for f in *; do [ "$f" = "BUILD-INFO.txt" ] || sha256sum "$f"; done | tee -a BUILD-INFO.txt )
ls -lhSD "$OUT"
