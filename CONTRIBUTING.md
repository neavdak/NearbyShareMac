# Contributing to NearbyShareMac

Thanks for helping make **NearbyShareMac** better for Mac + Android, Samsung, Windows, ChromeOS, and iOS users!

## Prerequisites

- macOS 13.0+
- Xcode 15+ (Swift 5.9+)
- No third-party CocoaPods or SwiftPM package dependencies required

## Local Development

```bash
# Build all targets
swift build

# Run unit and loopback protocol tests
swift test

# Build, bundle, and ad-hoc sign dist/NearbyShareMac.app
bash ./Scripts/build_app.sh
open dist/NearbyShareMac.app
```

> **Note:** If `xcode-select` points to Command Line Tools instead of full Xcode, SwiftUI macros (`@State`) require:
> ```bash
> export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
> ```

## Architecture Overview

- `Sources/NearbyShareCore/ProtobufCodec.swift` & `NearbyProtos.swift` — Hand-rolled zero-dependency wire protobuf encoder/decoder (`OfflineFrame`, `SharingFrame`, `ConnectionResponse`, `PairedKeyEncryption`, `Disconnection`).
- `Sources/NearbyShareCore/Ukey2Crypto.swift` — UKEY2 (`P-256` ECDH + HKDF-SHA256) handshake & AES-256-CBC + HMAC-SHA256 encrypted D2D channel.
- `Sources/NearbyShareCore/EndpointInfo.swift` — Quick Share identity TLV codec, including Samsung compact `0x32` endpoints.
- `Sources/NearbyShareCore/QuickShareDiscoveryService.swift` — Bonjour `_FC9F5ED42C8A._tcp.` advertiser/browser with IP deduplication and BLE wake beacon (`0xFE2C`).
- `Sources/NearbyShareCore/InboundQuickShareSession.swift` & `OutboundQuickShareSession.swift` — Bidirectional transfer state machines.
- `Sources/NearbyShareCore/WiFiBridgeServer.swift` — Zero-dependency HTTP/multipart server powering the Instant QR Bridge.
- `Sources/NearbyShareCore/TransferCoordinator.swift` — Central `@MainActor` coordinator, `NWPathMonitor` QR refresh, and transfer history.
- `Sources/NearbyShareMac/` — Native SwiftUI app (`MainView.swift`, `MenuBarView.swift`).

## Submitting Changes

1. Fork the repository and create a topic branch (`git checkout -b feat/my-improvement`).
2. Keep changes focused and add/update tests in `Tests/NearbyShareCoreTests/` for protocol or crypto updates.
3. Run `swift test` and `bash ./Scripts/build_app.sh` before opening a Pull Request.
4. When reporting device-specific protocol issues (e.g., Samsung One UI, Pixel, Xiaomi, Windows Quick Share), please include OS/UI version and the transfer stage where it failed.
