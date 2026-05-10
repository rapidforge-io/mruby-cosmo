# Build Summary

This document describes every step taken to produce a standalone
**Actually Portable Executable (APE)** of **mruby** with the
**mruby-curl** gem, statically linked against libcurl, OpenSSL, and
zlib using the **Cosmopolitan Libc** (`cosmocc`) toolchain.

The resulting `mruby.com` binary is a single ~7.5 MB fat binary
(x86-64 + aarch64) that runs **unmodified** on Linux, macOS, Windows,
FreeBSD, OpenBSD, and NetBSD.

---

## Table of Contents

1. [Toolchain & Environment](#1-toolchain--environment)
2. [How cosmocc Dual-Architecture Compilation Works](#2-how-cosmocc-dual-architecture-compilation-works)
3. [Step 1 — Building zlib](#3-step-1--building-zlib)
4. [Step 2 — Building OpenSSL](#4-step-2--building-openssl)
5. [Step 3 — Building libcurl](#5-step-3--building-libcurl)
6. [Step 4 — Building mruby with mruby-curl](#6-step-4--building-mruby-with-mruby-curl)
7. [Where Are the Libraries?](#7-where-are-the-libraries)
8. [Final Binary Details](#8-final-binary-details)
9. [Problems Encountered & Solutions](#9-problems-encountered--solutions)

---

## 1. Toolchain & Environment

| Component | Version | Location |
|-----------|---------|----------|
| cosmocc (GCC) | 14.1.0 | `~/cosmocc/` |
| zlib | 1.3.1 | Downloaded from GitHub releases |
| OpenSSL | 1.1.1w | Downloaded from GitHub releases |
| libcurl | 8.10.1 | Downloaded from GitHub releases |
| mruby | HEAD (cloned at build time) | Cloned from `github.com/mruby/mruby` |
| mruby-curl gem | HEAD | `github.com/mattn/mruby-curl` |
| mruby-http gem | HEAD | `github.com/mattn/mruby-http` (dependency of mruby-curl) |

Key cosmocc binaries used:

- **`cosmocc`** — C compiler (wraps GCC, compiles for x86-64 + aarch64 simultaneously)
- **`cosmoc++`** — C++ compiler
- **`cosmoar`** — Archiver (creates dual-arch `.a` static libraries)
- **`apelink`** — Linker that produces APE binaries (invoked automatically by cosmocc)

---

## 2. How cosmocc Dual-Architecture Compilation Works

This is critical context for understanding the entire build process.

When you compile a single `.c` file with `cosmocc`, it produces **two**
object files simultaneously:

```
cosmocc -c foo.c
→ foo.o              (x86-64)
→ .aarch64/foo.o     (aarch64)
```

When you archive them with `cosmoar`, it creates **two** static libraries:

```
cosmoar rcs libfoo.a foo.o bar.o
→ libfoo.a              (x86-64)
→ .aarch64/libfoo.a     (aarch64)
```

When you link with `cosmocc -L/some/path`, the linker automatically
also searches `/some/path/.aarch64/` for the aarch64 variant.

**This means every static library must be installed in two places:**

```
sysroot/lib/libfoo.a            ← x86-64
sysroot/lib/.aarch64/libfoo.a   ← aarch64
```

If either is missing, the link fails for that architecture.

---

## 3. Step 1 — Building zlib

**Source:** `https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz`

zlib was built by manually compiling each source file and creating an
archive, instead of using zlib's configure script (which has trouble
with cross-compilers):

```bash
CC=cosmocc

# Compile all source files
for f in adler32.c crc32.c deflate.c infback.c inffast.c inflate.c \
         inftrees.c trees.c zutil.c compress.c uncompr.c \
         gzclose.c gzlib.c gzread.c gzwrite.c; do
    $CC -Os -D_LARGEFILE64_SOURCE=1 -c "$f"
done

# Create archive (this produces both libz.a and .aarch64/libz.a)
cosmoar rcs libz.a *.o
```

**Installed files:**

```
sysroot/lib/libz.a              (104 KB, x86-64)
sysroot/lib/.aarch64/libz.a     (109 KB, aarch64)
sysroot/include/zlib.h
sysroot/include/zconf.h
```

---

## 4. Step 2 — Building OpenSSL

**Source:** `https://github.com/openssl/openssl/releases/download/OpenSSL_1_1_1w/openssl-1.1.1w.tar.gz`

**Why OpenSSL 1.1.1w?** This is the last release of the 1.1.1 branch,
which has a simpler build system that works more reliably with
non-standard toolchains. OpenSSL 3.x introduces a module system that
complicates static cross-compilation.

### Configure command

```bash
unset CPPFLAGS LDFLAGS    # critical — see "Problems Encountered" below

CC=cosmocc AR=cosmoar RANLIB=true CPPFLAGS="" LDFLAGS="" \
  ./Configure linux-x86_64 \
    no-shared no-asm no-dso no-dynamic-engine no-engine no-pic \
    --with-rand-seed=getrandom,devrandom \
    --openssldir=/etc/ssl \
    --prefix=$SYSROOT \
    -Os -D_COSMO_SOURCE
```

Key flags explained:

| Flag | Why |
|------|-----|
| `linux-x86_64` | Target platform (cosmocc presents a Linux ABI) |
| `no-shared` | Static libraries only |
| `no-asm` | Disable hand-written asm — cosmocc uses its own ABI conventions |
| `no-dso` | No dynamic shared objects |
| `no-dynamic-engine no-engine` | Disable OpenSSL engine plugin system (not needed, avoids dlopen) |
| `no-pic` | Not needed for static linking |
| `--with-rand-seed=getrandom,devrandom` | Use `getrandom()` syscall and `/dev/urandom` for entropy |
| `RANLIB=true` | Skip ranlib — `cosmoar` already indexes; `cosmoranlib` has a path bug |
| `-D_COSMO_SOURCE` | Enable Cosmopolitan-specific system call APIs |
| `CPPFLAGS="" LDFLAGS=""` | Prevent macOS Homebrew paths from leaking in |

### Build command

```bash
make build_generated       # generates opensslconf.h and other headers
make libcrypto.a libssl.a  # build ONLY the libraries, not the apps
```

**Why not just `make`?** OpenSSL's apps (like `openssl` CLI) include a
function called `istext()` which conflicts with Cosmopolitan libc's
own `istext()` symbol. Building just the libraries avoids this conflict.

**Why `make build_generated` first?** Without this step, `opensslconf.h`
doesn't exist yet and compilation of the library targets fails.

### Installed files

```
sysroot/lib/libssl.a                (847 KB, x86-64)
sysroot/lib/libcrypto.a             (4.1 MB, x86-64)
sysroot/lib/.aarch64/libssl.a       (854 KB, aarch64)
sysroot/lib/.aarch64/libcrypto.a    (4.2 MB, aarch64)
sysroot/include/openssl/            (~80 header files)
```

---

## 5. Step 3 — Building libcurl

**Source:** `https://github.com/curl/curl/releases/download/curl-8_10_1/curl-8.10.1.tar.gz`

### Configure command

```bash
CC=cosmocc AR=cosmoar RANLIB=true \
  CFLAGS="-Os" \
  CPPFLAGS="-D_COSMO_SOURCE -I$SYSROOT/include" \
  LDFLAGS="-L$SYSROOT/lib -static" \
  LIBS="-lssl -lcrypto -lz" \
  ./configure \
    --prefix=$SYSROOT \
    --host=x86_64-unknown-linux \
    --enable-shared=no --enable-static=yes \
    --enable-pthreads \
    --with-openssl=$SYSROOT \
    --with-zlib=$SYSROOT \
    --without-libpsl --without-libssh2 --without-brotli \
    --without-nghttp2 --without-libidn2 --without-librtmp \
    --disable-ldap --disable-ldaps --disable-rtsp \
    --disable-dict --disable-telnet --disable-tftp \
    --disable-pop3 --disable-imap --disable-smb \
    --disable-smtp --disable-gopher --disable-mqtt \
    --disable-manual --without-pic
```

Key flags explained:

| Flag | Why |
|------|-----|
| `--host=x86_64-unknown-linux` | Tells autoconf this is a cross-compile (cosmocc emulates Linux ABI) |
| `--with-openssl=$SYSROOT` | Point to our cosmocc-built OpenSSL |
| `--with-zlib=$SYSROOT` | Point to our cosmocc-built zlib |
| `LIBS="-lssl -lcrypto -lz"` | Required during configure's link tests — it tests that OpenSSL works |
| `--disable-ldap ...` | Disable unused protocols to minimize binary size |
| `--enable-pthreads` | Thread safety (Cosmopolitan supports pthreads) |

### Enabled protocols

The resulting libcurl supports: **file, ftp, ftps, http, https, ipfs, ipns**

All other protocols (ldap, smtp, pop3, imap, telnet, dict, tftp, rtsp,
smb, gopher, mqtt) are disabled to reduce size.

### Build command

```bash
make -j4
make install
```

After `make install`, the aarch64 archive needs manual copying because
curl's Makefile doesn't know about cosmocc's dual-arch layout:

```bash
mkdir -p $SYSROOT/lib/.aarch64
cp lib/.libs/.aarch64/libcurl.a $SYSROOT/lib/.aarch64/
```

### Installed files

```
sysroot/lib/libcurl.a               (1.0 MB, x86-64)
sysroot/lib/.aarch64/libcurl.a      (1.1 MB, aarch64)
sysroot/include/curl/               (14 header files)
sysroot/bin/curl-config             (helper script)
sysroot/lib/pkgconfig/libcurl.pc    (pkg-config file)
```

---

## 6. Step 4 — Building mruby with mruby-curl

### Build configuration

The file `build_config/cosmopolitan_curl.rb` configures mruby's Rake
build system. Key parts:

**Compiler setup:**
```ruby
conf.cc do |cc|
  cc.command = "#{COSMO_ROOT}/bin/cosmocc"
  cc.flags = %w[-Os -fno-omit-frame-pointer]
  cc.include_paths << "#{COSMO_SYSROOT}/include"
  cc.defines << '_COSMO_SOURCE'
end
```

**Linker setup (this is where the static libraries are linked):**
```ruby
conf.linker do |linker|
  linker.command = "#{COSMO_ROOT}/bin/cosmocc"
  linker.flags = %w[-static]
  linker.library_paths << "#{COSMO_SYSROOT}/lib"
  linker.libraries += %w[curl ssl crypto z]
end
```

The link order matters: `curl → ssl → crypto → z`. libcurl depends on
OpenSSL (libssl), which depends on libcrypto, which depends on zlib for
compression.

**Archiver:**
```ruby
conf.archiver do |archiver|
  archiver.command = "#{COSMO_ROOT}/bin/cosmoar"
end
```

**APE output extension:**
```ruby
conf.exts.executable = '.com'
```

APE binaries use the `.com` extension. Despite the name, they are NOT
DOS COM files — they are polyglot binaries that contain x86-64 ELF,
aarch64 ELF, Mach-O, PE, and shell script headers.

**Required HAL gems:**
```ruby
conf.gem core: 'hal-posix-io'
conf.gem core: 'hal-posix-socket'
conf.gem core: 'hal-posix-dir'
```

Cosmopolitan requires these Hardware Abstraction Layer gems for POSIX
I/O, sockets, and directory operations. Without `hal-posix-socket`,
curl can't open network connections.

**The curl gems:**
```ruby
conf.gem github: 'mattn/mruby-http'   # HTTP response parser (pure Ruby)
conf.gem github: 'mattn/mruby-curl'   # curl bindings (C extension)
```

`mruby-curl` depends on `mruby-http`. The `mruby-curl` gem's
`mrbgem.rake` automatically adds `-lcurl` to the linker. We add
`-lssl -lcrypto -lz` in the build config because the gem doesn't know
about the TLS and compression dependencies.

### Build command

```bash
cd mruby
COSMO_ROOT=~/cosmocc COSMO_SYSROOT=./sysroot \
  rake MRUBY_CONFIG=build_config/cosmopolitan_curl.rb
```

---

## 7. Where Are the Libraries?

After a successful build, the directory layout is:

```
mruby-cosmo-curl/
├── build.sh                              # Master build script
├── build_config/
│   └── cosmopolitan_curl.rb              # mruby build configuration
├── sysroot/                              # All static deps live here
│   ├── include/
│   │   ├── curl/                         # libcurl headers
│   │   │   ├── curl.h
│   │   │   ├── easy.h
│   │   │   └── ...
│   │   ├── openssl/                      # OpenSSL headers
│   │   │   ├── ssl.h
│   │   │   ├── crypto.h
│   │   │   └── ...
│   │   ├── zlib.h                        # zlib header
│   │   └── zconf.h
│   ├── lib/
│   │   ├── libcurl.a                     # 1.0 MB — x86-64 static lib
│   │   ├── libssl.a                      # 847 KB — x86-64 static lib
│   │   ├── libcrypto.a                   # 4.1 MB — x86-64 static lib
│   │   ├── libz.a                        # 104 KB — x86-64 static lib
│   │   └── .aarch64/
│   │       ├── libcurl.a                 # 1.1 MB — aarch64 static lib
│   │       ├── libssl.a                  # 854 KB — aarch64 static lib
│   │       ├── libcrypto.a               # 4.2 MB — aarch64 static lib
│   │       └── libz.a                    # 109 KB — aarch64 static lib
│   └── bin/
│       └── curl-config                   # curl helper script
├── mruby/                                # cloned mruby source
│   └── build/
│       └── host/
│           └── bin/
│               ├── mruby.com             # 7.5 MB — mruby interpreter (APE)
│               ├── mirb.com              # 7.5 MB — interactive mruby REPL
│               ├── mrbc.com              # 1.7 MB — mruby bytecode compiler
│               ├── mrdb.com              # 7.5 MB — mruby debugger
│               └── mruby-strip.com       # 7.5 MB — bytecode stripper
└── .sources/                             # downloaded source tarballs
    ├── zlib.tar.gz
    ├── openssl.tar.gz
    └── curl.tar.gz
```

### Static library details

| Library | x86-64 Size | aarch64 Size | x86-64 Path | aarch64 Path |
|---------|-------------|--------------|-------------|--------------|
| libz.a | 104 KB | 109 KB | `sysroot/lib/libz.a` | `sysroot/lib/.aarch64/libz.a` |
| libssl.a | 847 KB | 854 KB | `sysroot/lib/libssl.a` | `sysroot/lib/.aarch64/libssl.a` |
| libcrypto.a | 4.1 MB | 4.2 MB | `sysroot/lib/libcrypto.a` | `sysroot/lib/.aarch64/libcrypto.a` |
| libcurl.a | 1.0 MB | 1.1 MB | `sysroot/lib/libcurl.a` | `sysroot/lib/.aarch64/libcurl.a` |

All libraries are **fully static** — no dynamic linking, no `.so` or
`.dylib` files. The final APE binary is completely self-contained.

---

## 8. Final Binary Details

The main output binary is `mruby/build/host/bin/mruby.com`:

- **Size:** 7.5 MB (fat binary: x86-64 + aarch64)
- **Format:** Actually Portable Executable (APE)
- **Runs on:** Linux, macOS, Windows, FreeBSD, OpenBSD, NetBSD
- **Architectures:** x86-64 and aarch64 (single file, both archs)
- **Static deps included:** libcurl 8.10.1, OpenSSL 1.1.1w, zlib 1.3.1

The binary was verified to work with:

```ruby
# HTTP GET
r = Curl.get("http://httpbin.org/get")
puts r.status_code    # => 200

# HTTPS GET (TLS)
r = Curl.get("https://httpbin.org/get")
puts r.status_code    # => 200

# HTTP POST
r = Curl.post("https://httpbin.org/post", '{"key":"value"}')
puts r.status_code    # => 200
```

For comparison, `mrbc.com` (the bytecode compiler, which doesn't link
curl/ssl/crypto/z) is only 1.7 MB.

---

## 9. Problems Encountered & Solutions

### 9.1 — OpenSSL "Insufficient randomness" error

**Problem:** After building OpenSSL with `no-autoalginit no-autoerrinit`
(flags used by the superconfigure project), HTTPS connections failed
with "Insufficient randomness from getrandom".

**Root cause:** The `no-autoalginit` flag prevents OpenSSL from
automatically initializing its cryptographic algorithms at startup.
Without algorithm initialization, the random number generator can't
seed itself properly.

**Solution:** Remove `no-autoalginit` and `no-autoerrinit` from the
Configure flags. Also use `--with-rand-seed=getrandom,devrandom` to
ensure both the `getrandom()` syscall and `/dev/urandom` fallback are
available.

### 9.2 — macOS Homebrew header contamination

**Problem:** On macOS with Homebrew, the system injects
`/opt/homebrew/opt/openssl@3/include` into `CPPFLAGS` automatically.
When building OpenSSL 1.1.1, this causes the compiler to pick up
OpenSSL 3.x headers instead of the 1.1.1 headers being built, leading
to the error: `OPENSSL_API_COMPAT expresses an impossible API
compatibility level`.

**Solution:** Explicitly `unset CPPFLAGS LDFLAGS` and pass
`CPPFLAGS="" LDFLAGS=""` to the Configure command to override any
environment contamination.

### 9.3 — OpenSSL `istext()` symbol conflict

**Problem:** Building OpenSSL's command-line apps (the `openssl` binary)
fails because OpenSSL defines a function `istext()` that conflicts with
Cosmopolitan libc's own `istext()` function.

**Solution:** Don't build the apps. Instead of running bare `make`,
build only the library targets:

```bash
make build_generated
make libcrypto.a libssl.a
```

### 9.4 — `cosmoranlib` is broken

**Problem:** The `cosmoranlib` shell script uses
`exec x86_64-linux-cosmo-ranlib "$@"` with a relative path, which
fails unless you're in the cosmocc bin directory.

**Solution:** Use `RANLIB=true` when building. The `cosmoar` tool
already creates properly indexed archives, so ranlib is unnecessary.

### 9.5 — libcurl configure can't find aarch64 libraries

**Problem:** During `./configure`, curl's link tests with `-L$SYSROOT/lib`
work for x86-64 but fail for aarch64 because cosmocc translates
`-L/path` to `-L/path/.aarch64` and the `.aarch64/` subdirectory
didn't have all libraries yet.

**Solution:** Ensure all dependent libraries (zlib, OpenSSL) are
installed in both `sysroot/lib/` and `sysroot/lib/.aarch64/` before
running curl's configure. The build script (`build.sh`) handles this
by building deps in the correct order: zlib → OpenSSL → libcurl.

### 9.6 — libcurl doesn't install aarch64 archive

**Problem:** `make install` for libcurl copies only the x86-64
`libcurl.a` to the prefix. The aarch64 variant at
`lib/.libs/.aarch64/libcurl.a` is not installed.

**Solution:** Manually copy it after install:

```bash
cp lib/.libs/.aarch64/libcurl.a $SYSROOT/lib/.aarch64/
```

---

*Generated during the build process. See `build.sh` for the complete
automated build script and `build_config/cosmopolitan_curl.rb` for the
mruby configuration.*
