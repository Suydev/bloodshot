# Path tracer bugs found on the DGX Spark

Bugs in upstream Bloodshot that this fork fixes, with the evidence for each. None is reported
upstream at the moment. We filed the first seven on 27 December 2026 as anomalyco/bloodshot #365 to
#371 and withdrew them the same day. We found the others later. All need a Mac test before we file them.

## Before filing one upstream

1. **Run its tests on a Mac,** on unmodified upstream. See [Test on a Mac](#test-on-a-mac).
2. **If they pass there,** say in the report that the bug is on Linux and that macOS is fine, with the
   Mac's chip and macOS version.
3. **If they fail there too,** it isn't a Spark bug. Report it for both platforms.
4. **Name the DGX Spark** in the title or first line, with its GPU (GB10) and driver.
5. **Rerun the tests on the newest upstream.** It changes daily.
6. **Send a report, not code.** Upstream's
   [contribution rules](../CONTRIBUTING.md) refuse patches and proposed fixes.

## Status

Tested on a DGX Spark (Ubuntu 24.04.5, NVIDIA GB10, driver 580.196.07) with wgpu-native 29 from
`setup`, which carries this fork's patches.

| # | Bug | Upstream `3a29196` | Upstream since | This fork | macOS |
|---|---|---|---|---|---|
| 1 | Thin glass too bright, black when stacked, caustics missing or doubled | Fails on both (too bright on the GPU only) | Fixed in #385 | Fixed | Not tested |
| 2 | Telephoto self-shadowing, and light through a panel's diagonal | Fails on both | Fixed in #385 | Fixed | Not tested |
| 3 | Old light stays on backlit translucent sheets | Fails on both | Fixed in #385 | Fixed | Not tested |
| 4 | `candidates` barely reduces noise | Fails on both | Fixed in #385 | Fixed | Not tested |
| 5 | Four optical stamps don't compile, and a refused stamp gives no reason | Fails | Stamps fixed in #378, and the reason in #475 | Fixed | Not tested |
| 6 | Bad shutter and hair input | Fails on both | Fixed in #378 | Fixed | Not tested |
| 7a | Glass inside glass | Fails on both | Fixed in #362 (CPU) and #378 (GPU). `transparent_shadows` fixed in #475 on the CPU, but still fails on the GPU | Fixed | Not tested |
| 7b | Frosted glass renders clear | Fails on the GPU | Fixed in #378 | Fixed | Not tested |
| 8 | 16-bit PNGs load too bright | Same code, not run | Fails on both. Stills fixed in #441, but not textures in a model | Fixed | Not tested |
| 9 | Denoiser leaves a line where a surface runs out of focus | Same code, not run | Fails on both | Fixed | Not tested, but probably fails |
| 10 | Random-walk skin lets no light through | Fails on both | Fixed in #475 on the CPU, but still fails on the GPU | Fixed | Not tested |

"Both" means the GPU (wgpu) and the CPU (`BLOODSHOT_TRACE=cpu`) tracer.

Upstream's #378 and #385 credit #365 to #371, although we had withdrawn them. #378's author says its fixes
bring Linux in line with macOS. Where upstream has a fix, this fork now uses it. **Left to report: 9, and
the rest of 7a, 8 and 10.** All four still fail on upstream `146dcd1` (28 December 2026): 8 and 9 on both
tracers, 7a and 10 on the GPU only.

**No row has been tested on a Mac.** From reading the source, the Mac should be fine: its path tracer is
separate code (`src/mac/`) that has a step for each case. The exceptions are the light leak in 2, which
depends on Apple's own ray tracing, and 9, where the Mac's shader makes the same switch. Our fixes for
these bugs are all in `src/linux/`, which Macs don't build.

We also haven't tried another Linux machine. Bugs marked "both" also happen on the CPU tracer, so
they probably aren't specific to the Spark's GPU.

## Test on a Mac

You need an Apple Silicon Mac with macOS 15 or later. Test unmodified upstream first, to learn
whether macOS has the bugs. Then test this fork, to check that the fixes break nothing there.

```sh
cat > mac-test.sh <<'EOF'
T=src/host/tests
set --
for f in pathtrace_thin pathtrace_telephoto pathtrace_restir gpu_gfx gpu_mac_hardening \
         pathtrace_shutter pathtrace_groom pathtrace_nested pathtrace_optics \
         pathtrace_photon pathtrace_rough_glass pathtrace_sss image_png16 pathtrace_focus_seam; do
  set -- "$@" --only $T/${f}_tests.blood
done
set -- "$@" --only src/host/image/flash_limit_tests.blood
git log -1 --oneline; sw_vers; sysctl -n machdep.cpu.brand_string
./scripts/bloodshot test "$@"
EOF

git clone https://github.com/bitfrost/bloodshot-spark
git clone https://github.com/anomalyco/bloodshot bloodshot-upstream

# 1. Unmodified upstream, plus the tests it lacks (bugs 8 and 9)
cd bloodshot-upstream
cp ../bloodshot-spark/src/host/tests/{image_png16,pathtrace_focus_seam}_tests.blood src/host/tests/
./scripts/bloodshot setup
bash ../mac-test.sh 2>&1 | tee ../mac-upstream.log

# 2. This fork
cd ../bloodshot-spark
./scripts/bloodshot setup
bash ../mac-test.sh 2>&1 | tee ../mac-fork.log
./scripts/bloodshot pictures 2>&1 | tee ../mac-pictures.log
```

On the Spark, the fork runs 77 tests here and all pass. The count can differ on
upstream. Copy the results into the macOS column above.

## The bugs

Run any test file with `./scripts/bloodshot test --only src/host/tests/<file>`. The numbers are from
upstream `3a29196`.

### 1. Thin glass

`pathtrace_thin_tests.blood`, `pathtrace_photon_tests.blood`. Fixed in `3d1fca9`, now
replaced by upstream's fix from #385.

| Case | Expected | Actual |
|---|---|---|
| Lit wall behind a clear pane, `denoise_passes: 2`, against the same shot without denoising (GPU only) | Same brightness | 0.887 against 0.534 |
| Four stacked panes in front of an emitter, `bounces: 4` | 0.68 to 0.80 | 0.0 |
| Bright lamp reflected at 45°, 16 samples | Standard deviation below 0.25 | 3.12 |
| Quarter-wave coating on a pane | Reflection below 0.08 | 1.416, as uncoated |
| Caustic photons through a ruby thin-wall pane, red channel | About 0.0125 | 0.0 |
| Caustic photons with a `Pane3D` or `optical_shell` in the beam | 0.0116 | 0.0234 |

`split_glass` also failed in this file. Upstream's fix makes it work on thin glass, and the test passes.

### 2. Telephoto self-shadowing, and light through a panel's diagonal

`pathtrace_telephoto_tests.blood`. Fixed in `738c638` and `0930448`, now replaced by
upstream's fix from #385.

- An evenly lit panel 200 units away should read 0.95 to 1.05 everywhere. Some pixels are 0.0.
- A black panel in front of a bright background should be black everywhere. Single pixels on its
  diagonal read 1.5625, which is 1 of 64 samples. Upstream had no test for this one then. To run it on an
  older version, save this as `src/host/tests/leak_tests.blood`:

```
/// An opaque black panel fills the view in front of a bright environment.
namespace bloodshot

test "bloodshot.gpu: an opaque panel hides a bright environment" {
    provide { Host, std.sys.SystemStdio } {
        let g = Geometry3D {}
        let panel = g.add(Mesh3D.panel())
        let s = Scene3D {}
        s.begin(Camera3D { eye: v3(0.0, 0.0, 200.0), target: v3(0.0, 0.0, 0.0), focus_distance: 200.0, fov_y_deg: 0.4 },
            Trace3D { sample_key: .Some(7u64), spp: 64u32, bounces: 1u32, firefly_limit: 0.0, environment: v3(100.0, 100.0, 100.0) })
        s.instance(panel, Transform3D {}.yaw(0.5).pitch(0.35).scaled(4.0, 4.0, 1.0),
            Material3D { albedo: v3(0.0, 0.0, 0.0), roughness: 1.0, base_ior: 1.0 })
        let px = trace_size(g, s, 256u32, 256u32)?
        let lit = 0u64
        for i in 0..65536u64 {
            if px[4u64 * i] > 0.1 {
                lit += 1
                std.sys.Stdio.eprintln("(${i % 256}, ${i / 256}) = ${px[4u64 * i]}")
            }
        }
        assert lit == 0
    }
}
```

### 3. Old light on backlit translucent sheets

`pathtrace_restir_tests.blood`, "A-SVGF gradient probe rejects a sudden backlit shadow". Fixed in
`dc69da3`, now replaced by upstream's fix from #385.

In a temporal shot, a panel covers the lamp behind a translucent sheet. The sheet should turn black
at once. It keeps a value of 0.0171.

### 4. `candidates` barely reduces noise

`pathtrace_restir_tests.blood`, "ReSTIR DI M-weighting". Fixed in `e822d40`, now replaced by
upstream's fix from #385.

With 16 lamps, 1 sample and 16 candidates, the error should be below 0.42 times that of plain
sampling. It is 0.50 on the GPU (0.321 against 0.641) and 0.51 on the CPU (0.0097 against 0.0190).

### 5. Optical stamps don't compile

`gpu_gfx_tests.blood`, `gpu_mac_hardening_tests.blood`. Fixed in `1ce3113` and `e19c83d`, now replaced by
upstream's fixes from #378 and #475.

- `orb`, `comet_trail`, `shockwave` and `anamorphic_flare` fail with
  `shader compile error: orb_pass: <stdin>:226: error: ')' : Expected`, or the same for the others.
- A refused stamp gives no reason. `Host.shader_apply_bgra` with a width of 16385 returns 0, but
  `c_last_error_str(HostErrorChannel.Shader)` is empty.

### 6. Bad shutter and hair input

`pathtrace_shutter_tests.blood`, `pathtrace_groom_tests.blood`. Fixed in `ec1c1fe` and `32acdf0`, now
replaced by upstream's fix from #378.

| Input | Expected | Actual |
|---|---|---|
| `moving_instance` scaled from -0.37 to 0.63, so it is flat partway through the shutter | An error | It renders |
| Hair bounds with a bevel and an underside above their top | An error | It renders |
| Hair bounds with a cushion of 1e20 | It renders | `Scene3D groom expansion failed` |

### 7. Glass inside glass, and frosted glass

`pathtrace_nested_tests.blood`, `pathtrace_optics_tests.blood`, `pathtrace_photon_tests.blood`,
`pathtrace_rough_glass_tests.blood`. Fixed in `0f77a65`.

| Case | Expected | Actual |
|---|---|---|
| Sphere in a slab with the same index | Differs by less than 0.0001 | Up to 9.69 |
| Tinted slab with a clear bubble: green light left | 0.033 | 0.169 |
| Liquid overlapping both walls of a tank, `bounces: 5` | Above 0.80 | 0.0 |
| `transparent_shadows` through that liquid: green against red | Below 0.06 | 0.82 |
| Caustic photons through that liquid: green against red | Below 0.10 | 0.82 |
| `transmission_roughness` 0, 0.08 and 0.25 (GPU only) | Blurrier each time | Identical, all clear |

Upstream added nested glass to the CPU tracer in #362, and nested and frosted glass to the GPU in #378.
#475 fixed `transparent_shadows` on the CPU. This fork uses all three. The `transparent_shadows` fix on the GPU is
still ours, and so are the switches that keep scenes without such glass on the faster shader.

### 8. 16-bit PNGs load too bright

`image_png16_tests.blood`, and upstream's own `flash_limit_tests.blood` ("--mode contrast damps").
Fixed in `c4cd868`.

Bloodshot writes 16-bit PNGs with sRGB values and no colour tag. On Linux, libpng takes a file like
that for linear light and brightens it. Mid-grey, 128, loads as 186. This affects stills, `bloodshot qa`
on 16-bit frames, and 16-bit textures embedded in a model. In upstream's test, `qa` counts 4 flashes a
second in frames that were just limited to 2.

Upstream's #441 fixed stills, and the fork uses its code for those. Textures embedded in a model are still
fixed only here, in `maps.c`.

### 9. A line where a surface runs out of focus

`pathtrace_focus_seam_tests.blood`. Found while making
[aperitivo](../src/examples/studies/aperitivo.blood), as a straight line across a frosted coaster.

The denoiser's last pass has one rule for what is in focus and another for what is blurred. A pixel that is
only just out of focus gets the second rule at almost no strength, so that pass leaves it nearly
unfiltered, next to a neighbour that got the first rule in full. Points at the same depth line up on a flat
surface, so the change shows as a line, and it moves with the camera.

On a noisy floor in the test, the grain jumps 2.7 times from one band of four rows to the next. The limit is 2.
The fix runs both rules in between and blends them, in `filter.c` and `denoise.wgsl.inc`.

**This one is probably not a Linux bug.** The Mac's `pathtrace_resolve.metal.inc` makes the same switch
(`blur>0`). We haven't changed it, because we can't test it.

### 10. Random-walk skin lets no light through

`pathtrace_sss_tests.blood`, "random-walk SSS false stays bit-identical to Burley and true transmits warm
backlight".

`subsurface_random_walk` is meant to let light through thin parts, such as an ear lit from behind. In the
test, a thin backlit slab should pass more than 0.10 of the red light. On upstream's GPU tracer it passes 0.0.

Upstream added it to the CPU tracer in #475. Its GPU shader still uses the simpler Burley model instead,
and doesn't say so. A comment in `texture.wgsl.inc` shows that this is deliberate, so it's a missing feature
more than a mistake. The fork refuses such scenes on the GPU in `packet.c`, which moves them to the CPU tracer.
