#!/usr/bin/env bash
# Stage the native dependencies that Ubuntu 24.04 on arm64 (DGX Spark) lacks:
# FFmpeg 8.1, a wgpu-native build with the map-read barrier fix and hardware ray
# tracing, and a `clang` new enough for C23 #embed. Needs no sudo and changes
# nothing outside this checkout. scripts/lib/wgpu.sh picks the result up. See docs/spark.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib/linux-arm64.sh
source "$ROOT/scripts/lib/linux-arm64.sh"

FORCE=0
case "$*" in
  "") ;;
  --force) FORCE=1 ;;
  -h|--help)
    echo "usage: $0 [--force]"
    echo "Install FFmpeg 8.1 and the patched wgpu-native for Linux arm64 into"
    echo "$BS_ARM64_DEPS"
    echo "(override with BLOODSHOT_LINUX_DEPS). --force rebuilds an existing copy."
    exit 0
    ;;
  *) echo "usage: $0 [--force]" >&2; exit 2 ;;
esac

die() { printf 'linux-arm64-setup.sh: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*" >&2; }

[[ "$(uname -sm)" == "Linux aarch64" ]] || die "this script is for Linux arm64, not $(uname -sm)"

# Same FFmpeg build as scripts/windows-setup.ps1.
FFMPEG_TAG="autobuild-2026-11-30-12-45"
FFMPEG_NAME="ffmpeg-n8.1.3-1018-g945159fc5b-linuxarm64-gpl-shared-8.1"
FFMPEG_URL="https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/download/$FFMPEG_TAG/$FFMPEG_NAME.tar.xz"
FFMPEG_SHA256="3cf9679bd93da40c3c0baa18ad2ecff319e9a2ebca69633aa4b6095340bf1171"

WGPU_TAG="v29.0.1.1"
WGPU_REPO="https://github.com/gfx-rs/wgpu-native"
WGPU_COMMIT="6aed50955d934ac36049ba8d002034841633ae02"
# The exact wgpu-core in that release's Cargo.lock. Cargo ignores a patch to any other version.
CORE_VER="29.0.3"
CORE_URL="https://static.crates.io/crates/wgpu-core/wgpu-core-$CORE_VER.crate"
CORE_SHA256="02da3ad1b568337f25513b317870960ef87073ea0945502e44b864b67a8c77b7"

CLANG="$(bs_arm64_find_clang)" ||
  die "no Clang 19 or newer found (Ubuntu's plain clang is 18). Run: sudo apt install clang-20"

if [[ $FORCE == 0 && -f "$BS_ARM64_DEPS/.complete" ]]; then
  # The compiler can move between runs; the downloads cannot.
  mkdir -p "$BS_ARM64_DEPS/bin"
  ln -sfn "$CLANG" "$BS_ARM64_DEPS/bin/clang"
  say "Linux arm64 dependencies ready ($BS_ARM64_DEPS)."
  exit 0
fi

for tool in curl git tar xz patch sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || die "missing $tool"
done
command -v cargo >/dev/null 2>&1 ||
  die "building the patched wgpu-native needs Rust 1.87 or newer. Install it from https://rustup.rs, then rerun setup"

mkdir -p "$(dirname "$BS_ARM64_DEPS")"
STAGE="$(mktemp -d "$BS_ARM64_DEPS.install.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
OUT="$STAGE/out"
mkdir -p "$OUT/bin" "$OUT/ffmpeg" "$OUT/wgpu/include/webgpu" "$OUT/wgpu/lib"

fetch() {
  local url="$1" sha="$2" file="$3"
  curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$file" "$url" || die "failed to download $url"
  printf '%s  %s\n' "$sha" "$file" | sha256sum -c - >/dev/null 2>&1 ||
    die "SHA-256 verification failed for $url"
}

say "Downloading FFmpeg 8.1..."
fetch "$FFMPEG_URL" "$FFMPEG_SHA256" "$STAGE/ffmpeg.tar.xz"
tar -xJf "$STAGE/ffmpeg.tar.xz" -C "$OUT/ffmpeg" --strip-components=1

say "Downloading wgpu-native $WGPU_TAG and wgpu-core $CORE_VER..."
git -c advice.detachedHead=false clone -q --depth 1 --branch "$WGPU_TAG" "$WGPU_REPO" "$STAGE/wgpu-native"
[[ "$(git -C "$STAGE/wgpu-native" rev-parse HEAD)" == "$WGPU_COMMIT" ]] ||
  die "wgpu-native $WGPU_TAG is not commit $WGPU_COMMIT"
git -C "$STAGE/wgpu-native" submodule -q update --init --depth 1 ffi/webgpu-headers
fetch "$CORE_URL" "$CORE_SHA256" "$STAGE/wgpu-core.crate"
mkdir "$STAGE/wgpu-core"
tar -xzf "$STAGE/wgpu-core.crate" -C "$STAGE/wgpu-core" --strip-components=1

patch -s -p1 -d "$STAGE/wgpu-core" < "$ROOT/scripts/patches/wgpu-core-$CORE_VER-map-read-barrier.patch"
patch -s -p1 -d "$STAGE/wgpu-native" < "$ROOT/scripts/patches/wgpu-native-29.0.1.1-local-core.patch"
patch -s -p1 -d "$STAGE/wgpu-native" < "$ROOT/scripts/patches/wgpu-native-29.0.1.1-acceleration-structures.patch"
# Use the Rust already installed instead of letting rustup download another one.
rm -f "$STAGE/wgpu-native/rust-toolchain.toml"

say "Building the patched wgpu-native..."
LIBCLANG_PATH="${LIBCLANG_PATH:-$(cd "$("$CLANG" -print-resource-dir)/../.." && pwd)}"
export LIBCLANG_PATH
if ! (cd "$STAGE/wgpu-native" && CARGO_TARGET_DIR="$STAGE/target" cargo build --release --locked) \
  > "$STAGE/build.log" 2>&1; then
  tail -n 60 "$STAGE/build.log" >&2
  die "the wgpu-native build failed"
fi

# Cargo only warns when a [patch] goes unused, so look for the fix in the library.
grep -aq '(wgpu internal) MapRead' "$STAGE/target/release/libwgpu_native.a" ||
  die "the built library does not contain the map-read barrier fix"
cp "$STAGE/target/release/libwgpu_native.a" "$OUT/wgpu/lib/"
cp "$STAGE/wgpu-native/ffi/webgpu-headers/webgpu.h" "$STAGE/wgpu-native/ffi/wgpu.h" "$OUT/wgpu/include/webgpu/"

ln -s "$CLANG" "$OUT/bin/clang"
: > "$OUT/.complete"
rm -rf "$BS_ARM64_DEPS"
mv "$OUT" "$BS_ARM64_DEPS"
say "Linux arm64 dependencies ready ($BS_ARM64_DEPS)."
