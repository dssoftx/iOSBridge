#!/usr/bin/env bash
# scripts/build-deps_win.sh
#
# Windows counterpart of build-deps.sh / build-deps_linux.sh. Builds the full
# libimobiledevice stack from source inside MSYS2 (UCRT64) and bundles every
# .exe plus the exact DLLs they need, flat, into build/native/win/bin, which
# electron-builder ships as extraResources ("bin") — same layout as mac/linux.
# Nothing is read from C:\iCures any more.
#
# Run from an MSYS2 UCRT64 shell (NOT the plain MSYS shell):
#   C:\msys64\ucrt64.exe      (or: C:\msys64\usr\bin\bash.exe -lc with MSYSTEM=UCRT64)
#   bash scripts/build-deps_win.sh           # build and bundle
#   bash scripts/build-deps_win.sh --clean   # wipe staging + output first
#
# Prerequisites are installed automatically with pacman.

set -euo pipefail

if [[ "${MSYSTEM:-}" != "UCRT64" ]]; then
  echo "ERROR: run this from an MSYS2 UCRT64 shell (MSYSTEM=$MSYSTEM)"; exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
STAGING="$REPO_ROOT/build/deps-staging-win"
OUT_BIN="$REPO_ROOT/build/native/win/bin"

if [[ "${1:-}" == "--clean" ]]; then
  echo "[clean] Wiping $STAGING and $REPO_ROOT/build/native/win"
  rm -rf "$STAGING" "$REPO_ROOT/build/native/win"
fi
mkdir -p "$STAGING" "$OUT_BIN"

# ── Toolchain + libraries from MSYS2 ──────────────────────────────────────
echo "━━━ pacman prerequisites ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
pacman -S --needed --noconfirm \
  git make autoconf automake libtool pkgconf patch sed vim \
  mingw-w64-ucrt-x86_64-toolchain \
  mingw-w64-ucrt-x86_64-libusb mingw-w64-ucrt-x86_64-libzip \
  mingw-w64-ucrt-x86_64-curl-winssl mingw-w64-ucrt-x86_64-openssl \
  mingw-w64-ucrt-x86_64-libxml2 mingw-w64-ucrt-x86_64-readline \
  mingw-w64-ucrt-x86_64-zlib mingw-w64-ucrt-x86_64-bzip2 mingw-w64-ucrt-x86_64-xz \
  mingw-w64-ucrt-x86_64-zstd mingw-w64-ucrt-x86_64-pkgconf

CPUS=$(nproc 2>/dev/null || echo 4)
STAGING_POSIX="$(cygpath -u "$STAGING")"
OUT_BIN_POSIX="$(cygpath -u "$OUT_BIN")"

export PKG_CONFIG_PATH="$STAGING_POSIX/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
export LDFLAGS="-L$STAGING_POSIX/lib${LDFLAGS:+ $LDFLAGS}"
export CPPFLAGS="-I$STAGING_POSIX/include${CPPFLAGS:+ $CPPFLAGS}"
export PATH="$STAGING_POSIX/bin:$PATH"

BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT
cd "$BUILD_DIR"

build_repo() {
  local url="$1"; shift
  local name="${url##*/}"; name="${name%.git}"
  echo ""
  echo "━━━ $name ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  git clone --depth=1 "$url" "$name"
  pushd "$name" > /dev/null
  ./autogen.sh "$@" --prefix="$STAGING_POSIX" --libdir="$STAGING_POSIX/lib" \
    --disable-static --enable-shared
  make -j"$CPUS"
  make install
  popd > /dev/null
}

build_repo "https://github.com/libimobiledevice/libplist"              --without-cython
build_repo "https://github.com/libimobiledevice/libimobiledevice-glue"
build_repo "https://github.com/libimobiledevice/libusbmuxd"
build_repo "https://github.com/libimobiledevice/libtatsu"
build_repo "https://github.com/libimobiledevice/libimobiledevice"      --without-cython --with-openssl --without-gnutls
build_repo "https://github.com/OliTheRepairDude/libideviceactivation"
build_repo "https://github.com/libimobiledevice/libirecovery"
build_repo "https://github.com/libimobiledevice/idevicerestore"
build_repo "https://github.com/libimobiledevice/ideviceinstaller"

# ── Collect binaries ───────────────────────────────────────────────────────
echo ""
echo "━━━ Collecting binaries ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
BINARIES=(
  ideviceinfo idevice_id idevicediagnostics ideviceenterrecovery
  idevicebackup2 idevicepair iproxy irecovery ideviceactivation idevicerestore
  ideviceinstaller afcclient ideviceimagemounter
)
for b in "${BINARIES[@]}"; do
  if [[ -f "$STAGING_POSIX/bin/$b.exe" ]]; then
    cp -L "$STAGING_POSIX/bin/$b.exe" "$OUT_BIN/$b.exe"
    echo "  ✓ $b"
  else
    echo "  ✗ MISSING: $b — check build output above"
    [[ "$b" == afcclient || "$b" == ideviceimagemounter ]] || exit 1
  fi
done

# ── gaster (checkm8 pwn-DFU) ───────────────────────────────────────────────
# Same unbuffered-stdout patch as the mac/linux scripts. Best-effort: if
# upstream doesn't compile under MinGW the rest of the bundle is still valid.
echo ""
echo "━━━ Building gaster ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
if git clone --depth=1 https://github.com/verygenericname/gaster gaster-src && pushd gaster-src > /dev/null; then
  sed -i.bak 's/\(usb_handle_t handle;\)/\1\n\n\tsetvbuf(stdout, NULL, _IONBF, 0);/' gaster.c
  for p in payload_A9 payload_A7 payload_notA9 payload_notA9_armv7 payload_handle_checkm8_request payload_handle_checkm8_request_armv7; do
    xxd -iC "$p.bin" "$p.h"
  done
  if cc -DHAVE_LIBUSB gaster.c lzfse.c -o gaster.exe -lusb-1.0 -lcrypto -lws2_32 -Os; then
    cp gaster.exe "$OUT_BIN/gaster.exe"
    BINARIES+=(gaster)
    echo "  ✓ gaster"
  else
    echo "  ⚠ gaster failed to compile on MinGW — Pwned DFU via gaster will be unavailable"
  fi
  popd > /dev/null
fi

# ── Bundle DLLs ────────────────────────────────────────────────────────────
# ldd resolves each exe's DLLs; anything under /ucrt64 or the staging prefix
# is ours to ship, anything under /c/Windows is the OS and must NOT be copied.
echo ""
echo "━━━ Collecting DLLs ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
# Anything NOT under the Windows directory is ours to ship. Deliberately a
# blacklist of the OS, not a whitelist of our own paths: the repo/staging
# location differs per machine (C:\Users\... locally, D:\a\... on GitHub
# runners), and a path whitelist silently skipped our own DLLs in CI.
OS_DLL_RE='^/[a-z]/windows/'
collect_dlls() {
  local src="$1" dll
  while IFS= read -r dll; do
    [[ -f "$dll" ]] || continue
    local name; name="$(basename "$dll")"
    [[ -f "$OUT_BIN/$name" ]] && continue
    cp -L "$dll" "$OUT_BIN/$name"
    echo "  + $name"
    collect_dlls "$OUT_BIN/$name"
  done < <(ldd "$src" 2>/dev/null | awk '/=>/ {print $3}' | grep -i -v -E "$OS_DLL_RE" || true)
}
for f in "$OUT_BIN"/*.exe; do collect_dlls "$f"; done

# Fail the build if anything still can't be resolved from the bundle alone.
echo ""
echo "━━━ Verifying bundle is self-contained ━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
bad=0
for f in "$OUT_BIN"/*.exe; do
  if ldd "$f" 2>/dev/null | grep -i -E 'not found' ; then echo "  ✗ $(basename "$f") has unresolved DLLs"; bad=1; fi
  # Every resolved DLL must live in the bundle itself or be a Windows OS DLL.
  stray="$(ldd "$f" 2>/dev/null | awk '/=>/ {print $3}' | grep -i -v -E "$OS_DLL_RE" | grep -v -F "$OUT_BIN_POSIX/" || true)"
  if [[ -n "$stray" ]]; then
    echo "$stray"; echo "  ✗ $(basename "$f") resolves DLLs from outside the bundle"; bad=1
  fi
done
# Also check the DLLs themselves (they have dependencies too).
for f in "$OUT_BIN"/*.dll; do
  stray="$(ldd "$f" 2>/dev/null | awk '/=>/ {print $3}' | grep -i -v -E "$OS_DLL_RE" | grep -v -F "$OUT_BIN_POSIX/" || true)"
  if [[ -n "$stray" ]]; then
    echo "$stray"; echo "  ✗ $(basename "$f") resolves DLLs from outside the bundle"; bad=1
  fi
done
[[ $bad -eq 0 ]] || { echo "ERROR: bundle is not self-contained"; exit 1; }

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
printf "  Done!  %s  (%d files)\n" "$OUT_BIN" "$(ls "$OUT_BIN" | wc -l | tr -d ' ')"
echo "  Next: npm run build:win"
