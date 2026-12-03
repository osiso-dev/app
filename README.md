# osiso — the desktop flasher

**Write a system image to a USB stick.** Pick an image, pick a drive, flash it.

This repository holds **two applications**:

| Directory | Stack | Target | README |
| --- | --- | --- | --- |
| [`swift/`](swift/) | SwiftUI, native | **macOS** | [swift/README.md](swift/README.md) |
| [`tauri/`](tauri/) | Tauri v2 (static frontend + Rust core) | **Windows, Linux** | [tauri/README.md](tauri/README.md) |

They are the same product with the same behaviour — the disk core is a shared
contract, not two implementations that happen to look alike. See
[`AGENTS.md`](AGENTS.md) for the contract.

> The Slint (Rust + Slint) edition that used to live here is retired. Its
> code is preserved at the tag **`slint-v0.1.0`**.

## The image catalog

The release list comes from [`x-cmd/osiso`](https://github.com/x-cmd/osiso) —
the same source the `x osiso` command and <https://x-cmd.com/osiso/> read.
**This repository stores no catalog of its own.**

Download URLs are computed locally from the source's `base` (arch-specific
`bases`, `%{release}` expanded) plus the file's own `path` — the catalog
itself once shipped the first file's URL for every file in a release.

## Safety

Flashing erases a drive. The macOS edition's
[swift/README.md](swift/README.md) documents every guard — which drives are
never offered, which are refused and where, the confirmation before a
destructive write, and the read-back verification that is the only evidence a
write actually happened.

## Building

Each directory is a self-contained project:

```sh
cd swift && swift build -c release      # macOS
cd tauri && npm install && npm run build # Windows / Linux
```

## The other repositories

| Repository | What |
| --- | --- |
| [`x-cmd/osiso`](https://github.com/x-cmd/osiso) | **The catalog** — releases, images, mirrors. The one source of truth. |
| [`osiso-dev/osiso`](https://github.com/osiso-dev/osiso) | **The site** — the article library and the catalogue page. |
| [`osiso-dev/mneme`](https://github.com/osiso-dev/mneme) | **Headquarters** (private) — the design, the decisions, the open questions. |

## Licence

MIT. The release images are not in this repository; each distribution and its
trademarks belong to their respective owners.
