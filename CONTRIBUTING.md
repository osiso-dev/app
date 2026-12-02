# Contributing to osiso

A small desktop flasher: pick a system image, pick a drive, write it.

## Build and run

```sh
cargo build              # debug
cargo build --release    # size-optimised
cargo run --release
cargo clippy -- -D warnings
cargo fmt
```

The release profile is tuned for size (`opt-level = "z"`, LTO, one codegen
unit, `panic = "abort"`, stripped). The macOS binary is about 6.8 MB.

## Before you change the write path

The disk write is the part that can destroy someone's data. If you touch
`src/flasher.rs` or `src/disk.rs`, these must still hold:

- **Only whole disks.** `/dev/sdb`, `/dev/disk2`, `\\.\PhysicalDriveN`. Never a
  partition.
- **The system disk is never a target.** A disk mounted at `/` on Linux is
  marked `is_system` and refused.
- **`sync` before the write is reported as done.** `flush()` then
  `sync_all()`, and only then the UI says it finished.
- **Read back and compare.** The first megabyte is read back from the device
  and compared with the image. A flash that reports success but did not write
  is worse than an error.

## The interface

`ui/appwindow.slint`. Some Slint facts that cost time to rediscover:

- **No `Math.round()` and no `\uXXXX` escapes.** Slint strings are literal.
  Compute the percentage in Rust and bind it as an `<int>`.
- **The conditional syntax is `if 条件 : 元素 { }`** — a colon, not braces —
  and the conditional element must be a *single* element. Wrap several in a
  layout.
- **Layouts do not stretch their children by default.** A `HorizontalLayout`
  puts each child at its content width. For the three step cards the layout is
  replaced by a container with percentage positions, so the widths are
  deterministic.
- **`x` cannot be a percentage** — only `width`, `height`, `preferred-width`
  and `preferred-height` can. Use `parent.width * 0.34` for positions.

## Threading

Slint components are not `Send`.

- Carry a `Weak<AppWindow>` into `invoke_from_event_loop` and `upgrade()`
  inside the closure.
- Cross-thread shared data is `Arc<Mutex<_>>`, not `Rc<RefCell<_>>`.
- The release profile uses `panic = "abort"`, so a panic anywhere — including
  in a background thread — takes the whole process down. Do not let a
  fallible operation panic; return an error instead.

## The catalog

The release list comes from [`x-cmd/osiso`](https://github.com/x-cmd/osiso) —
the same catalog the `x osiso` command line and the site use. Do not add a
local copy of the release list here; a copy is a fork. If the catalog needs a
new release or a new mirror, change it there.

## House style

Comments explain *why*, in the same language as the surrounding code. English
commit messages describing **what changed**.

## What is deliberately not done

- **Windows raw-device writing.** `\\.\PhysicalDriveN` needs an exclusive
  handle and administrator rights. The app says so instead of pretending.
  Do not ship a Windows build that claims to write.
- **No built-in downloader.** The picker opens the download in the browser.
  Resuming, mirror failover and streaming-to-disk are a mature product's job.
