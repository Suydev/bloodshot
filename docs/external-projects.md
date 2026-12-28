# Films in your own repositories

Keep a film in the repository it's about, and use this checkout as the engine. The film's source and
assets stay in that repository. Nothing of theirs ends up in this one.

This works on Linux. It's part of the `bloodshot-spark` fork, not upstream Bloodshot.

## Install

[Set up the engine](spark.md#install) first. Then:

```sh
./scripts/install-user.sh
bloodshot doctor
```

It needs no `sudo`. It adds two links into this checkout:

- `~/.local/bin/bloodshot`, the command
- `~/.config/opencode/skills/bloodshot`, a skill that teaches OpenCode to use it

`./scripts/install-user.sh --uninstall` removes both.

## Make a film

```sh
cd ~/dev/my-app
bloodshot init
bloodshot new intro          # or: bloodshot new intro --3d
bloodshot verify intro
bloodshot strip intro
bloodshot render intro
bloodshot serve              # watch it from another machine
```

```text
my-app/video/
├── intro.blood         a film (or intro/main.blood with helper files beside it)
├── assets/             pictures, fonts and sound
├── bloodshot.toml      settings
├── output/             results, ignored by Git
└── .gitignore
```

`bloodshot help` lists the commands. Or ask OpenCode, in any repository:

> Use Bloodshot to make a 20-second introduction to this app with our logo and colours.

**Paths in a film start with `project/`,** which is the root of your repository:
`project/video/assets/logo.png`. A path without it is looked up in the engine, so `assets/fonts/...` still finds
the engine's fonts. Paths on the command line work as usual.

**Pictures must be PNG.** `bloodshot png logo.svg video/assets/logo.png --width 1200` converts an SVG, JPEG or WebP.

**Settings.** `video/bloodshot.toml` can set a `size`, `fps` and `backend` for `bloodshot render`. Flags on the
command line win. Without a `backend`, MP4s encode with NVENC where the GPU has it.

## Watch from another machine

`bloodshot serve` lists `video/output/` at `http://<this machine>:8090/`, and the page updates after each render.
**Anyone on your network can see it** while it runs, but only the results, not the rest of the repository.
Use `--local` to keep it to this machine. Ctrl+C stops it.

## How it works

Blood compiles a film as part of the engine's workspace. So the command keeps a private copy of the engine for
each project in `~/.cache/bloodshot/workspaces/`, puts the film in it, builds it there, and writes the
result to your repository.

- **Projects don't affect each other.** Two can have films with the same name, and render at the same time.
- **Films don't either.** Only the film you name is built, so a half-written one doesn't stop the others.
- **The compiler and GPU libraries are shared.** A project's copy takes about 550 MB, mostly the compiler's
  cache. `bloodshot clean` deletes it, and the next build makes it again.
- **Blood versions don't clash.** The command always uses the engine's own compiler, whatever `blood` your
  `PATH` has.

## Update the engine

```sh
cd ~/dev/bloodshot-spark
git pull
./scripts/bloodshot setup
```

Projects move to the new version the next time you use them. They use the engine's last commit, so uncommitted
changes to it have no effect. An update waits for renders that are still running.

To keep a project on one version, set `revision` in its `video/bloodshot.toml` to an engine commit. That works
until the engine moves to a newer Blood compiler. Then the command asks you to update `revision`.
