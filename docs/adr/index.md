# Architecture Decision Records

| ADR | Status | Date | Decision |
| --- | --- | --- | --- |
| [0001](0001-universal-swiftui-app-over-single-server-wrapper.md) | accepted | 2026-12-06 | Ship an own native SwiftUI app (modeled after SWTOR on Mac) that works universally across SWG servers |
| [0002](0002-d9mt-and-mullion-graphics-drivers.md) | accepted | 2026-12-06 | Support both d9mt (Direct3D 9) and Mullion (Direct3D 12) direct-to-Metal graphics drivers |
| [0003](0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md) | accepted | 2026-12-06 | Launch on x86_64 Wine under Rosetta for macOS 26+, then add arm64 Wine with FEX from macOS 27+ |
| [0004](0004-server-instance-model-and-on-disk-layout.md) | accepted | 2026-12-07 | Isolate one Wine prefix per server instance with an engine-agnostic layout, versioned JSON metadata, and Link Existing Folder |

Use [0000-template.md](0000-template.md) for new ADRs. This table is the status source of truth.
