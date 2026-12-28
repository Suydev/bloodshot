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
`.toolchain/linux-arm64-r2/`:

- FFmpeg 8.1 with its headers, checked against a pinned SHA-256
- wgpu-native v29.0.1.1, built from source with the [stale frame fix](#stale-frames) and
  [hardware ray tracing](#path-tracing)
- a `clang` link to the newest Clang you have, 19 or later

To make films in your other repositories, by hand or with OpenCode, run `./scripts/install-user.sh`. See
[Films in your own repositories](external-projects.md).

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

The patch is in [scripts/patches/](../scripts/patches/), beside the one for path tracing. It
can go once wgpu-native ships the fix.

If you set `WGPU_HOME` yourself, you get that library instead, with or without the patches.

### Render speed

| `copper_relay`, 1920x1080, 150 frames, NVENC | Upstream `3fd32d5` | This fork |
|---|---|---|
| Render | 39 fps | 39 fps |
| Render with `--frame-hashes` | 21 fps | 34 fps |

- **Frame hashes.** SHA-256 now uses the Arm instructions, which takes a 1080p frame from
  23 ms to 4 ms ([receipt.c](../src/linux/receipt.c)).
- **Film grade.** The Linux `CinemaGrade` pass used to run on one CPU core, which held upstream to
  7.5 fps. Upstream's #458 now runs it on all of them, and the fork uses that version.

The output doesn't change: all 150 frame hashes match upstream's. #458 changed the hashes of graded films
slightly, so they don't match ones from before it.

### Path tracing

Upstream's Linux path tracer searches the scene for ray hits in a compute shader. This fork
uses the GPU's ray tracing cores for that, through Vulkan ray queries. It also runs the path
tracer's denoiser on the GPU instead of the CPU.

| `celadon`, 1920x1080, 120 frames, NVENC | Render |
|---|---|
| Shader search, CPU denoiser | 158 s |
| Ray tracing cores, CPU denoiser | 39 s |
| Ray tracing cores, GPU denoiser | 25 s |

With the ray tracing cores, the ten scenes of the repo's `trace_benchmark` run 1.4 to 6.4
times faster, with the same error against a shared 2,048-sample reference.

- **The picture is the same, the hashes aren't.** In two `celadon` stills, fewer than 0.1% of
  pixels differ from the shader's result, by at most 18 of 255 levels. Repeated renders
  give identical frame hashes, but they don't match hashes from before this change.
- **Moving objects still use the shader.** wgpu has no hardware motion blur, so anything that
  moves or deforms while the shutter is open is searched the old way, and everything else
  on the ray tracing cores. A moving camera doesn't matter.
- **The denoiser gives the CPU's picture.** In the same two stills, about 20 of 2 million pixels
  differ, each by 1 of 255 levels. It takes about 20 ms per 1080p frame instead of 170 ms, and
  400 MB of memory. Set `BLOODSHOT_GPU_DENOISE=0` for the CPU version, which also takes over by
  itself if the GPU one fails. The two are separate code, so a change to
  [filter.c](../src/linux/trace/filter.c) also belongs in
  [denoise.wgsl.inc](../src/linux/trace/gpu/denoise.wgsl.inc). A test compares them.
- **The Spark skips upstream's integrated GPU limits.** Upstream sends integrated GPUs very
  small batches of work, to stay clear of driver time limits. The Spark counts as one because it
  shares system memory, and with those limits 20 frames of `celadon` took 55% longer. It still gets
  upstream's timed batches, which shrink if one takes more than 250 ms.
- **To compare or rule out the ray tracing cores,** set `BLOODSHOT_RAY_QUERY=0`. With
  `BLOODSHOT_GPU_INFO=1`, `trace:` lines say `rays=hardware` or `rays=shader`, and whether the
  denoiser ran on the GPU.

wgpu calls its ray queries experimental, and wgpu-native has no C functions for them. The
patch adds five. If a scene's ray tracing structures can't be built, Bloodshot prints
`hardware ray queries off` and carries on with the shader. The code is in
[query.c](../src/linux/trace/gpu/query.c) and
[query.wgsl.inc](../src/linux/trace/gpu/query.wgsl.inc).

### Path tracer and stamp fixes

We found these bugs in the Linux code through tests that upstream's CI doesn't run there. Except where noted,
they applied to both the GPU and the CPU tracer.

Upstream has since fixed most of them, and the fork now uses its code for these:

- **Thin glass** (`thin_thickness`) let some light through twice, turned black when stacked, and ignored thin
  film colours.
- **Telephoto shots** had speckled self-shadowing, and **panels** could leak light along their diagonal.
- **Translucent sheets** lit from behind kept their old light in temporal shots after the lamp was covered.
- **`candidates`** in `Trace3D` barely reduced noise.
- **Bad input** that the Mac refuses was accepted: instances that go flat partway through the shutter, and
  invalid hair maps.
- **The `orb`, `comet_trail`, `shockwave` and `anamorphic_flare` stamps** never compiled on Linux, and a
  stamp frame that was too large failed without saying why.
- **Glossy reflections in temporal shots** bled into the dark gaps beside them. Upstream fixed the CPU
  tracer and denoiser. The fork makes the same two changes to its GPU ones.

These are still fixed only here:

- **16-bit PNGs without a colour tag**, which is how Bloodshot writes them, loaded too bright as textures
  embedded in a model. Mid-grey, 128, came back as 186. Upstream's #441 fixed the same bug for stills.
- **The denoiser left a line across flat surfaces** where they ran out of focus: grain on one side,
  smooth on the other. It now blends the two.
- **Random-walk skin** (`subsurface_random_walk`) let no light through thin, backlit parts. Upstream added it
  to the CPU tracer, but its GPU tracer still swaps in a simpler model without a warning. The fork sends
  those scenes to the CPU tracer, so they're right but slower.

### Nested and frosted glass

- **Glass inside glass.** Liquid in a tumbler, ice in a drink or a bubble in a block now refracts,
  tints and casts coloured shadows correctly on both tracers, without setting
  `dielectric_priority`. Before, a ray remembered only the last surface it entered. Setting
  `dielectric_priority` still works, but moves the scene to the slower CPU tracer.
- **Frosted glass** (`transmission_roughness`) works on the GPU. Before, it rendered clear.

Upstream has since fixed most of this too, and the fork uses its code where it does. On the GPU, coloured
shadows through nested glass (`transparent_shadows`) are still fixed only here.

In a test scene with both, the GPU and CPU pictures differ by 3 parts in a million. Scenes without
these materials run the same shader as before.

Upstream's thin glass code is left out of scenes without thin glass, because it slowed `celadon` by about 15%.
With everything merged, a `celadon` frame takes about 3% longer than before upstream's #385.

Our own glass fixes didn't slow `celadon`. In four stills, at most 437 of 2 million pixels
changed, each by 1 of 255 levels, so its frame hashes are different.

[Path tracer bugs found on the DGX Spark](spark-issues.md) has the evidence for each of these bugs, and
what still needs testing on a Mac.

### Monospace and serif text

On Ubuntu, [fonts-linux.conf](../scripts/fonts-linux.conf) resolved `monospace` and `serif` to
Noto Sans, so terminals and code were drawn in a proportional face. Both now get their own
typeface.

### Setup and tools

- `setup` stops with a clear message if Clang is older than 19, FFmpeg is older than 8.0, or
  `glslc` is missing. Before, you found out later from an unclear build or render error.
- `./scripts/bloodshot frames` finds the arm64 ImageMagick headers.
- `./scripts/bloodshot check` passes on the Spark, with all 2,721 tests.
- `./scripts/bloodshot check` gives each test 600 seconds on Linux, as it does on macOS. On a
  first run, compiling shaders pushed four tests past the old 30 second limit.
- `bloodshot update` no longer offers the x86-64 build to an arm64 machine. There is no
  published arm64 Linux build, so update with `git pull` and rerun `setup`.

## Known limits

- **Some scenes use the slower CPU tracer.** It takes over by itself for alpha cutouts
  (`alpha_map`), random-walk skin, `holdout`, light-group exports, `PassReveal3D`, and the newer layered `Fog` and `Air3D`
  settings, which upstream hasn't built for the GPU on Linux.
- **`split_glass` only works on thin glass.** On solid glass it has no effect, so reflections stay noisier. Use
  more samples.
- **Only one mesh can change shape in a scene.** Use `Patch3D`, with up to 2,097,152 vertices. It has to be the
  last mesh, and it can't be used with `begin_shutter`. `DynamicMesh3D` doesn't work on Linux at any size: it
  stops with `sampled pose must replace the entire final mesh`. For several, add one fixed mesh per frame,
  which is how [aperitivo](../src/examples/studies/aperitivo.blood) does its ripples: 449 meshes, all on the
  ray tracing cores.
- **Chinese, Japanese and Korean text draws as boxes.** On Linux, `pkg/ui` falls back only to
  DejaVu Sans or Noto Sans, whatever other fonts are installed.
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
  After pulling a change to `scripts/patches/`, run `./scripts/linux-arm64-setup.sh --force`
  there. An older copy still works, but may lack ray tracing.
- **Newer upstream changes.** This fork includes upstream up to `34aee4e` (28 December 2026).
  For later ones, merge `dev` from `https://github.com/anomalyco/bloodshot`, then rerun
  `setup`.
- **Your own FFmpeg.** Set `BLOODSHOT_FFMPEG_ROOT` to a prefix with `include/`, `lib/` and `bin/`.
- **Rebuild the dependencies.** Run `./scripts/linux-arm64-setup.sh --force`.
