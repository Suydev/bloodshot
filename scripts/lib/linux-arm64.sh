# shellcheck shell=bash
# Locate the Linux arm64 dependencies staged by scripts/linux-arm64-setup.sh.
# Sourced after ROOT is set. Change the revision when a pin or patch in that script changes.

BS_ARM64_DEPS="${BLOODSHOT_LINUX_DEPS:-$ROOT/.toolchain/linux-arm64-r2}"
# wgpu.sh fills in a default WGPU_HOME, so keep what the caller set.
_BS_CALLER_WGPU_HOME="${WGPU_HOME:-${WGPU_NATIVE_DIR:-}}"

# Print the first Clang with C23 #embed (19+). Ubuntu 24.04's plain `clang` is 18,
# and its clang-20 package installs no unversioned name.
bs_arm64_find_clang() {
  local name path major
  for name in "${BLOODSHOT_CC:-}" clang-22 clang-21 clang-20 clang-19 clang; do
    [[ -n "$name" ]] || continue
    path="$(command -v "$name" 2>/dev/null)" || continue
    # The staged link comes first on PATH. Follow it so a rerun can't link it to itself.
    [[ "$path" != "$BS_ARM64_DEPS/bin/"* ]] || path="$(readlink "$path")"
    major="$("$path" -dumpversion 2>/dev/null)" || continue
    major="${major%%.*}"
    if [[ "$major" =~ ^[0-9]+$ ]] && (( major >= 19 )); then
      printf '%s\n' "$path"
      return 0
    fi
  done
  return 1
}

# Put the staged tools first on PATH and name the staged libraries for wgpu.sh.
# Caller-set WGPU_HOME, WGPU_NATIVE_DIR and BLOODSHOT_FFMPEG_ROOT win.
bs_use_linux_arm64_deps() {
  [[ "${OSTYPE:-}" == linux* && "${HOSTTYPE:-}" == aarch64 ]] || return 0
  [[ -f "$BS_ARM64_DEPS/.complete" ]] || return 0
  export WGPU_HOME="${_BS_CALLER_WGPU_HOME:-$BS_ARM64_DEPS/wgpu}"
  export BLOODSHOT_FFMPEG_ROOT="${BLOODSHOT_FFMPEG_ROOT:-$BS_ARM64_DEPS/ffmpeg}"
  case ":$PATH:" in
    *":$BS_ARM64_DEPS/bin:"*) ;;
    *)
      export PATH="$BS_ARM64_DEPS/bin:$BLOODSHOT_FFMPEG_ROOT/bin:$PATH"
      export PKG_CONFIG_PATH="$BLOODSHOT_FFMPEG_ROOT/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
      ;;
  esac
}
