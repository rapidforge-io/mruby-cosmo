#!/usr/bin/env bash
#
# build.sh — Build an Actually Portable Executable (APE) of mruby
#             with the mruby-curl gem, statically linked against
#             libcurl + OpenSSL + zlib using the Cosmopolitan Libc toolchain.
#
# Usage:
#   ./build.sh            # full build (deps + mruby)
#   ./build.sh deps       # build only static dependencies
#   ./build.sh mruby      # build only mruby (deps must exist)
#   ./build.sh clean      # remove build artifacts
#
# Environment:
#   COSMO_ROOT   — path to cosmocc toolchain (default: ~/cosmocc)
#   JOBS         — parallel make jobs (default: 4)
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

: "${COSMO_ROOT:=$HOME/cosmocc}"
: "${JOBS:=4}"

SYSROOT="$SCRIPT_DIR/sysroot"
SOURCES="$SCRIPT_DIR/.sources"
MRUBY_DIR="$SCRIPT_DIR/mruby"

ZLIB_VERSION="1.3.1"
ZLIB_URL="https://github.com/madler/zlib/releases/download/v${ZLIB_VERSION}/zlib-${ZLIB_VERSION}.tar.gz"

OPENSSL_VERSION="1.1.1w"
OPENSSL_URL="https://github.com/openssl/openssl/releases/download/OpenSSL_1_1_1w/openssl-${OPENSSL_VERSION}.tar.gz"

CURL_VERSION="8.10.1"
CURL_URL="https://github.com/curl/curl/releases/download/curl-8_10_1/curl-${CURL_VERSION}.tar.gz"

ONIGURUMA_VERSION="6.9.9"
ONIGURUMA_URL="https://github.com/kkos/oniguruma/releases/download/v${ONIGURUMA_VERSION}/onig-${ONIGURUMA_VERSION}.tar.gz"

# ── Helpers ──────────────────────────────────────────────────────────
CC="$COSMO_ROOT/bin/cosmocc"
CXX="$COSMO_ROOT/bin/cosmoc++"
AR="$COSMO_ROOT/bin/cosmoar"

check_cosmocc() {
  if [ ! -x "$CC" ]; then
    echo "ERROR: cosmocc not found at $COSMO_ROOT/bin/cosmocc"
    echo "Download from https://cosmo.zip/pub/cosmocc/ and set COSMO_ROOT"
    exit 1
  fi
  echo "Using cosmocc: $($CC --version 2>&1 | head -1)"
}

download() {
  local url="$1" dest="$2"
  if [ ! -f "$dest" ]; then
    echo "  Downloading $(basename "$dest")..."
    curl -sL "$url" -o "$dest"
  fi
}

# ── Build zlib ───────────────────────────────────────────────────────
build_zlib() {
  echo "==> Building zlib ${ZLIB_VERSION}..."
  local src="$SOURCES/zlib-${ZLIB_VERSION}"

  download "$ZLIB_URL" "$SOURCES/zlib.tar.gz"
  [ -d "$src" ] || tar xzf "$SOURCES/zlib.tar.gz" -C "$SOURCES"

  cd "$src"

  local SRCS="adler32.c crc32.c deflate.c infback.c inffast.c inflate.c
              inftrees.c trees.c zutil.c compress.c uncompr.c
              gzclose.c gzlib.c gzread.c gzwrite.c"

  for f in $SRCS; do
    "$CC" -Os -D_LARGEFILE64_SOURCE=1 -c "$f"
  done

  "$AR" rcs libz.a $(echo $SRCS | sed 's/\.c/.o/g')

  # Install
  mkdir -p "$SYSROOT/lib/.aarch64" "$SYSROOT/include"
  cp libz.a "$SYSROOT/lib/"
  cp .aarch64/libz.a "$SYSROOT/lib/.aarch64/"
  cp zlib.h zconf.h "$SYSROOT/include/"

  echo "    zlib installed."
}

# ── Build OpenSSL ────────────────────────────────────────────────────
build_openssl() {
  echo "==> Building OpenSSL ${OPENSSL_VERSION}..."
  local src="$SOURCES/openssl-${OPENSSL_VERSION}"

  download "$OPENSSL_URL" "$SOURCES/openssl.tar.gz"
  rm -rf "$src"
  tar xzf "$SOURCES/openssl.tar.gz" -C "$SOURCES"

  cd "$src"

  # Configure — clear any host include paths that might leak in
  unset CPPFLAGS LDFLAGS 2>/dev/null || true
  CC="$CC" AR="$AR" RANLIB="true" CPPFLAGS="" LDFLAGS="" \
    ./Configure linux-x86_64 \
      no-shared no-asm no-dso no-dynamic-engine no-engine no-pic \
      --with-rand-seed=getrandom,devrandom \
      --openssldir=/etc/ssl \
      --prefix="$SYSROOT" \
      -Os -D_COSMO_SOURCE \
      > /dev/null 2>&1

  make build_generated > /dev/null 2>&1
  make libcrypto.a libssl.a -j"$JOBS" > /dev/null 2>&1

  # Install libs
  mkdir -p "$SYSROOT/lib/.aarch64" "$SYSROOT/include/openssl"
  cp libssl.a libcrypto.a "$SYSROOT/lib/"
  cp .aarch64/libssl.a .aarch64/libcrypto.a "$SYSROOT/lib/.aarch64/"
  cp -r include/openssl/* "$SYSROOT/include/openssl/"

  echo "    OpenSSL installed."
}

# ── Build libcurl ────────────────────────────────────────────────────
build_libcurl() {
  echo "==> Building libcurl ${CURL_VERSION}..."
  local src="$SOURCES/curl-${CURL_VERSION}"

  download "$CURL_URL" "$SOURCES/curl.tar.gz"
  [ -d "$src" ] || tar xzf "$SOURCES/curl.tar.gz" -C "$SOURCES"

  cd "$src"
  [ -f Makefile ] && make distclean > /dev/null 2>&1 || true

  CC="$CC" AR="$AR" RANLIB="true" \
    CFLAGS="-Os" \
    CPPFLAGS="-D_COSMO_SOURCE -I$SYSROOT/include" \
    LDFLAGS="-L$SYSROOT/lib -static" \
    LIBS="-lssl -lcrypto -lz" \
    PKG_CONFIG_PATH="$SYSROOT/lib/pkgconfig" \
    ./configure \
      --prefix="$SYSROOT" \
      --host=x86_64-unknown-linux \
      --enable-shared=no --enable-static=yes \
      --enable-pthreads \
      --with-openssl="$SYSROOT" \
      --with-zlib="$SYSROOT" \
      --without-libpsl --without-libssh2 --without-brotli \
      --without-nghttp2 --without-libidn2 --without-librtmp \
      --disable-ldap --disable-ldaps --disable-rtsp \
      --disable-dict --disable-telnet --disable-tftp \
      --disable-pop3 --disable-imap --disable-smb \
      --disable-smtp --disable-gopher --disable-mqtt \
      --disable-manual --without-pic \
      > /dev/null 2>&1

  make -j"$JOBS" > /dev/null 2>&1
  make install > /dev/null 2>&1

  # Ensure aarch64 archive is also installed
  mkdir -p "$SYSROOT/lib/.aarch64"
  cp lib/.libs/.aarch64/libcurl.a "$SYSROOT/lib/.aarch64/"

  echo "    libcurl installed."
}

# ── Build Oniguruma ─────────────────────────────────────────────────
build_oniguruma() {
  echo "==> Building Oniguruma ${ONIGURUMA_VERSION}..."
  local src="$SOURCES/oniguruma-${ONIGURUMA_VERSION}"

  download "$ONIGURUMA_URL" "$SOURCES/oniguruma.tar.gz"
  if [ ! -d "$src" ]; then
    mkdir -p "$src"
    tar xzf "$SOURCES/oniguruma.tar.gz" -C "$src" --strip-components=1
  fi

  cd "$src"
  [ -f Makefile ] && make distclean > /dev/null 2>&1 || true

  CC="$CC" AR="$AR" RANLIB="true" \
    CFLAGS="-Os -D_COSMO_SOURCE" \
    ./configure \
      --prefix="$SYSROOT" \
      --host=x86_64-unknown-linux \
      --enable-shared=no --enable-static=yes \
      > /dev/null 2>&1

  make -j"$JOBS" > /dev/null 2>&1

  mkdir -p "$SYSROOT/lib/.aarch64" "$SYSROOT/include"
  cp src/.libs/libonig.a "$SYSROOT/lib/"
  [ -f "src/.libs/.aarch64/libonig.a" ] && \
    cp src/.libs/.aarch64/libonig.a "$SYSROOT/lib/.aarch64/"
  cp src/oniguruma.h "$SYSROOT/include/"

  echo "    Oniguruma installed."
}

# ── Build mruby ──────────────────────────────────────────────────────
build_mruby() {
  echo "==> Building mruby with mruby-curl..."

  if [ ! -d "$MRUBY_DIR" ]; then
    echo "  Cloning mruby..."
    git clone --depth 1 https://github.com/mruby/mruby.git "$MRUBY_DIR"
  fi

  # Copy our build config into the mruby tree
  cp "$SCRIPT_DIR/build_config/cosmopolitan_curl.rb" "$MRUBY_DIR/build_config/"

  cd "$MRUBY_DIR"
  COSMO_ROOT="$COSMO_ROOT" COSMO_SYSROOT="$SYSROOT" \
    rake MRUBY_CONFIG=build_config/cosmopolitan_curl.rb 2>&1 | tail -5

  echo ""
  echo "==> Build complete!"
  echo "    Binaries:"
  ls -lh build/host/bin/*.com
  echo ""
  echo "    Test: ./mruby/build/host/bin/mruby.com -e 'puts MRUBY_VERSION'"
}

# ── Clean ────────────────────────────────────────────────────────────
do_clean() {
  echo "Cleaning..."
  rm -rf "$SYSROOT" "$SOURCES"
  [ -d "$MRUBY_DIR" ] && (cd "$MRUBY_DIR" && rake deep_clean 2>/dev/null || true)
  echo "Done."
}

# ── Main ─────────────────────────────────────────────────────────────
main() {
  check_cosmocc
  mkdir -p "$SOURCES" "$SYSROOT"

  local cmd="${1:-all}"
  case "$cmd" in
    deps)
      build_zlib
      build_openssl
      build_libcurl
      build_oniguruma
      ;;
    mruby)
      build_mruby
      ;;
    clean)
      do_clean
      ;;
    all)
      build_zlib
      build_openssl
      build_libcurl
      build_oniguruma
      build_mruby
      ;;
    *)
      echo "Usage: $0 [all|deps|mruby|clean]"
      exit 1
      ;;
  esac
}

main "$@"
