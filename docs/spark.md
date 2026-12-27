# Bloodshot on a DGX Spark

`bloodshot-spark` is an unofficial fork of [anomalyco/bloodshot](https://github.com/anomalyco/bloodshot)
that makes it work well on the NVIDIA DGX Spark (GB10) and other arm64 Linux machines.
It was tested on one DGX Spark running Ubuntu 24.04.

## Install

Install the system packages, and [Rust](https://rustup.rs) 1.87 or newer if you don't have it:

```sh
sudo apt install build-essential git curl patch xz-utils clang-20 glslc \
  libwayland-dev libxkbcommon-x11-dev libxcb-randr0-dev \
  libfontconfig-dev libfreetype-dev libharfbuzz-dev libfribidi-dev libicu-dev \
  libglu1-mesa-dev libcairo2-dev libpng-dev libexif-dev zlib1g-dev \
  fonts-noto-core fonts-noto-mono fonts-dejavu-core fonts-liberation
```

`./scripts/bloodshot frames` also needs `libmagickwand-6.q16-dev`. Don't install Ubuntu's
`ffmpeg` or plain `clang` for this. At 6.1 and 18, they are too old.

Then set up the checkout and render a film:

```sh
git clone https://github.com/bitfrost/bloodshot-spark
cd bloodshot-spark
./scripts/bloodshot setup
./scripts/bloodshot verify copper_relay
./scripts/bloodshot render copper_relay target/relay.mp4 --backend nvenc
```

Expect `CLEAN (150 frames, 0 findings, ...)` from `verify`. `--backend nvenc` encodes on the
Spark's hardware encoder. Leave it out to encode on the CPU.

`setup` needs no `sudo`. Beside the Blood toolchain, it puts these in
`.toolchain/linux-arm64-r1/`:

- FFmpeg 8.1 with its headers, checked against a pinned SHA-256
- wgpu-native v29.0.1.1, built from source with the [stale frame fix](#stale-frames)
- a `clang` link to the newest Clang you have, 19 or later

## What this fork changes

### Stale frames

With the stock wgpu-native, a render on the Spark could contain frames, or parts of frames,
left over from an earlier readback. Nothing reported an error, and which frames were wrong
changed from run to run.

wgpu maps its readback buffer without the Vulkan barrier that makes GPU writes visible to
the CPU ([wgpu #9306](https://github.com/gfx-rs/wgpu/issues/9306)). `setup` builds
wgpu-native with a backport of the open fix, [wgpu #11270](https://github.com/gfx-rs/wgpu/pull/11270).
A standalone copy-and-map test read stale data in 2,228 of 48,000 maps with the stock library
and in none of 48,000 with the patched one.

The patches are in [scripts/patches/](../scripts/patches/). Delete them, and the build step in
[linux-arm64-setup.sh](../scripts/linux-arm64-setup.sh), once wgpu-native ships the fix.

If you set `WGPU_HOME` yourself, you get that library instead, with or without the fix.

### Render speed

| `copper_relay`, 1920x1080, 150 frames, NVENC | Upstream | This fork |
|---|---|---|
| Render | 7.5 fps | 33 fps |
| Render with `--frame-hashes` | 6.4 fps | 29.6 fps |

- **Film grade.** The Linux `CinemaGrade` pass ran on one CPU core. It now runs on all of
  them ([optics.h](../src/linux/optics.h)).
- **Frame hashes.** SHA-256 now uses the Arm instructions, which takes a 1080p frame from
  23 ms to 4 ms ([receipt.c](../src/linux/receipt.c)).

The output doesn't change: all 150 frame hashes match upstream's, and the old and new grade
agree byte for byte on 3,000 random images and settings.

### Monospace and serif text

On Ubuntu, [fonts-linux.conf](../scripts/fonts-linux.conf) resolved `monospace` and `serif` to
Noto Sans, so terminals and code were drawn in a proportional face. Both now get their own
typeface.

### Setup and tools

- `setup` stops with a clear message if Clang is older than 19, FFmpeg is older than 8.0, or
  `glslc` is missing. Before, you found out later from an unclear build or render error.
- `./scripts/bloodshot frames` finds the arm64 ImageMagick headers.
- `./scripts/bloodshot check` gives each test 300 seconds on Linux, as it does on macOS. On a
  first run, compiling shaders pushed four tests past the old 30 second limit.
- `bloodshot update` no longer offers the x86-64 build to an arm64 machine. There is no
  published arm64 Linux build, so update with `git pull` and rerun `setup`.

## Known limits

- **Path tracing is slow.** Bloodshot's Linux path tracer is a compute shader and doesn't use
  the GPU's ray tracing cores. `celadon`, 120 frames at 1080p, takes about 2 min 40 s.
- **Check path-traced glass by eye.** Most of the failing tests below cover glass, nested
  transparent objects and caustics in the Linux path tracer.
- **`./scripts/bloodshot check` doesn't pass.** It stops at the test step with 2,384 of 2,411
  tests passing. Unmodified upstream fails the same 27 tests on the same machine, plus two
  that pass here. Upstream's CI doesn't run these GPU tests on Linux.

  | Area | Failing tests |
  |---|---|
  | Path tracer | 21 |
  | Custom shader stamps | 3 |
  | Text, canvas and project generator | 3 |

  Every other step of the check passes.
- **Some shader stamps don't compile or run.** The built-in `orb` stamp uses Metal syntax
  that Bloodshot's Linux translator doesn't support. One water simulation test fails with Ubuntu's
  `glslc` 2023.8 but passes with 2026.5. If a stamp fails, try putting a newer `glslc` first on
  your `PATH`.
- **The viewer window is untested.** `./scripts/view` builds, but the test machine had no display.
- **There is no packaged arm64 Linux CLI.** Build from source as above.

## Troubleshooting

- **`ignoring cache directory ... writable by group or others`.** Ubuntu creates
  `~/.cache/blood` group-writable, so Blood uses `/tmp` and loses its cache on reboot. Run
  `chmod go-w ~/.cache/blood`.
- **`Opening /dev/dri/card0 failed: Permission denied`.** This is harmless. Mesa's drivers
  are looking for a GPU before NVIDIA's is picked. Set `BLOODSHOT_GPU_INFO=1` to see which GPU
  is used.
- **Several checkouts or worktrees.** Set `BLOODSHOT_LINUX_DEPS` to one directory and they
  share a single copy of FFmpeg and wgpu-native.
- **Newer upstream changes.** Merge `dev` from `https://github.com/anomalyco/bloodshot`, then
  rerun `setup`.
- **Your own FFmpeg.** Set `BLOODSHOT_FFMPEG_ROOT` to a prefix with `include/`, `lib/` and `bin/`.
- **Rebuild the dependencies.** Run `./scripts/linux-arm64-setup.sh --force`.
