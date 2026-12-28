#!/usr/bin/env bash
# Install the global `bloodshot` command and OpenCode skill for this user, or remove them.
# Both are links into this checkout, so updating it updates them. Needs no root.
set -euo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
LINKS=(
  "$HOME/.local/bin/bloodshot|$ROOT/scripts/bloodshot-external"
  "${XDG_CONFIG_HOME:-$HOME/.config}/opencode/skills/bloodshot|$ROOT/skills/bloodshot-external"
)

case "${1:-}" in
  "")
    # Look at both before changing either.
    for pair in "${LINKS[@]}"; do
      link="${pair%%|*}"
      # Replace a link from this or another copy of the fork, and nothing else.
      old="$(readlink "$link" || true)"
      if [[ -e "$link" || -L "$link" ]] && [[ "${old##*/}" != "${pair##*/}" ]]; then
        echo "install-user: $link already exists and is something else. Move it away first" >&2
        exit 1
      fi
    done
    for pair in "${LINKS[@]}"; do
      link="${pair%%|*}"
      mkdir -p "${link%/*}"
      ln -sfn "${pair#*|}" "$link"
      echo "Installed $link"
    done
    case ":$PATH:" in
      *":$HOME/.local/bin:"*) ;;
      *) echo "Add ~/.local/bin to your PATH to use it" ;;
    esac
    [[ -d "$ROOT/.toolchain" && -d "$ROOT/pkg" ]] || echo "Next, set up the engine: $ROOT/scripts/bloodshot setup"
    echo "Check it with: bloodshot doctor"
    ;;
  --uninstall)
    for pair in "${LINKS[@]}"; do
      link="${pair%%|*}"
      if [[ -L "$link" && "$(readlink "$link")" == "${pair#*|}" ]]; then
        rm "$link"
        echo "Removed $link"
      elif [[ -e "$link" || -L "$link" ]]; then
        echo "Left $link alone: it doesn't belong to this checkout"
      fi
    done
    echo "Films are untouched. Build caches are in ${XDG_CACHE_HOME:-$HOME/.cache}/bloodshot/workspaces"
    ;;
  *)
    echo "usage: $0 [--uninstall]" >&2
    exit 2
    ;;
esac
