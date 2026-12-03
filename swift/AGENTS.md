# AGENTS.md — osiso app (Swift edition)

The macOS app: pick a system image, pick a drive, write it. SwiftUI over
Darwin's raw block devices.

The cross-repo map lives in the private headquarters:
[osiso-dev/mneme](https://github.com/osiso-dev/mneme).

## The contract — this is what must not change

The interface may be rewritten. **The disk core may not.** The Tauri edition
has to behave identically:

| Behaviour | The rule |
| --- | --- |
| Which drives are offered | Internal disks are not offered. A disk mounted as the system disk is marked and refused. |
| What gets written | The **raw block device**, never a partition. `/dev/disk2`, `\\.\PhysicalDriveN`. |
| Write semantics | Chunked writes, then flush, then `sync`. The write is not "done" until `sync` returns. |
| Verification | Read back **the whole written region** and compare it with the image. The byte count must match too. |
| Failure | Never report success for a write that did not happen. |

### Why the whole region, and not the head

The head-only check was inherited from the archived Slint edition. It is not
enough, and the contract's own last row says why: a **truncated** write
(cable pulled, disk dying mid-write) leaves a perfectly correct head — the
head check passes and the half-written disk is reported as a success. Reading
back the whole written region is the only check that catches truncation and
mid-image corruption.

> **The rule changed; the other editions have not caught up yet.**
> `osiso-dev/app-tauri` still verifies the head only. Bring it to the same
> rule before calling the three editions identical again. The archived
> `osiso-dev/app` is a reference implementation — update it only for tidiness.

### Two more rules the Swift edition added

- **Re-check the target after elevation.** The UI decides *before* asking for
  the admin password; the privileged helper checks again *after* it has them
  (is this still the system disk? still a whole disk?). The disk may have been
  swapped in between.
- **A write that was not verified is never reported as "success".** If
  verification was turned off, the result says "written, not verified" — it
  does not claim success. The device read-back is the only evidence there is.

## Rules that matter

1. **Never write a system disk.** `Model/Disk.swift` marks it;
   `Model/FlasherModel.swift` refuses it. A wrong selection erases whatever
   was on that disk.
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

## Layout

```
Sources/osiso/
  main.swift             entry: normal / --mcp / --snapshot / --page
  OsiSoApp.swift         app shell, the rail, offscreen rendering
  Support/               L.swift (all UI strings), Fmt.swift (formatting)
  Model/                 Catalog, ImageCache, Downloader, DownloadCenter,
                         Disk, FlasherModel, Settings
  Views/                 Home, Library, LocalImage, History, Device, Check, Flash
  MCP.swift              the stdio MCP server
```

`FlasherModel` is the single source of truth: the UI calls its methods and the
MCP tools call the same methods. Add behaviour there, not in a view.

## Commands

```sh
swift build -c release
./.build/release/osiso                    # the app
./.build/release/osiso --mcp              # MCP server on stdio, no window
./.build/release/osiso --page library     # open straight to a page
./.build/release/osiso --demo             # demo data, for screenshots

./scripts/package.sh                      # .app → tar.xz into pack/
./scripts/shot.sh library /tmp/lib.png    # real window screenshot
./scripts/mcp_test.py openbsd 4           # end to end: search → download → checksum
```

## Notes that will bite you

- `ImageRenderer` does not draw `ScrollView` contents, and AppKit-backed
  controls (text field, picker, toggle, menu) come out as yellow placeholders.
  Use `scripts/shot.sh` to check the interface, not `--snapshot`.
- The model is `@MainActor`. The download engine is not — it must stay off
  the main actor, or four segments become four serialised segments.
- `URLSession.AsyncBytes` yields one byte at a time. Accumulate into `[UInt8]`,
  not `Data` — `Data.append(byte)` costs enough to halve the speed on a slow
  link.
- Build output must never land in a directory that gets embedded or committed.
  `pack/` and `dist/` are git-ignored for that reason.
