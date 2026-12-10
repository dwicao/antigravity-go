#!/usr/bin/env bash
set -euo pipefail

ROOT=$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
APP="$ROOT/app"

flavor=arm64
mode=release
name=""
code=""

while (($#)); do
  case "$1" in
    -f|--flavor) flavor=${2:?--flavor needs a value}; shift 2 ;;
    --release|--debug|--profile) mode=${1#--}; shift ;;
    --build-name) name=${2:?}; shift 2 ;;
    -n|--build-number) code=${2:?}; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

case "$flavor" in
  arm64|x64) flavors=("$flavor") ;;
  all) flavors=(arm64 x64) ;;
  *) echo "Invalid flavor: $flavor" >&2; exit 1 ;;
esac

if [[ -z "$name" ]]; then
  name=$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\).*/\1/p' "$APP/pubspec.yaml")
fi
if [[ -z "$code" ]]; then
  code=$(python3 "$ROOT/tooling/build_number.py")
fi

platform_of() {
  case "$1" in
    arm64) echo android-arm64 ;;
    x64) echo android-x64 ;;
  esac
}

echo "Antigravity Go $name ($code) · $mode · ${flavors[*]}"
python3 "$ROOT/tooling/sync_version.py" >/dev/null

# Fail fast: a clean-clone APK without jniLibs silently ships a
# degraded shell-wrapper fallback (no bash/busybox/pty toolchain).
for f in "${flavors[@]}"; do
  jni_abi=$([[ "$f" == "x64" ]] && echo "x86_64" || echo "arm64-v8a")
  for bin in libbash.so libbusybox.so libpty.so libmuseseccomp.so libproot.so libprootloader.so; do
    if [[ ! -s "$APP/android/app/src/main/jniLibs/$jni_abi/$bin" ]]; then
      echo "error: bundled shell tool missing: jniLibs/$jni_abi/$bin" >&2
      echo "Run: bash tooling/build-shell-tools.sh   (requires Docker)" >&2
      exit 1
    fi
  done
done

# Fail fast on unsigned release builds (Gradle also refuses; this
# gives the friendly message before a multi-minute build starts).
if [[ "$mode" == "release" && ! -f "$APP/android/key.properties" && "${AGY_ALLOW_UNSIGNED_RELEASE:-}" != "1" ]]; then
  echo "error: release build requires android/key.properties (signing key)." >&2
  echo "For a local unsigned-signed build: AGY_ALLOW_UNSIGNED_RELEASE=1 bash tooling/build-apk.sh --release" >&2
  exit 1
fi

# Publish the actual APK versionCode for tooling/release_assets.py
# (in CI this persists to later steps via GITHUB_ENV).
export ANTIGRAVITY_BUILD_NUMBER="$code"
if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "ANTIGRAVITY_BUILD_NUMBER=$code" >> "$GITHUB_ENV"
fi
for f in "${flavors[@]}"; do
  (
    cd "$APP"
    flutter build apk "--$mode" \
      --flavor "$f" \
      --target-platform "$(platform_of "$f")" \
      --build-name "$name" \
      --build-number "$code"
  )
done
