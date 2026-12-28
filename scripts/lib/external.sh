# shellcheck shell=bash
# Films that live in other repositories. Sourced by scripts/bloodshot-external after ENGINE is set.
#
# Blood compiles a film as part of the engine's workspace. So each project gets a private copy of
# the committed engine, and a film is staged into it to be built:
#
#   ~/.cache/bloodshot/workspaces/<project>-<hash>/
#     engine/           the engine at one commit, with its own target/
#     engine/project    a link to the project, so films can read its files
#     blood/            the compiler's cache
#     commit            the engine commit in engine/
#     .use, .build      locks

die() {
  echo "bloodshot: $*" >&2
  exit 1
}

[[ $OSTYPE == linux* ]] || die "the global command runs on Linux only"

WORKSPACES="${XDG_CACHE_HOME:-$HOME/.cache}/bloodshot/workspaces"
# These would point a build at some other project's compiler. The engine finds its own.
unset BLOOD_BIN BLOOD_STD_STORE BLOOD_DB BLOOD_CC BLOOD_CACHE_DIR

# ── Projects ───────────────────────────────────────────────────────────────────────────────────

project_root() {
  local dir
  dir="$(pwd -P)"
  while [[ ! -f "$dir/video/bloodshot.toml" ]]; do
    [[ -n "$dir" && "$dir" != / ]] || return 1
    dir="${dir%/*}"
  done
  printf '%s\n' "$dir"
}

find_project() {
  PROJECT="$(project_root)" || die "no video/bloodshot.toml here or in a parent folder. Run: bloodshot init"
  WS="$WORKSPACES/$(basename "$PROJECT" | tr -c 'A-Za-z0-9._\n' -)-$(printf '%s' "$PROJECT" | sha256sum | cut -c1-10)"
  read_config "$PROJECT/video/bloodshot.toml"
}

# The few settings a project needs, in the plain `key = value` part of TOML.
read_config() {
  local line section="" key value n=0
  SIZE="" FPS="" BACKEND="" REVISION=""
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    line="${line%%#*}"
    if [[ "$line" =~ ^[[:space:]]*$ ]]; then continue; fi
    if [[ "$line" =~ ^[[:space:]]*\[([a-z]+)\][[:space:]]*$ ]]; then
      section="${BASH_REMATCH[1]}"
      continue
    fi
    [[ "$line" =~ ^[[:space:]]*([a-z]+)[[:space:]]*=[[:space:]]*\"?([A-Za-z0-9._/-]+)\"?[[:space:]]*$ ]] ||
      die "$1:$n: expected key = value"
    key="${BASH_REMATCH[1]}" value="${BASH_REMATCH[2]}"
    case "$section.$key" in
      render.size) SIZE="$value" ;;
      render.fps) FPS="$value" ;;
      render.backend) BACKEND="$value" ;;
      engine.revision) REVISION="$value" ;;
      *) die "$1:$n: unknown setting '$key' in [$section] (known: size, fps, backend in [render]; revision in [engine])" ;;
    esac
  done < "$1"
}

init_project() {
  local root video
  [[ $# -eq 0 ]] || die "usage: bloodshot init"
  if root="$(project_root)"; then
    echo "Already set up: $root/video"
    return
  fi
  root="$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)"
  [[ ! -f "$root/scripts/bloodshot-external" && ! -f "$root/scripts/resolve-blood.sh" ]] ||
    die "this is a Bloodshot checkout. Use ./scripts/bloodshot here"
  video="$root/video"
  mkdir -p "$video/assets" "$video/output"
  [[ -e "$video/.gitignore" ]] || printf 'output/\n' > "$video/.gitignore"
  cat > "$video/bloodshot.toml" <<'TOML'
# Settings for the `bloodshot` command. Flags on the command line win.

[render]
# size = "1920x1080"
# fps = 60
# backend = "nvenc"       # The default where the GPU has it. "ffmpeg" encodes on the CPU.

[engine]
# revision = "abc1234"    # Stay on one engine commit when the engine is updated.
TOML
  echo "Created $video"
  echo "Next: bloodshot new intro"
}

# ── The engine copy ────────────────────────────────────────────────────────────────────────────

# Fill $TREE from the engine's committed files. The compiler and GPU libraries stay shared.
stage_engine() {
  local commit="$1" new="$WS/engine.new"
  [[ -d "$ENGINE/pkg" && -d "$ENGINE/.toolchain" ]] || die "the engine isn't set up. Run ./scripts/bloodshot setup in $ENGINE"
  discard "$new"
  mkdir -p "$new"
  git -C "$ENGINE" archive "$commit" | tar -x -C "$new"
  cp -a "$ENGINE/pkg" "$new/pkg"
  ln -s "$ENGINE/.toolchain" "$new/.toolchain"
  [[ -z "$PROJECT" ]] || ln -s "$PROJECT" "$new/project"
  rm -f "$WS/commit"
  discard "$TREE"
  mv "$new" "$TREE"
  printf '%s\n' "$commit" > "$WS/commit"
}

# Packages can be read-only. rm removes the links to the project and toolchain, not what they name.
discard() {
  [[ ! -d "$1/pkg" ]] || chmod -R u+w "$1/pkg"
  rm -rf "$1"
}

# Make $TREE the wanted engine commit and hold it there until this process, or the film it
# becomes, ends. An update waits for running renders.
open_tree() {
  local commit
  commit="$(git -C "$ENGINE" rev-parse --verify --quiet "${REVISION:-HEAD}^{commit}")" ||
    die "$ENGINE has no commit '${REVISION:-HEAD}'"
  if [[ -n "$REVISION" && "$(git -C "$ENGINE" show "$commit:scripts/BLOOD_SHA")" != "$(git -C "$ENGINE" show HEAD:scripts/BLOOD_SHA)" ]]; then
    die "engine revision $REVISION needs a different Blood compiler. Update revision in video/bloodshot.toml"
  fi
  TREE="$WS/engine"
  mkdir -p "$WS"
  # Blood ignores a cache that others can write to.
  mkdir -p -m 700 "$WS/blood"
  export BLOOD_CACHE_DIR="$WS/blood"
  exec 8>>"$WS/.use"
  while flock -s 8; [[ "$(cat "$WS/commit" 2>/dev/null)" != "$commit" ]]; do
    flock -u 8
    if ! flock -n 8; then
      echo "bloodshot: waiting for a running render before updating the engine copy" >&2
      flock 8
    fi
    if [[ "$(cat "$WS/commit" 2>/dev/null)" != "$commit" ]]; then stage_engine "$commit"; fi
  done
  ROOT="$TREE"
  EXAMPLE_GROUPS=(project)
  local lib
  for lib in env build render; do
    # shellcheck source=/dev/null
    source "$ROOT/scripts/lib/$lib.sh"
  done
  define_film_build
}

# Tools and examples belong to no project, so they share one copy.
open_shared() {
  PROJECT="" REVISION="" WS="$WORKSPACES/shared"
  open_tree
}

run_tool() {
  open_shared
  exec "$TREE/scripts/bloodshot" "$@"
}

# ── Films ──────────────────────────────────────────────────────────────────────────────────────

film_names() {
  local f
  for f in "$PROJECT"/video/*.blood "$PROJECT"/video/*/main.blood; do
    [[ -f "$f" ]] || continue
    f="${f%/main.blood}"
    f="${f##*/}"
    printf '%s\n' "${f%.blood}"
  done | LC_ALL=C sort
}

# Take a film by name (intro) or by path (video/intro.blood).
open_film() {
  [[ $# -gt 0 && "$1" != -* ]] || die "usage: bloodshot $cmd <film> [flags]   (bloodshot list shows this project's films)"
  find_project
  FILM="${1%/}"
  FILM="${FILM%/main.blood}"
  FILM="${FILM##*/}"
  FILM="${FILM%.blood}"
  FILM_SOURCE="$PROJECT/video/$FILM.blood"
  if [[ -f "$PROJECT/video/$FILM/main.blood" ]]; then
    [[ ! -f "$FILM_SOURCE" ]] || die "both video/$FILM.blood and video/$FILM/main.blood exist. Keep one"
    FILM_SOURCE="$PROJECT/video/$FILM"
  elif [[ ! -f "$FILM_SOURCE" ]]; then
    local known example
    for example in "$ENGINE"/src/examples/*/"$FILM"{.blood,/main.blood}; do
      [[ ! -f "$example" ]] || die "'$FILM' is one of the engine's films. Make your own copy: bloodshot new <film> --from $FILM"
    done
    known="$(film_names | tr '\n' ' ')"
    if [[ -z "$known" ]]; then die "no film '$FILM' yet. Start it with: bloodshot new $FILM"; fi
    die "no film '$FILM' in $PROJECT/video (films: ${known% })"
  fi
  open_tree
}

list_films() {
  local name file
  # shellcheck source=/dev/null
  ROOT="$ENGINE" source "$ENGINE/scripts/lib/env.sh"
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    file="$PROJECT/video/$name.blood"
    [[ -f "$file" ]] || file="$PROJECT/video/$name/main.blood"
    printf '%-20s %s\n' "$name" "$(film_blurb "$file")"
  done < <(film_names)
}

new_film() {
  local name="${1:-}" from=copper_relay to source
  [[ -n "$name" && "$name" != -* ]] || die "usage: bloodshot new <film> [--3d | --from NAME]"
  [[ "$name" =~ ^[a-z][a-z0-9_]*$ ]] || die "a film's name is lowercase letters, digits and _, starting with a letter"
  shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --3d) from=celadon ;;
      --from) from="${2:?--from needs a name from bloodshot examples}"; shift ;;
      *) die "unknown option '$1' (usage: bloodshot new <film> [--3d | --from NAME])" ;;
    esac
    shift
  done
  find_project
  [[ ! -e "$PROJECT/video/$name.blood" && ! -e "$PROJECT/video/$name" ]] || die "video/ already has '$name'"
  if grep -rqsE "^namespace bloodshot\.$name(\.|\$)" "$ENGINE/src" --include='*.blood'; then
    die "the engine already uses the name '$name'. Choose another"
  fi
  for source in "$ENGINE"/src/examples/*/"$from".blood "$ENGINE"/src/examples/*/"$from"/main.blood; do
    [[ -f "$source" ]] || continue
    to="$PROJECT/video/$name.blood"
    if [[ "$source" == */main.blood ]]; then
      cp -r "${source%/main.blood}" "$PROJECT/video/$name"
      to="$PROJECT/video/$name"
    else
      cp "$source" "$to"
    fi
    # `copper_relay` names the film, `Copper Relay` titles it and `copper-relay` names its temporary files.
    find "$to" -type f -name '*.blood' -exec sed -i -e "s/\\b$from/$name/g" \
      -e "s/\\b${from//_/-}/${name//_/-}/g" -e "s/\\b$(title_of "$from")/$(title_of "$name")/g" {} +
    echo "Created ${to#"$PROJECT/"}, a copy of $from to change"
    echo "Next: bloodshot verify $name"
    return
  done
  die "the engine has no film '$from' (see bloodshot examples)"
}

# `copper_relay` -> `Copper Relay`
title_of() {
  local word out=""
  for word in ${1//_/ }; do out+=" ${word^}"; done
  printf '%s\n' "${out# }"
}

source_hash() {
  (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1)
}

# The engine's film commands all build through build_if_needed. This one builds a project's film.
# Only the film being built is staged, so a broken one can't stop the others. It rebuilds
# when the film's contents change, not its dates, because staging changes the dates.
define_film_build() {
  [[ -n "$PROJECT" ]] || return 0
  build_if_needed() {
    local stage="$TREE/src/examples/project" next="$WS/film.new" hash
    EXAMPLE_NAME="$FILM"
    EXAMPLE_BIN="$TREE/target/films/$FILM"
    (
      exec 7>>"$WS/.build"
      flock 7
      rm -rf "$next"
      mkdir "$next"
      cp -rL "$FILM_SOURCE" "$next/"
      hash="$(source_hash "$next")$(stat -c %Y "$BS_ARM64_DEPS/.complete" 2>/dev/null || true)"
      if [[ -x "$EXAMPLE_BIN" && "$(cat "$EXAMPLE_BIN.source" 2>/dev/null)" == "$hash" ]]; then exit 0; fi
      rm -rf "$stage"
      mv "$next" "$stage"
      EXAMPLE_DIR=""
      EXAMPLE_FILE="$stage/$FILM.blood"
      if [[ -d "$stage/$FILM" ]]; then
        EXAMPLE_DIR="$stage/$FILM"
        EXAMPLE_FILE="$EXAMPLE_DIR/main.blood"
      fi
      EXAMPLE_ENTRY="$(awk '/^namespace[[:space:]]/ { print $2; exit }' "$EXAMPLE_FILE").main"
      [[ "$EXAMPLE_ENTRY" != .main ]] || die "video/$FILM needs a first line like: namespace bloodshot.$FILM"
      # Name the project's file in errors, not the staged copy. The linker's warning means nothing here.
      compile_example 2>&1 | sed -u -e 's#src/examples/project/#video/#g' -e '/warning: -z pack-relative-relocs ignored$/d'
      printf '%s\n' "$hash" > "$EXAMPLE_BIN.source"
    ) >&2
    [[ "$cmd" != render ]] || render_defaults
  }
}

# ── Output ─────────────────────────────────────────────────────────────────────────────────────

output_path() {
  mkdir -p "$PROJECT/video/output"
  printf '%s\n' "$PROJECT/video/output/$1"
}

# A film runs in the engine copy, so resolve the caller's paths first.
path_flags() {
  ARGS=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --audio-copy|--audio-out|--still|--stills|--strip|--beats|--out|-o|--render|--export-glb|--params-json)
        ARGS+=("$1")
        if [[ $# -gt 1 ]]; then
          if [[ "$2" == \{* ]]; then ARGS+=("$2"); else ARGS+=("$(caller_path "$2")"); fi
          shift
        fi
        ;;
      --audio-copy=*|--audio-out=*|--still=*|--stills=*|--strip=*|--beats=*|--out=*|--render=*|--export-glb=*)
        ARGS+=("${1%%=*}=$(caller_path "${1#*=}")")
        ;;
      *) ARGS+=("$1") ;;
    esac
    shift
  done
}

# The engine takes a bare 90 as milliseconds, but `frames` takes it as a frame. Ask instead.
check_time() {
  [[ ! "$1" =~ ^[0-9]+$ ]] || die "write f$1 for frame $1, or ${1}ms for a time"
}

has_nvenc() {
  [[ -e /dev/nvidiactl ]] && [[ "$(ffmpeg -hide_banner -encoders 2>/dev/null)" == *h264_nvenc* ]]
}

# run_render has split its arguments into render_pos and render_flags by the time it builds.
render_defaults() {
  local flags=" ${render_flags[*]-} "
  if [[ ${#render_pos[@]} -lt 2 ]]; then render_pos[1]="$(output_path "$FILM.mp4")"; fi
  # --draft and --previs choose their own size and rate.
  if [[ ! "$flags" =~ \ --(draft|previs)\  ]]; then
    if [[ -n "$SIZE" && "$flags" != *" --size"[\ =]* ]]; then render_flags+=(--size "$SIZE"); fi
    if [[ -n "$FPS" && "$flags" != *" --fps"[\ =]* ]]; then render_flags+=(--fps "$FPS"); fi
  fi
  [[ "$flags" != *" --backend"[\ =]* ]] || return 0
  if [[ -n "$BACKEND" ]]; then
    render_flags+=(--backend "$BACKEND")
  elif [[ "${render_pos[1]}" == *.mp4 && "${render_pos[1]}" != *.av1.mp4 &&
          ! "$flags" =~ \ --(preset|crf|film-grain|transparent|draft|previs)[\ =] ]] && has_nvenc; then
    render_flags+=(--backend nvenc)
  fi
}

qa_film() {
  local film="$1" movie wav
  shift
  find_project
  film="${film##*/}"
  film="${film%.blood}"
  movie="$PROJECT/video/output/$film.mp4"
  [[ -f "$movie" ]] || die "no video/output/$film.mp4 yet. Run: bloodshot render $film"
  open_shared
  if [[ -n "$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$movie")" ]]; then
    wav="$(mktemp -d)"
    # shellcheck disable=SC2064
    trap "rm -rf '$wav'" EXIT
    ffmpeg -v error -i "$movie" -map 0:a:0 -c:a pcm_s16le "$wav/$film.wav"
    set -- --audio "$wav/$film.wav" "$@"
  else
    echo "bloodshot: $film.mp4 has no sound, so this checks only the picture" >&2
  fi
  "$TREE/scripts/bloodshot" qa --video "$movie" "$@"
}

serve() {
  local port=8090 host=0.0.0.0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --port) port="${2:?--port needs a number}"; shift ;;
      --port=*) port="${1#--port=}" ;;
      --local) host=127.0.0.1 ;;
      *) die "usage: bloodshot serve [--port 8090] [--local]" ;;
    esac
    shift
  done
  find_project
  local dir title shown="$host"
  dir="$PROJECT/video/output"
  title="$(basename "$PROJECT")"
  mkdir -p "$dir"
  open_shared
  build_tool serve
  # The address other machines reach this one by. The lookup sends nothing.
  if [[ "$host" == 0.0.0.0 ]]; then
    shown="$(ip -4 route get 192.0.2.1 2>/dev/null | sed -n "s/.* src \([0-9.]*\).*/\1/p")"
  fi
  exec "$TOOL_BIN" "$dir" "$host" "$port" "$title" "${shown:-localhost}"
}

# ── Learning and upkeep ────────────────────────────────────────────────────────────────────────

# The FFmpeg that `setup` staged goes first on PATH. Elsewhere, this keeps the system's.
use_ffmpeg() {
  local ROOT="$ENGINE"
  # shellcheck source=scripts/lib/linux-arm64.sh
  source "$ENGINE/scripts/lib/linux-arm64.sh"
  bs_use_linux_arm64_deps
}

# Films load only PNG. FFmpeg draws an SVG, but takes one without a width as 100 x 100, and
# doesn't say that its pixels are premultiplied, which darkens anything see-through. So give the
# SVG its size, and FFmpeg the missing fact.
to_png() {
  local usage="usage: bloodshot png <picture> <out.png> [--width PIXELS]" files=() width="" filter
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --width) width="${2:-}"; [[ "$width" =~ ^[1-9][0-9]*$ ]] || die "$usage"; shift ;;
      -*) die "$usage" ;;
      *) files+=("$1") ;;
    esac
    shift
  done
  [[ ${#files[@]} -eq 2 && "${files[1]}" == *.png ]] || die "$usage"
  local in="${files[0]}" out="${files[1]}"
  [[ -f "$in" ]] || die "no file $in"
  [[ ! "$in" -ef "$out" ]] || die "name a different output file"
  use_ffmpeg
  mkdir -p "$(dirname "$out")"
  if [[ "${in,,}" == *.svg ]]; then
    local svg root tag w h box=""
    local tag_re='<svg[^>]*>' n='([0-9]*[.]?[0-9]+)' s='[[:space:],]+'
    local box_re="viewBox=[\"'][[:space:]]*[-+0-9.e]+$s[-+0-9.e]+$s$n$s$n"
    local w_re="[[:space:]]width=[\"']$n(px)?[\"']" h_re="[[:space:]]height=[\"']$n(px)?[\"']"
    svg="$(cat "$in")"
    [[ "$svg" =~ $tag_re ]] || die "$in isn't an SVG"
    root="${BASH_REMATCH[0]}"
    if [[ "$root" =~ $box_re ]]; then
      w="${BASH_REMATCH[1]}" h="${BASH_REMATCH[2]}"
    else
      [[ "$root" =~ $w_re ]] || die "$in gives no size: its <svg> tag needs a viewBox"
      w="${BASH_REMATCH[1]}"
      [[ "$root" =~ $h_re ]] || die "$in gives no size: its <svg> tag needs a viewBox"
      h="${BASH_REMATCH[1]}" box=" viewBox=\"0 0 $w ${BASH_REMATCH[1]}\""
    fi
    width="${width:-1024}"
    h="$(awk -v W="$width" -v w="$w" -v h="$h" 'BEGIN { if (w > 0) r = int(W * h / w + 0.5); print (r > 1 ? r : 1) }')"
    tag="$(printf '%s' "${root#<svg}" | tr '\n' ' ' | sed -E "s/[[:space:]]+(width|height)=(\"[^\"]*\"|'[^']*')//g")"
    TEMP="$(mktemp -d)"
    trap 'rm -rf "$TEMP"' EXIT
    printf '%s\n' "${svg/"$root"/"<svg width=\"$width\" height=\"$h\"$box$tag"}" > "$TEMP/sized.svg"
    in="$TEMP/sized.svg"
    filter=setparams=alpha_mode=premultiplied
  else
    filter="scale=${width:-iw}:-1:flags=lanczos"
  fi
  ffmpeg -v error -y -i "$in" -frames:v 1 -update 1 -vf "$filter" "$out" || die "couldn't convert ${files[0]}"
  echo "Wrote $out ($(ffprobe -v error -show_entries stream=width,height -of csv=p=0:s=x "$out"))"
}

guide() {
  local dir="$ENGINE/skills/bloodshot" topic="${1:-}" file
  case "$topic" in
    "")
      echo "bloodshot guide <topic>:"
      echo "  projects          Films in your own repositories"
      echo "  spark             What works on this machine, and what doesn't"
      echo "  overview          What the engine has, and fixes for common problems"
      for file in "$dir"/references/*.md; do
        topic="${file##*/}"
        printf '  %-17s %s\n' "${topic%.md}" "$(sed -n 's/^# //p;T;q' "$file")"
      done
      return
      ;;
    overview) file="$dir/SKILL.md" ;;
    projects) file="$ENGINE/docs/external-projects.md" ;;
    spark) file="$ENGINE/docs/spark.md" ;;
    *) file="$dir/references/$topic.md" ;;
  esac
  [[ "$topic" != */* && -f "$file" ]] || die "no guide '$topic' (run bloodshot guide for the list)"
  cat <<EOF
<!-- $file
Written for work inside the engine. In a project, read:
  ./scripts/bloodshot X    as  bloodshot X
  ./target/<film> --flag   as  bloodshot run <film> --flag
  src/examples/.../        as  video/
  copper_relay, celadon    as  your copy: bloodshot new <film>, or bloodshot new <film> --3d
Links are relative to the file above. -->

EOF
  cat "$file"
}

doctor() {
  local bad=0 commit blood name
  ok() { printf 'ok    %s\n' "$*"; }
  no() { printf 'FAIL  %s\n' "$*"; bad=1; }
  if ! commit="$(git -C "$ENGINE" log -1 --format='%h %s' 2>/dev/null)"; then
    no "engine: $ENGINE is not a git checkout"
    return 1
  fi
  ok "engine: $ENGINE at $commit"
  if [[ -n "$(git -C "$ENGINE" status --porcelain 2>/dev/null)" ]]; then
    echo "note  engine: it has uncommitted changes, which projects don't use"
  fi
  # shellcheck source=/dev/null
  ROOT="$ENGINE" source "$ENGINE/scripts/resolve-blood.sh"
  if [[ "$BLOOD" == "$ENGINE/.toolchain/"* && -x "$BLOOD" && -d "$ENGINE/pkg" ]]; then
    blood="$("$BLOOD" --version 2>/dev/null | head -1)"
    ok "compiler: $blood"
  else
    no "compiler: run ./scripts/bloodshot setup in $ENGINE"
  fi
  if name="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null)"; then
    ok "GPU: $name"
  else
    no "GPU: nvidia-smi can't reach one"
  fi
  use_ffmpeg
  if has_nvenc && ffmpeg -v error -f lavfi -i color=s=320x240:d=0.1 -c:v h264_nvenc -f null - 2>/dev/null; then
    ok "encoder: NVENC"
  else
    echo "note  encoder: NVENC isn't available, so videos encode on the CPU"
  fi
  if [[ "$(readlink -f "$(command -v bloodshot || true)")" == "$ENGINE/scripts/bloodshot-external" ]]; then
    ok "command: $(command -v bloodshot)"
  else
    no "command: bloodshot on PATH isn't this one. Run $ENGINE/scripts/install-user.sh"
  fi
  if PROJECT="$(project_root)"; then
    find_project
    ok "project: $PROJECT, engine ${REVISION:-follows the checkout}"
    if [[ -d "$WS" ]]; then ok "build cache: $(du -sh "$WS" | cut -f1) in $WS"; fi
  else
    echo "note  project: none here (bloodshot init starts one)"
  fi
  return "$bad"
}

clean() {
  local dir dirs=()
  case "$*" in
    "") find_project; dirs=("$WS") ;;
    --all) dirs=("$WORKSPACES"/*) ;;
    *) die "usage: bloodshot clean [--all]" ;;
  esac
  for dir in "${dirs[@]}"; do
    [[ -d "$dir" ]] || continue
    exec 8>>"$dir/.use"
    flock -n 8 || die "a command is still using $dir"
    discard "$dir/engine"
    discard "$dir/engine.new"
    rm -rf "$dir"
    echo "Deleted $dir"
  done
}
