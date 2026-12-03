# Contributing to osiso (Tauri edition)

A small desktop flasher: pick a system image, pick a drive, write it.

## Build

```sh
npm install
npx tauri dev        # 开发
npx tauri build      # 产出 .app
./scripts/package.sh # → pack/osiso-<版本>-<架构>.app.tar.xz
```

## The trap that will bite you

**Tauri embeds the whole `frontendDist` directory into the binary.**

The packaging output must therefore never land in `dist/`. It happened here:
the script wrote a 7 MB `.app` into `dist/`, and the next build embedded its
own previous version — the binary jumped from 3.1 MB to 7.3 MB, and because the
embedded payload was already compressed, xz could not squeeze it any further
(25% instead of 54%). It looked like "Tauri binaries are incompressible".
They are not.

Now:

- packaging output goes to `pack/`, separate from the frontend;
- `scripts/package.sh` refuses to run if `dist/` contains an `.app` or a
  `.tar.xz`.

If the binary size jumps, check `dist/` first.

## The disk core is shared

`src-tauri/src/{disk,flasher,catalog}.rs` are **copies** of the Slint
edition's files, on purpose — each edition is a separate repository, so
changing the core means changing it in all of them.

The contract is in `osiso-dev/mneme`, story
`261202.osiso-three-frontends`. In short:

- only whole disks, never a partition;
- the system disk is never a target;
- flush and `sync` before the write counts as done;
- read the head back and compare;
- never report success for a write that did not happen.

## The frontend has no build step

`dist/` is the final artefact — plain HTML/CSS/JS, no bundler.
`tauri.conf.json` sets `withGlobalTauri`, so the JavaScript talks to Rust
through `window.__TAURI__` with no npm imports at all.

## Icons

Use the Tauri generator, do not assemble an iconset by hand:

```sh
npx tauri icon assets/icon.svg
```

(`iconutil` is picky about hand-made iconsets, and Tauri's PNG decoder
rejects some of them.)
