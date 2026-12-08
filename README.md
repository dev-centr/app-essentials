# app-essentials

Reusable Software Product Essentials core across DevCentr, HCI-Nerdz, Desktop-Tooling, and FoodTruckNerdz applications:

- **Auto-update**: canonical `latest.json` (`devcentr.update-feed/v1`) + legacy object feed + GitHub Releases + `SHA256SUMS.txt` fallback, SHA-256 verification before launch, install-channel detection (`direct`, `winget`, `msstore`, `homebrew`, `package_manager`, `scoop`, `cargo`, `npm`, `dev`), enterprise `<APP>_UPDATE_POLICY` controls, quiet quit-first installer handoff (`CREATE_NO_WINDOW`), and seamless daemon handoff helpers.
- **Rotating diagnostics logging**: per-app rotating log files with startup version/build/channel banner, dynamic verbose toggle, and in-memory recent error/warning breadcrumbs.
- **Redacted debug info & support dumps**: structured environment/path/runtime/daemon-health summary, strict secret redaction, one-click clipboard copy, redacted debug dump file export, and log file/folder external openers.

UI bindings live in [`dlang-supplemental/dui`](https://github.com/dlang-supplemental/dui) (`dui.updates_diagnostics`) and [`dev-centr/configui-binders`](https://github.com/dev-centr/configui-binders) (`@dev-centr/configui-web`, `configui-dui`, `configui-dlangui`, `ConfigUi.Avalonia`), while Flutter, .NET WPF, Go `walk`, and PyQt5 ship companion panels directly in this repository.

## Packages

| Ecosystem | Package | Path |
| --- | --- | --- |
| D (DUB) | `app-essentials` | [`dub.sdl`](dub.sdl), [`packages/d-core`](packages/d-core) |
| Rust (Cargo) | `app-essentials` (optional `tauri` feature) | [`Cargo.toml`](Cargo.toml), [`packages/rust-core`](packages/rust-core) |
| TypeScript / Node / Electron | `@devcentr/app-essentials` | [`package.json`](package.json), [`packages/ts-core`](packages/ts-core) |
| Flutter / Dart | `app_essentials` | [`packages/flutter`](packages/flutter) |
| .NET 9 (Core + WPF) | `DevCentr.AppEssentials.Core`, `DevCentr.AppEssentials.Wpf` | [`packages/dotnet`](packages/dotnet) |
| Go | `github.com/dev-centr/app-essentials/packages/go/appessentials` | [`go.mod`](go.mod), [`packages/go/appessentials`](packages/go/appessentials) |
| Python | `devcentr-app-essentials` | [`packages/python`](packages/python) |

## Standardized Settings Layout

All GUI applications render a dedicated **Updates & Diagnostics** Settings section (or Settings tab) with three uniform cards:

1. **Version & Updates**: current version (`vX.Y.Z`), build ID / target triplet, install channel badge, update status message, **Check for updates** button, **Install update & restart** (or native upgrade instructions / Store link for externally managed channels), and automatic check toggle.
2. **Debug Information**: redacted runtime/OS/arch/paths/daemon-health summary, **Copy debug info** clipboard action, and **Export debug dump…** action.
3. **Application Logs**: active log file path + logs directory path, clickable **Open log file** and **Open logs folder** links/actions, and **Debug logging (verbose)** toggle.

## Canonical Update Feed (`schema/latest.v1.schema.json`)

Release pipelines generate `latest.json` and `SHA256SUMS.txt` using [`scripts/emit-update-feed.ps1`](scripts/emit-update-feed.ps1) or [`scripts/emit-update-feed.mjs`](scripts/emit-update-feed.mjs):

```json
{
  "schema": "devcentr.update-feed/v1",
  "app": "example-app",
  "channel": "stable",
  "version": "0.1.0",
  "buildId": "0.1.0+abc1234",
  "publishedAt": "2026-12-07T00:00:00Z",
  "releaseNotesUrl": "https://github.com/dev-centr/example-app/releases/tag/v0.1.0",
  "artifacts": [
    {
      "os": "windows",
      "arch": "x64",
      "kind": "nsis",
      "name": "Example-0.1.0-windows-x64-setup.exe",
      "url": "https://github.com/dev-centr/example-app/releases/download/v0.1.0/Example-0.1.0-windows-x64-setup.exe",
      "sha256": "..."
    }
  ]
}
```
