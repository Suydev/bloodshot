---
name: bloodshot
description: Make videos for the current repository with the locally installed Bloodshot engine. Use for product demos, animated explainers, motion graphics, title cards, logo animations, kinetic type, 3D and path-traced films, or any request to create, edit, preview or render a video in code, and whenever a repository has a video/bloodshot.toml.
---

# Bloodshot in any repository

`bloodshot` is a command on this machine that turns films written in Blood into video. The film's
source lives in the repository you're in, under `video/`. The engine lives elsewhere and is shared,
so never edit it to make a film.

**If this repository is Bloodshot itself** (it has `scripts/bloodshot`), stop here and follow its `AGENTS.md`.

## Workflow

1. **Look first.** Read the README, and find the product's real name, colours, fonts, logo and
   screenshots. Use them. Don't invent features, numbers or quotes.
2. **Set up once.** `bloodshot init`, then `bloodshot new <film>` (`--3d` for a path-traced scene). If anything
   fails here, run `bloodshot doctor`.
3. **Learn what you need.** `bloodshot guide` lists the guides. Read `first-film` before your first film, then
   the ones for the job, such as `graphics`, `direction` and `sound`. Find an API with
   `bloodshot catalog "text reveal" --limit 5 --json`. Don't guess names.
4. **Plan the beats.** Decide what changes in each shot, and when, before writing it.
5. **Write, then verify.** `bloodshot verify <film>` until it says `CLEAN`. Fix the film, not the check. If a
   finding doesn't say where it is, `bloodshot run <film> --lint --json` gives the text, position and time.
6. **Look at it.** `bloodshot strip <film>`, then `bloodshot frame <film> f90` for the frames that matter. Open the
   PNGs. `CLEAN` means nothing broke, not that it looks good. Fix and repeat.
7. **Render and check.** `bloodshot render <film>`, then `bloodshot qa <film>`. Look at frames from the finished
   movie with `bloodshot frames video/output/<film>.mp4 --at 0,90,180 --out picks.png`.
8. **Report** where the video is, and what you did not check. You can't hear the sound, so say so.

The user may be on another machine. `bloodshot serve` shows `video/output/` in a browser on their network.
It runs until stopped, so start it in the background, and only if they ask to watch there.

## Files

| Path | What |
|---|---|
| `video/<film>.blood` | A film. Its first code line is `namespace bloodshot.<film>` |
| `video/<film>/main.blood` | A larger film, with helper `.blood` files beside it |
| `video/assets/` | Pictures, fonts and sound the films use |
| `video/output/` | Results. Git ignores it |
| `video/bloodshot.toml` | Optional size, frame rate, encoder and engine version |

**In a film's code, `project/` is the root of the repository.** Films run inside the engine, so a plain
relative path finds the engine's files, not yours:

```blood
images: [bloodshot.ImageSpec { slot: 1u32, path: "project/video/assets/logo.png" }]
```

On the command line, paths are relative to the folder you're in, as usual.

Films don't share code. Copy a helper, or put related films in one film with several beats.

## Reading the guides

The guides were written for work inside the engine. Translate as you read:

| In a guide | Here |
|---|---|
| `./scripts/bloodshot X` | `bloodshot X` |
| `./target/<film> --flag` | `bloodshot run <film> --flag` |
| `src/examples/.../<film>.blood` | `video/<film>.blood` |
| `target/out.png` | `video/output/out.png` |
| A link to `src/...` | A file in the engine, whose folder `bloodshot guide <topic>` prints at the top. Read it there |

`bloodshot run <film> --help` lists every film flag. The useful ones for iterating:
`--stills video/output/look --at f0,f30,f60` and `--set NAME=VALUE`. `bloodshot render <film> --draft` makes a quick, small video.

## Pieces of a 2D film

The starter film shows the structure: a beat grid, a `Scene`, a `Painter` and a soundtrack. For the rest, look up
the exact signature with `bloodshot catalog "<name>" --json`. It searches names better than plain words.

| For | Use |
|---|---|
| A title that rises into place, or other arrivals | `draw_masked_rise`, `draw_text_reveal` |
| Text, and measuring it to align or centre | `draw_text`, `exact_advance` (`text_w` is only an estimate) |
| A logo or screenshot | `Scene.images` with `Stage.image` or `Stage.image_clipped` |
| Cards, boxes and lines | `draw_panel`, `Sketch` |
| Moving or fading a group together | `Stage.layer_begin` and `Stage.layer_end` |
| Several scenes | One `Seq` beat each, drawn by time in one `Painter`. List hard cuts in `Scene.cuts` |
| Ticks and other synthesized sounds | `audio.sfx.Track` |

Traps:

- **Times:** write `f90` for a frame or `1500ms` for a time. In film flags, a bare `90` means 90 ms.
- **Text that starts with "j"** loses the end of its tail. Start the string with a space.
- **Transparency blends in linear light,** so faint light-on-dark looks brighter than in a browser. Check it in a still,
  or use the final solid colour.
- **`Prop.ease_at`** takes `(mut seq, to, EaseSpan { at_ns, duration_ns, ease })`. The `direction` guide shows an old form.

## On this machine

- **Pictures must be PNG.** Convert an SVG, JPEG or WebP with `bloodshot png logo.svg video/assets/logo.png --width 1200`,
  at twice the size you'll show it. It keeps colours and proportions right, which a plain `ffmpeg` command doesn't.
  Apple's SF Symbols don't work here.
- **Video encodes on the GPU** (NVENC) when it can. `--backend ffmpeg --crf 14` is slower and higher quality.
- **3D runs on the ray tracing cores.** `BLOODSHOT_SPP=8` before a command makes a rough, fast preview.
  Alpha cutouts, random-walk skin, `holdout` and layered fog fall back to the CPU and are much slower.
- **One mesh per scene can change shape,** with `Patch3D`, and it must be the last one. `DynamicMesh3D` doesn't
  work on Linux. For several, prebuild one mesh per frame.
- **Chinese, Japanese and Korean text draws as boxes.** Check with a still, and use a PNG if you need it.
- **`MESA` and `TU: error` lines are harmless.** Another driver looked for a GPU first. `sink=ffmpeg` is normal too:
  NVENC runs through FFmpeg.
- A first build takes several seconds, and later ones about one. Long 3D renders can take many minutes, so render
  a few frames first, use `--from` and `--to`, and add `--resume` so an interrupted render can continue.

More in `bloodshot guide spark` and `bloodshot guide projects`.

## Rules

- Don't commit `video/output/`, and don't commit at all unless asked.
- Keep silence silent. Add music, voice or effects only if the film calls for them.
- No more than three flashes in any second. `bloodshot qa` checks.
- If the engine has a bug, tell the user with a small film that shows it. Don't patch the engine.
