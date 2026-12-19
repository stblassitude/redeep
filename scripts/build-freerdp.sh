#!/bin/bash
# Build FreeRDP for Redeep (macOS, static libraries) and install the
# artifacts into vendor/.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR="$REPO_ROOT/vendor"
# The FreeRDP release to build. Renovate proposes updates (see renovate.json).
# renovate: datasource=github-tags depName=FreeRDP/FreeRDP
FREERDP_VERSION="3.35.0"
FREERDP_URL="https://github.com/FreeRDP/FreeRDP.git"
# FREERDP_SRC points at a FreeRDP checkout of your own, built as it is.
SRC_DIR="${FREERDP_SRC:-$REPO_ROOT/.freerdp-src}"
BUILD_DIR="$SRC_DIR/build-mac"

# --- 1. Fetch FreeRDP (shallow clone of the pinned release) ------------------
if [ ! -d "$SRC_DIR" ]; then
  echo "==> Cloning FreeRDP $FREERDP_VERSION into $SRC_DIR"
  git clone --depth 1 --branch "$FREERDP_VERSION" "$FREERDP_URL" "$SRC_DIR"
elif [ -z "${FREERDP_SRC:-}" ]; then
  # An existing checkout from an earlier run: move it to the pinned release.
  wanted="$(git -C "$SRC_DIR" rev-parse -q --verify "refs/tags/$FREERDP_VERSION^{commit}" || true)"
  if [ -z "$wanted" ] || [ "$wanted" != "$(git -C "$SRC_DIR" rev-parse HEAD)" ]; then
    echo "==> Checking out FreeRDP $FREERDP_VERSION in $SRC_DIR"
    git -C "$SRC_DIR" fetch --depth 1 "$FREERDP_URL" "refs/tags/$FREERDP_VERSION:refs/tags/$FREERDP_VERSION"
    git -C "$SRC_DIR" checkout -q --detach "refs/tags/$FREERDP_VERSION"
  fi
fi

# --- 2. Configure + build ------------------------------------------------------
echo "==> Configuring FreeRDP (static, minimal channels)"
cmake -B "$BUILD_DIR" -S "$SRC_DIR" \
  -G "Unix Makefiles" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DBUILD_SHARED_LIBS=OFF \
  -DWITH_CLIENT=OFF \
  -DWITH_CLIENT_SDL=OFF \
  -DWITH_SERVER=OFF \
  -DWITH_MANPAGES=OFF \
  -DWITH_SAMPLE=OFF \
  -DWITH_FFMPEG=OFF \
  -DWITH_SWSCALE=OFF \
  -DWITH_CAIRO=OFF \
  -DWITH_X11=OFF \
  -DWITH_MACAUDIO=OFF \
  -DWITH_OPUS=OFF \
  -DWITH_INTERNAL_RC4=ON \
  -DWITH_INTERNAL_MD4=ON \
  -DWITH_INTERNAL_MD5=ON \
  -DWITH_OPENSSL=ON \
  -DWITH_AAD=OFF \
  -DWITH_CLIENT_CHANNELS=ON \
  -DWITH_CLIENT_COMMON=ON \
  -DWITH_CHANNELS=ON \
  -DWITH_THIRD_PARTY=OFF \
  -DCHANNEL_URBDRC=OFF \
  -DCHANNEL_PRINTER=OFF \
  -DCHANNEL_PARALLEL=OFF \
  -DCHANNEL_SERIAL=OFF \
  -DCHANNEL_DRIVE=OFF \
  -DCHANNEL_SMARTCARD=OFF \
  -DCHANNEL_AUDIN=OFF \
  -DCHANNEL_VIDEO=OFF \
  -DCHANNEL_TELEMETRY=OFF \
  -DCHANNEL_REMDESK=OFF \
  -DCHANNEL_ENCOMSP=OFF \
  -DCHANNEL_RAIL=OFF \
  -DCHANNEL_LOCATION=OFF \
  -DCHANNEL_RDPEMSC=OFF \
  -DCHANNEL_RDPECAM=OFF \
  -DCHANNEL_RDPDR=OFF \
  -DCHANNEL_RDPSND=OFF \
  -DCHANNEL_ECHO=OFF \
  -DCHANNEL_GEOMETRY=OFF \
  -DCHANNEL_AINPUT=OFF \
  -DCHANNEL_RDPEI=OFF

echo "==> Building FreeRDP (this takes a few minutes)"
cmake --build "$BUILD_DIR" -j"$(sysctl -n hw.ncpu)"

# --- 3. Install artifacts into vendor/ -----------------------------------------
echo "==> Installing artifacts into $VENDOR"
mkdir -p "$VENDOR/lib" "$VENDOR/include/freerdp" "$VENDOR/include/winpr"

cp "$BUILD_DIR/winpr/libwinpr/libwinpr3.a"      "$VENDOR/lib/"
cp "$BUILD_DIR/libfreerdp/libfreerdp3.a"        "$VENDOR/lib/"
cp "$BUILD_DIR/client/common/libfreerdp-client3.a" "$VENDOR/lib/"

# OpenSSL, jansson and uriparser are vendored as dynamic libraries and
# bundled in the app's Frameworks directory at packaging time.
OPENSSL_LIBDIR="$(pkg-config --variable=libdir openssl 2>/dev/null || true)"
if [ -z "$OPENSSL_LIBDIR" ]; then
  OPENSSL_LIBDIR="/opt/homebrew/opt/openssl@4/lib"
fi
for lib in libssl.4.dylib libcrypto.4.dylib; do
  if [ -f "$OPENSSL_LIBDIR/$lib" ]; then
    cp -Lf "$OPENSSL_LIBDIR/$lib" "$VENDOR/lib/"
  fi
done
ln -sf libssl.4.dylib "$VENDOR/lib/libssl.dylib"
ln -sf libcrypto.4.dylib "$VENDOR/lib/libcrypto.dylib"

JANSSON_LIBDIR="$(pkg-config --variable=libdir jansson 2>/dev/null || true)"
if [ -z "$JANSSON_LIBDIR" ]; then
  JANSSON_LIBDIR="/opt/homebrew/opt/jansson/lib"
fi
if [ -f "$JANSSON_LIBDIR/libjansson.4.dylib" ]; then
  cp -Lf "$JANSSON_LIBDIR/libjansson.4.dylib" "$VENDOR/lib/"
  ln -sf libjansson.4.dylib "$VENDOR/lib/libjansson.dylib"
fi

# NOTE: the pkg-config name is "liburiparser" (liburiparser.pc), not "uriparser".
URIPARSER_LIBDIR="$(pkg-config --variable=libdir liburiparser 2>/dev/null || true)"
if [ -z "$URIPARSER_LIBDIR" ]; then
  URIPARSER_LIBDIR="/opt/homebrew/opt/uriparser/lib"
fi
if [ -f "$URIPARSER_LIBDIR/liburiparser.1.dylib" ]; then
  cp -Lf "$URIPARSER_LIBDIR/liburiparser.1.dylib" "$VENDOR/lib/liburiparser.1.dylib"
  ln -sf liburiparser.1.dylib "$VENDOR/lib/liburiparser.dylib"
fi

# openssl headers are needed by freerdp/crypto (installed next to vendor headers)
OPENSSL_INCLUDE="$(pkg-config --variable=includedir openssl 2>/dev/null || true)"
if [ -z "$OPENSSL_INCLUDE" ]; then
  OPENSSL_INCLUDE="/opt/homebrew/opt/openssl@4/include"
fi
mkdir -p "$VENDOR/include/openssl"
cp -R "$OPENSSL_INCLUDE/openssl/." "$VENDOR/include/openssl/" 2>/dev/null || true

cp -R "$SRC_DIR/include/freerdp/." "$VENDOR/include/freerdp/"
cp -R "$SRC_DIR/winpr/include/winpr/." "$VENDOR/include/winpr/"

# generated headers
cp "$BUILD_DIR/include/freerdp/version.h" \
   "$BUILD_DIR/include/freerdp/config.h" \
   "$BUILD_DIR/include/freerdp/buildflags.h" \
   "$BUILD_DIR/include/freerdp/build-config.h" \
   "$BUILD_DIR/include/freerdp/settings_keys.h" \
   "$VENDOR/include/freerdp/"

cp "$BUILD_DIR/winpr/include/winpr/version.h" \
   "$BUILD_DIR/winpr/include/winpr/config.h" \
   "$BUILD_DIR/winpr/include/winpr/buildflags.h" \
   "$BUILD_DIR/winpr/include/winpr/build-config.h" \
   "$VENDOR/include/winpr/"

echo "==> Done. Vendor tree:"
find "$VENDOR" -maxdepth 3 | sort
