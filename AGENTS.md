# AGENTS.md — osiso app

A small desktop flasher: pick a system image, pick a drive, write it. Rust and
Slint for now; a native Swift build for macOS later.

The cross-repo map lives in the private headquarters:
[osiso-dev/mneme](https://github.com/osiso-dev/mneme).

## The contract — this is what must not change

The interface may be rewritten. **The disk core may not.** The Swift version
that replaces the macOS build has to behave identically:

| Behaviour | The rule |
| --- | --- |
| Which drives are offered | Internal disks are not offered. A disk mounted as the system disk is marked and refused. |
| What gets written | The **raw block device**, never a partition. `/dev/sdb`, `/dev/disk2`, `\\.\PhysicalDriveN`. |
| Write semantics | Chunked writes, then flush, then `sync`. The write is not "done" until `sync` returns. |
| Verification | Read back the head of the device and compare it with the image. |
| Failure | Never report success for a write that did not happen. |

## Rules that matter

1. **Never write a system disk.** `disk.rs` marks it; `main.rs` refuses it.
   A wrong selection erases whatever was on that disk.
2. **Never write a partition.** `/dev/sdb1` is wrong; `/dev/sdb` is right.
3. **The catalog is not ours.** The release list comes from
   [`x-cmd/osiso`](https://github.com/x-cmd/osiso). Do not add a local copy of
   the release list — a copy is a fork.
4. **Cross-thread only `Weak`.** Slint components are not `Send`. Carry a
   `Weak<AppWindow>` into `invoke_from_event_loop` and `upgrade()` inside.
   Shared data crosses threads as `Arc<Mutex<_>>`, not `Rc<RefCell<_>>`.
5. **Slint has no `Math.round()` and no `\uXXXX` string escapes.** Compute the
   percentage in Rust and bind it as an `<int>`. Use literal characters.

## Commands

```sh
cargo build              # debug
cargo build --release    # size-optimised: opt-level="z", LTO, strip
cargo clippy -- -D warnings
```

## Layout

```
ui/appwindow.slint     the interface
src/main.rs            wiring: dialogs, device list, the flash thread
src/disk.rs            drive enumeration per platform (diskutil / lsblk / Get-Disk)
src/flasher.rs         the write, the flush, the read-back
src/catalog.rs         reads catalog.json from x-cmd/osiso
build.rs               compiles the .slint
```

## Platform notes

- **macOS** — `diskutil unmountDisk` before writing; the raw device is
  `/dev/diskN`. The Swift version will use `IOKit` + `DiskArbitration` for a
  real exclusive claim.
- **Linux** — the device node needs root. `lsblk` marks the disk mounted at
  `/` as the system disk.
- **Windows** — `\\.\PhysicalDriveN`, exclusive handle, administrator rights.
  **Not implemented yet**; the app says so rather than pretending. Do not ship
  a Windows build that claims to write.

## Conventions

- `README.md` (English) + `README.cn.md` (Chinese).
- `AGENTS.md` and `CONTRIBUTING.md` are single-file, English.
- Commit messages in English, describing **what changed**.
- Comments explain *why*, in the same language as the surrounding code.

## See also

- [CONTRIBUTING.md](CONTRIBUTING.md) — how to build, run and contribute.
- [SKILL.md](SKILL.md) — the agent recipe.
- [x-cmd/osiso](https://github.com/x-cmd/osiso) — the image catalog.
- <https://x-cmd.com/osiso/> — the site.
