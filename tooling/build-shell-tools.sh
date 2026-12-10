#!/usr/bin/env bash
# Builds static native Android shell binaries (GNU Bash, BusyBox POSIX utilities,
# and lightweight PTY host) for arm64-v8a and x86_64 into
# app/android/app/src/main/jniLibs/<abi>/ so Antigravity CLI (`agy`) and the
# embedded terminal run cleanly on any unrooted Android device.
set -euo pipefail

ROOT=$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
JNI_DIR="$ROOT/app/android/app/src/main/jniLibs"
CACHE_DIR="$ROOT/.cache/shell-tools"
VERIFY_ONLY=0

while (($#)); do
  case "$1" in
    --verify-only) VERIFY_ONLY=1; shift ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

verify_arch_dir() {
  local abi="$1"
  local expected_machine="$2"
  local out_dir="$JNI_DIR/$abi"
  for bin in libbash.so libbusybox.so libpty.so libmuseseccomp.so libproot.so libprootloader.so; do
    local target="$out_dir/$bin"
    [[ -s "$target" ]] || { echo "Missing $target" >&2; exit 1; }
    readelf -h "$target" | grep -q "$expected_machine" || {
      echo "$target is not expected ELF machine ($expected_machine)" >&2
      readelf -h "$target" >&2
      exit 1
    }
    if readelf -l "$target" | grep -q "INTERP"; then
      echo "$target must be statically linked (found PT_INTERP)" >&2
      exit 1
    fi
  done
}

verify_host_x64() {
  echo "[shell-tools] Executing x86_64 static binaries on host to double-check..."
  mkdir -p "$CACHE_DIR"
  ln -sf "$JNI_DIR/x86_64/libbusybox.so" "$CACHE_DIR/ls"
  "$JNI_DIR/x86_64/libbash.so" -c '"$1" /tmp >/dev/null && echo "host-exec-ok"' _ "$CACHE_DIR/ls"
  "$JNI_DIR/x86_64/libmuseseccomp.so" /bin/true && echo "shim-host-ok"
  rm -f "$CACHE_DIR/ls"
}

if [[ "$VERIFY_ONLY" -eq 1 ]]; then
  verify_arch_dir "x86_64" "X86-64"
  verify_arch_dir "arm64-v8a" "AArch64"
  verify_host_x64
  exit 0
fi

mkdir -p "$CACHE_DIR"

BASH_VERSION="5.2.37"
BASH_TARBALL="$CACHE_DIR/bash-${BASH_VERSION}.tar.gz"
BASH_URLS=(
  "https://ftpmirror.gnu.org/bash/bash-${BASH_VERSION}.tar.gz"
  "https://mirrors.kernel.org/gnu/bash/bash-${BASH_VERSION}.tar.gz"
  "https://ftp.gnu.org/gnu/bash/bash-${BASH_VERSION}.tar.gz"
)

BUSYBOX_VERSION="1.36.1"
BUSYBOX_TARBALL="$CACHE_DIR/busybox-${BUSYBOX_VERSION}.tar.bz2"
BUSYBOX_URLS=(
  "https://busybox.net/downloads/busybox-${BUSYBOX_VERSION}.tar.bz2"
  "https://sources.buildroot.net/busybox/busybox-${BUSYBOX_VERSION}.tar.bz2"
  "https://distfiles.macports.org/busybox/busybox-${BUSYBOX_VERSION}.tar.bz2"
)

# Pinned SHA-256 for every downloaded tarball (provenance, not just
# gzip/bzip2 validity). A cached tarball whose hash doesn't match is
# discarded and re-downloaded; a fresh download that doesn't match
# fails the build.
BASH_SHA256="9599b22ecd1d5787ad7d3b7bf0c59f312b3396d1e281175dd1f8a4014da621ff"
BUSYBOX_SHA256="b8cc24c9574d809e7279c3be349795c5d5ceb6fdf19ca709f80cde50e47de314"

verify_sha256() {
  echo "$2  $1" | sha256sum -c - >/dev/null 2>&1
}

if [[ -s "$BASH_TARBALL" ]] && ! verify_sha256 "$BASH_TARBALL" "$BASH_SHA256"; then
  echo "[shell-tools] Cached bash tarball hash mismatch; re-downloading..."
  rm -f "$BASH_TARBALL"
fi
if [[ -s "$BUSYBOX_TARBALL" ]] && ! verify_sha256 "$BUSYBOX_TARBALL" "$BUSYBOX_SHA256"; then
  echo "[shell-tools] Cached busybox tarball hash mismatch; re-downloading..."
  rm -f "$BUSYBOX_TARBALL"
fi

if [[ ! -s "$BASH_TARBALL" ]]; then
  for url in "${BASH_URLS[@]}"; do
    echo "[shell-tools] Downloading bash ${BASH_VERSION} from $url..."
    if curl -fsSL --retry 3 --connect-timeout 20 "$url" -o "$BASH_TARBALL.tmp"; then
      if gzip -t "$BASH_TARBALL.tmp" 2>/dev/null; then
        mv "$BASH_TARBALL.tmp" "$BASH_TARBALL"
        break
      fi
    fi
    rm -f "$BASH_TARBALL.tmp"
  done
fi
[[ -s "$BASH_TARBALL" ]] || { echo "Failed to download bash-${BASH_VERSION}.tar.gz" >&2; exit 1; }
verify_sha256 "$BASH_TARBALL" "$BASH_SHA256" || { echo "bash-${BASH_VERSION}.tar.gz SHA-256 mismatch (expected $BASH_SHA256)" >&2; exit 1; }

if [[ ! -s "$BUSYBOX_TARBALL" ]]; then
  for url in "${BUSYBOX_URLS[@]}"; do
    echo "[shell-tools] Downloading busybox ${BUSYBOX_VERSION} from $url..."
    if curl -fsSL --retry 3 --connect-timeout 20 "$url" -o "$BUSYBOX_TARBALL.tmp"; then
      if bzip2 -t "$BUSYBOX_TARBALL.tmp" 2>/dev/null; then
        mv "$BUSYBOX_TARBALL.tmp" "$BUSYBOX_TARBALL"
        break
      fi
    fi
    rm -f "$BUSYBOX_TARBALL.tmp"
  done
fi
[[ -s "$BUSYBOX_TARBALL" ]] || { echo "Failed to download busybox-${BUSYBOX_VERSION}.tar.bz2" >&2; exit 1; }
verify_sha256 "$BUSYBOX_TARBALL" "$BUSYBOX_SHA256" || { echo "busybox-${BUSYBOX_VERSION}.tar.bz2 SHA-256 mismatch (expected $BUSYBOX_SHA256)" >&2; exit 1; }

build_for_arch() {
  local abi="$1"
  local platform="$2"
  local expected_machine="$3"
  local out_dir="$JNI_DIR/$abi"
  mkdir -p "$out_dir"

  echo "[shell-tools] Building static busybox + bash + pty host for $abi ($platform)..."
  local img="alpine-local-${platform#linux/}"
  docker run --rm --platform "$platform" \
    -v "$CACHE_DIR:/cache:ro" \
    -v "$out_dir:/out" \
    -v "$ROOT/tooling:/tooling:ro" \
    "$img" /bin/sh -euxc '
      apk add --no-cache build-base bzip2 linux-headers ncurses-dev ncurses-static talloc-dev bsd-compat-headers

      # Android <= 13 seccomp-bpf kills SYS_faccessat2 (439) with SIGSYS (159).
      # Wrap faccessat across all bundled static binaries so musl 1.2.5 never
      # invokes SYS_faccessat2.
      gcc -Os -Wall -Wextra -c /tooling/seccomp_compat.c -o /tmp/seccomp_compat.o
      ar rcs /tmp/libseccomp_compat.a /tmp/seccomp_compat.o

      # Build BusyBox from source with SUID/syslog/utmp/adjtimex disabled so Android seccomp
      # does not terminate applet dispatch with SIGSYS (exit 159).
      rm -rf /tmp/bb-src && mkdir -p /tmp/bb-src
      tar -xjf "/cache/busybox-'"${BUSYBOX_VERSION}"'.tar.bz2" -C /tmp/bb-src --strip-components=1
      cd /tmp/bb-src
      make defconfig
      sed -i \
        -e "s|^# CONFIG_STATIC is not set|CONFIG_STATIC=y|" \
        -e "s|^CONFIG_FEATURE_SUID=y|# CONFIG_FEATURE_SUID is not set|" \
        -e "s|^CONFIG_FEATURE_SUID_CONFIG=y|# CONFIG_FEATURE_SUID_CONFIG is not set|" \
        -e "s|^CONFIG_FEATURE_SYSLOG=y|# CONFIG_FEATURE_SYSLOG is not set|" \
        -e "s|^CONFIG_FEATURE_UTMP=y|# CONFIG_FEATURE_UTMP is not set|" \
        -e "s|^CONFIG_FEATURE_WTMP=y|# CONFIG_FEATURE_WTMP is not set|" \
        -e "s|^CONFIG_TC=y|# CONFIG_TC is not set|" \
        -e "s|^CONFIG_FEATURE_TC_INGRESS=y|# CONFIG_FEATURE_TC_INGRESS is not set|" \
        -e "s|^CONFIG_ADJTIMEX=y|# CONFIG_ADJTIMEX is not set|" \
        -e "s|^CONFIG_NTPD=y|# CONFIG_NTPD is not set|" \
        -e "s|^CONFIG_HWCLOCK=y|# CONFIG_HWCLOCK is not set|" \
        -e "s|^CONFIG_SHA1_HWACCEL=y|# CONFIG_SHA1_HWACCEL is not set|" \
        -e "s|^CONFIG_SHA256_HWACCEL=y|# CONFIG_SHA256_HWACCEL is not set|" \
        -e "s|^CONFIG_EXTRA_LDFLAGS=.*|CONFIG_EXTRA_LDFLAGS=\"-Wl,--wrap=faccessat -L/tmp\"|" \
        -e "s|^CONFIG_EXTRA_LDLIBS=.*|CONFIG_EXTRA_LDLIBS=\"seccomp_compat\"|" \
        .config
      grep -q "^CONFIG_EXTRA_LDFLAGS=" .config || echo "CONFIG_EXTRA_LDFLAGS=\"-Wl,--wrap=faccessat -L/tmp\"" >> .config
      grep -q "^CONFIG_EXTRA_LDLIBS=" .config || echo "CONFIG_EXTRA_LDLIBS=\"seccomp_compat\"" >> .config
      yes "" | make oldconfig >/dev/null 2>&1 || true
      make -j"$(nproc)"
      strip busybox
      cp busybox /out/libbusybox.so

      rm -rf /tmp/bash-src && mkdir -p /tmp/bash-src
      tar -xzf "/cache/bash-'"${BASH_VERSION}"'.tar.gz" -C /tmp/bash-src --strip-components=1
      cd /tmp/bash-src
      CC=gcc \
      CFLAGS="-Os -Wno-implicit-function-declaration -Wno-incompatible-pointer-types" \
      LDFLAGS="-static" \
      ./configure \
        --enable-static-link \
        --without-bash-malloc \
        --disable-nls \
        --with-curses
      make -j"$(nproc)" LOCAL_LDFLAGS="-Wl,--wrap=faccessat -Wl,-u,__wrap_faccessat -L/tmp -lseccomp_compat"
      strip bash
      cp bash /out/libbash.so

      gcc -Os -Wall -Wextra -static -Wl,--wrap=faccessat /tooling/pty_host.c /tmp/seccomp_compat.o -o /out/libpty.so
      strip /out/libpty.so
      gcc -Os -Wall -Wextra -static -Wl,--wrap=faccessat /tooling/seccomp_shim.c /tmp/seccomp_compat.o -o /out/libmuseseccomp.so
      strip /out/libmuseseccomp.so
      chmod 0755 /out/libbusybox.so /out/libbash.so /out/libpty.so /out/libmuseseccomp.so

      # proot (Termux fork, pinned by commit): Twilight0/muse-code runs
      # muse under proot on Android because zygote seccomp blocks
      # openat2 et al.; mirror that mechanism with a static build
      # (musl + static talloc) shipped as libproot.so like the other tools.
      ls /usr/lib/libtalloc.a >/dev/null 2>&1 || apk add --no-cache talloc-static || true
      (cd /tmp && wget -q https://github.com/termux/proot/archive/313522956f1b189a231ae26e06b345c323eb8f44.tar.gz -O proot.tar.gz && echo "06910966d9435c7ca8b4e12d17f7064adedb8128f693249a3e5cf83d7f28f130  proot.tar.gz" | sha256sum -c - >/dev/null && tar xzf proot.tar.gz && sed -i "s/struct rlimit64/struct rlimit/; s/prlimit64(0,/prlimit(0,/g" proot-313522956f1b189a231ae26e06b345c323eb8f44/src/syscall/rlimit.c && sed -i "s/struct statfs64/struct statfs/; s/statfs64(path,/statfs(path,/" proot-313522956f1b189a231ae26e06b345c323eb8f44/src/tracee/seccomp.c && printf "#ifndef TEMP_FAILURE_RETRY\n#define TEMP_FAILURE_RETRY(expression) ({ long __tfr_v; do { __tfr_v = (long)(expression); } while (__tfr_v == -1 && errno == EINTR); __tfr_v; })\n#endif\n" >> proot-313522956f1b189a231ae26e06b345c323eb8f44/src/compat.h && sed -i "/#define HAS_LOADER_32BIT/d" proot-313522956f1b189a231ae26e06b345c323eb8f44/src/arch.h && cd proot-313522956f1b189a231ae26e06b345c323eb8f44/src && make -j"$(nproc)" CFLAGS="-DMSG_COPY=040000" LDFLAGS="-static -ltalloc -Wl,-z,noexecstack" && cp proot /out/libproot.so && cp loader/loader /out/libprootloader.so)
      strip /out/libproot.so /out/libprootloader.so
      chmod 0755 /out/libproot.so /out/libprootloader.so

      # libmuseseccomp.so and libproot.so are intentionally excluded from
      # the audit below: both are ptrace tracers that reference blocked
      # syscall numbers as constants for the tracee; neither invokes
      # them itself (the audit-relevant syscalls of proot go through its
      # loader/tracer paths like any tracer).
      # Audit disassembled binaries so Android <= 13 blocked syscalls (faccessat2/439,
      # clone3/435, close_range/436, openat2/437, epoll_pwait2/441, statx, rseq) never ship.
      for bin in /out/libbusybox.so /out/libbash.so /out/libpty.so; do
        objdump -d "$bin" | awk -v bin="$bin" '\''
          /svc[[:space:]]+#0x0/ && (prev ~ /mov[[:space:]]+x8,[[:space:]]*#(0x1b7|0x1b3|0x1b4|0x1b5|0x1b9|0x123|0x125|439|435|436|437|441|291|293)([^0-9a-fA-F]|$)/) {
            print "FORBIDDEN ARM64 SYSCALL in " bin ": " prev " -> " $0 > "/dev/stderr";
            bad = 1;
          }
          /syscall/ && (prev ~ /mov[[:space:]]+\$(0x1b7|0x1b3|0x1b4|0x1b5|0x1b9|0x14c|0x14e|439|435|436|437|441|332|334),%(e|r)ax/) {
            print "FORBIDDEN X86_64 SYSCALL in " bin ": " prev " -> " $0 > "/dev/stderr";
            bad = 1;
          }
          { prev = $0 }
          END { if (bad) exit 1 }
        '\''
      done

      ln -sf /out/libbusybox.so /tmp/busybox
      ln -sf /out/libbusybox.so /tmp/ls
      /out/libbash.so -c "command -v ls >/dev/null && test -d /tmp && echo verified-bash-\$(/tmp/busybox uname -m)"
      /tmp/ls /tmp >/dev/null
      /out/libpty.so 91 33 - /out/libbash.so -c "echo verified-pty"
      # Smoke-test the shim only on the native arch: ptrace of an emulated
      # target under qemu-user can hang, while x86_64 here is native.
      if [ "'"$abi"'" = "x86_64" ]; then
      /out/libmuseseccomp.so /bin/echo verified-shim
      gcc -Os -static -pthread /tooling/tests/seccomp_shim_probe.c -o /tmp/openat2_test
      cd /tmp && /out/libmuseseccomp.so /tmp/openat2_test
      /out/libproot.so --version >/dev/null 2>&1 && echo verified-proot
      PROOT_LOADER=/out/libprootloader.so /out/libproot.so /bin/echo verified-proot-run
      fi
    '

  verify_arch_dir "$abi" "$expected_machine"
}

# Pre-pull per-platform images under distinct local tags first: running the
# two arch builds in parallel against the same alpine:3.20 tag races (the
# second pull overwrites the first platform variant). Pinned by digest
# (per-arch manifest digests of alpine:3.20) so the base image cannot
# drift under a mutable tag.
docker pull --platform linux/amd64 alpine@sha256:c64c687cbea9300178b30c95835354e34c4e4febc4badfe27102879de0483b5e
docker tag alpine@sha256:c64c687cbea9300178b30c95835354e34c4e4febc4badfe27102879de0483b5e alpine-local-amd64
docker pull --platform linux/arm64 alpine@sha256:45e09956dc667c5eff3583c9d94830261fb1ca0be10a0a7db36266edf5de9e1d
docker tag alpine@sha256:45e09956dc667c5eff3583c9d94830261fb1ca0be10a0a7db36266edf5de9e1d alpine-local-arm64

build_for_arch "x86_64" "linux/amd64" "X86-64" &
pid_x64=$!
build_for_arch "arm64-v8a" "linux/arm64" "AArch64" &
pid_arm64=$!
wait "$pid_x64"
wait "$pid_arm64"

verify_host_x64
