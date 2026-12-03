# Contributing to osiso

A small desktop flasher: pick a system image, pick a drive, write it.

Two applications live in this repository — `swift/` (macOS) and `tauri/`
(Windows, Linux). They are separate projects with separate toolchains; they
share **one behaviour**, the disk-write contract.

## Before you change the write path

The disk write is the part that can destroy someone's data. If you touch the
enumeration or the write path in either edition, these must still hold:

- **Only whole disks.** `/dev/sdb`, `/dev/disk2`, `\\.\PhysicalDriveN`. Never a
  partition.
- **The system disk is never a target** — refused in the **model layer**, not
  just greyed out in the UI.
- **The target is checked again right before the write**, after any privilege
  escalation. The UI's decision was "a moment ago"; the write path's decision
  is "now".
- **The whole written region is read back and compared.** Checking the head
  only would report a half-written disk as a success.
- **The byte count is checked too.** A write that stopped early is not a
  success.
- **A write that was not verified is never reported as "success".**

[`swift/README.md`](swift/README.md) documents every guard in the macOS
edition and why each one exists.

## The macOS edition (`swift/`)

```sh
swift build -c release          # build
swift build                     # debug
./.build/release/osiso          # run
./scripts/package.sh            # .app → tar.xz into pack/
./scripts/shot.sh library /tmp/lib.png   # real window screenshot
python3 scripts/mcp_test.py openbsd 4   # end-to-end through the built-in MCP
```

Tests:

```sh
xcodebuild test -project osiso.xcodeproj -scheme osiso \
  -destination 'platform=macOS' -only-testing:osisoTests
xcodebuild test -project osiso.xcodeproj -scheme osiso \
  -destination 'platform=macOS' -only-testing:osisoUITests
```

> XCUITest needs an administrator password on macOS 27 — the system asks once
> to enable UI automation. Unit tests do not.

Copy changes go through `scripts/l10n.py`; the String Catalog is the single
source of the interface text.

## The Windows/Linux edition (`tauri/`)

```sh
npm install
npm run tauri build
```

Tests:

```sh
cd src-tauri && cargo test
node scripts/preview.mjs         # headless UI assertions
```

## The catalog is not ours

The release list comes from [`x-cmd/osiso`](https://github.com/x-cmd/osiso).
Do not add a local copy — a copy is a fork. Download URLs are computed from
the source's `base` plus the file's own `path`, never copied from the
catalog's `urls`.

## Where the decisions are

[`osiso-dev/mneme`](https://github.com/osiso-dev/mneme) — the private
headquarters. Its `story/` directory records *why*, not just what.
