# osiso (Slint edition) — archived

> **This edition is retired.** The project moved to a native macOS app in
> Swift ([`osiso-dev/app-swift`](https://github.com/osiso-dev/app-swift)) and
> a Tauri app for Windows and Linux
> ([`osiso-dev/app-tauri`](https://github.com/osiso-dev/app-tauri)).
>
> **The code stays here** — it is the reference for the disk-write contract
> (whole disks only, never the system disk, `sync` before unplug, read back and
> compare), and the Rust/Slint build stays the fallback if the Tauri app ever
> turns out not to work on some Linux distribution.
>
> Do not start new work here. The decisions are recorded in
> [`osiso-dev/mneme`](https://github.com/osiso-dev/mneme).

# osiso

**Write a system image to a USB stick.** A small desktop flasher — three steps:
pick an image, pick a drive, flash it.

Built with Rust and Slint. Runs on macOS, Windows and Linux.

> **First version.** The writing is real; a few things are deliberately not
> done yet — see [What is not done yet](#what-is-not-done-yet).

## Build

```sh
cargo build --release
./target/release/osiso
```

The release profile is tuned for size: `opt-level = "z"`, LTO, one codegen
unit, `panic = "abort"`, symbols stripped.

## How it works

| Step | What happens |
| --- | --- |
| **1. Pick an image** | A native file dialog (Finder / Explorer / GTK). |
| **2. Pick a drive** | Enumerated from the platform: `diskutil` on macOS, `lsblk` on Linux, `Get-Disk` on Windows. Internal disks are not offered; a disk mounted as the system disk is marked and refused. |
| **3. Flash** | The image is written to the **raw block device**, in 8 MiB chunks, then flushed and `sync`ed. The first megabyte is read back and compared. |

### The rules this program follows

These are the contract, and they are not negotiable:

- **Only whole disks.** `/dev/sdb`, `/dev/disk2`, `\\.\PhysicalDrive2` — never
  a partition (`/dev/sdb1`).
- **The system disk is never a target.** Writing to it would destroy a running
  system.
- **`sync` before you unplug.** The program waits for the write and the flush
  to complete. "Safely eject" is not the same as "the write finished".
- **Read back and compare.** A flash that reports success but did not write is
  worse than an error.

## The image catalog

The app reads the release list from
[`x-cmd/osiso`](https://github.com/x-cmd/osiso) — the same catalog the `x osiso`
command line and the site at <https://x-cmd.com/osiso/> use. It is the single
source of truth; this app keeps no list of its own.

The picker opens the download in your browser. **There is no built-in
downloader** — resuming, mirror failover and streaming-to-disk are a mature
product's job, and getting them half-right is worse than not having them.

Downloads default to the **China-region mirror** when the catalog has one.

## What is not done yet

- **Windows raw-device writing.** `\\.\PhysicalDriveN` needs an exclusive
  handle and administrator rights; the app says so instead of pretending.
  Use balenaEtcher or Rufus on Windows for now.
- **No built-in downloader**, on purpose — see above.
- **No full post-write verification.** The first megabyte is checked, not the
  whole image; verifying everything means reading several gigabytes back.

## The plan: Slint first, then Swift on macOS

> **Done — and Slint lost.** The macOS app was rebuilt in Swift + SwiftUI for a
> native feel and a 1 MB-class binary, and the Slint edition was retired in
> favour of it plus the Tauri edition for Windows and Linux. The **disk core is
> the contract, not the interface** — the other editions must behave
> identically: same drive selection, same write semantics, same verification.

The reasoning is recorded in the private headquarters
([osiso-dev/mneme](https://github.com/osiso-dev/mneme)).

## Layout

```
ui/appwindow.slint     the interface
src/main.rs            wiring: dialogs, device list, the flash thread
src/disk.rs            drive enumeration per platform
src/flasher.rs         the write, the flush, the read-back
src/catalog.rs         reads the catalog from x-cmd/osiso
build.rs               compiles the .slint
```

## License

MIT — see [LICENSE](LICENSE).

The distribution images are not included here. Each distribution keeps its own
license and trademark; see the catalog for where to get them and what their
checksums are.
