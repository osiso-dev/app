# AGENTS.md — osiso app

The desktop flasher. **Two applications live in this repository:**

| Directory | What | Target |
| --- | --- | --- |
| [`swift/`](swift/) | SwiftUI, native | macOS |
| [`tauri/`](tauri/) | Tauri v2 (static frontend + Rust core) | Windows, Linux |

Each directory is a self-contained project with its own build, tests and
README. The cross-repo map lives in the private headquarters:
[`osiso-dev/mneme`](https://github.com/osiso-dev/mneme).

> The Slint (Rust + Slint) edition that used to live here is retired. Its
> code is preserved at the tag **`slint-v0.1.0`**.

## The contract — this is what must not change

The interface may be rewritten. **The disk core may not.** Both editions have
to behave identically:

| Behaviour | The rule |
| --- | --- |
| Which drives are offered | Internal disks are not offered. A disk mounted as the system disk is marked and refused. |
| What gets written | The **raw block device**, never a partition. `/dev/disk2`, `\\.\PhysicalDriveN`. |
| Write semantics | Chunked writes, then flush, then `sync`. The write is not "done" until `sync` returns. |
| Verification | Read back **the whole written region** and compare it with the image. The byte count must match too. |
| Failure | Never report success for a write that did not happen. |

### Why the whole region, and not the head

The head-only check was inherited from the archived Slint edition. It is not
enough, and the contract's own last row says why: a **truncated** write (cable
pulled, disk dying mid-write) leaves a perfectly correct head — the head check
passes and the half-written disk is reported as a success. Reading back the
whole written region is the only check that catches truncation and mid-image
corruption.

> **The Tauri edition has not caught up yet.** `tauri/src-tauri/src/flasher.rs`
> still verifies the head only. Bring it to the same rule before calling the
> two editions identical again. Tracked in `osiso-dev/mneme` issue #2.

## Rules that matter

1. **Never write a system disk.** The model layer marks it and refuses it —
   not just the UI. A wrong selection erases whatever was on that disk.
2. **Never write a partition.** `/dev/disk2s1` is wrong; `/dev/disk2` is right.
3. **The catalog is not ours.** The release list comes from
   [`x-cmd/osiso`](https://github.com/x-cmd/osiso). Do not add a local copy of
   the release list — a copy is a fork.
4. **Do not trust the catalog's `urls`.** Compute the download URL from the
   source's `base` (arch-specific `bases`, `%{release}` expanded) plus the
   file's own `path`. The catalog once shipped the first file's URL for every
   file in a release; deriving it locally means a bad catalog cannot make the
   app download the wrong file.
5. **Check the size before downloading.** The catalog knows the size and the
   device's exact byte count is known — if the image does not fit, do not
   download it. Wasting gigabytes is worse than an error message.
6. **Verify before flashing.** A wrong checksum means a corrupt image; refuse
   to flash it.
7. **The app needs no permissions.** No screen recording, no accessibility, no
   microphone. The MCP server only starts with `--mcp`, and it drives the
   model, not the screen.
   * **Writing a raw device is the exception** — it needs root/admin. The Swift
     edition asks the system for it (`osascript … with administrator
     privileges`) and runs the write in a privileged helper that **re-checks
     the target itself**. The Tauri edition has no such mechanism yet.

## Layout

```
swift/                 macOS app — SwiftUI
  Sources/osiso/
    main.swift         entry: normal / --mcp / --snapshot / --page / --write-helper
    Support/           L.swift (all UI strings), Fmt.swift, Safety.swift
    Model/             Catalog, ImageCache, Downloader, DownloadCenter,
                       Disk, DiskArbitration, WriteHelper, FlasherModel, Settings
    Views/             Home, Library, LocalImage, History, Device, Check, Flash
    MCP.swift          the stdio MCP server
  Tests/               unit tests + XCUITest
tauri/                 Windows/Linux app — Tauri v2
  src-tauri/src/       the Rust core (disk enumeration, the write path)
  dist/                the frontend
```

## Before you change the write path

The disk write is the part that can destroy someone's data. Read
[`swift/README.md`](swift/README.md) — its **防呆策略 / Safety strategy**
section explains every guard and why each one exists.

## The decisions

Recorded in [`osiso-dev/mneme`](https://github.com/osiso-dev/mneme) — the
private headquarters. The story directory there explains *why*, not just what.
