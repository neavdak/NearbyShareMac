<p align="center">
  <img src="Assets/banner.svg" alt="NearbyShareMac Banner" width="100%">
</p>

<h1 align="center">NearbyShareMac</h1>

<p align="center">
  <strong>Bidirectional Google &amp; Samsung Quick Share (Nearby Share) + Instant QR Wi-Fi Bridge for macOS.</strong><br>
  Native SwiftUI · UKEY2 End-to-End Encrypted · Zero Dependencies · No Phone App Required
</p>

<p align="center">
  <a href="https://github.com/neavdak/NearbyShareMac/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/neavdak/NearbyShareMac/ci.yml?branch=main&label=macOS%20CI&style=for-the-badge" alt="macOS CI"></a>
  <a href="https://github.com/neavdak/NearbyShareMac/releases/latest"><img src="https://img.shields.io/github/v/release/neavdak/NearbyShareMac?style=for-the-badge&color=3B82F6" alt="Latest Release"></a>
  <img src="https://img.shields.io/badge/macOS-13.0%2B-111827?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 13.0+">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?style=for-the-badge&logo=swift&logoColor=white" alt="Swift 5.9">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/neavdak/NearbyShareMac?style=for-the-badge&color=10B981" alt="MIT License"></a>
</p>

---

## Why NearbyShareMac?

Apple gave macOS **AirDrop**—and left Android, Samsung Galaxy, Windows, ChromeOS, and everything else out.

**NearbyShareMac** brings **both directions** of Google / Samsung Quick Share natively to macOS, **plus** an embedded **Instant QR Wi-Fi Bridge** so literally *any* device with a camera and browser works immediately, even without touching visibility toggles.

| Feature | **NearbyShareMac** | Phone-only Quick Share | Cloud / Chat Apps | USB Cable / MTP |
| --- | :---: | :---: | :---: | :---: |
| **Mac ⇄ Android / Samsung (Native)** | ✅ **Bidirectional** | ❌ Android/Win only | ⚠️ Re-compressed | ⚠️ Mac needs extra drivers |
| **Samsung One UI 7+ Compact `0x32` Discovery** | ✅ **Supported** | ✅ | N/A | N/A |
| **PIN-Verified UKEY2 P-256 Encryption** | ✅ **Built-in** | ✅ | ⚠️ Varies | N/A |
| **Send Folders (Auto-Zipped)** | ✅ **1-Click / Drop** | ⚠️ Device-dependent | ❌ | ✅ Manual |
| **Instant QR Bridge (Any Phone / iOS / Linux)** | ✅ **Zero App Needed** | ❌ | ❌ | ❌ |
| **No Internet / Offline Hotspot & USB Mode** | ✅ **Full LAN Speed** | ⚠️ Wi-Fi Direct / LAN | ❌ Needs Internet | ✅ |
| **Live QR IP Refresh on Network Switch** | ✅ **`NWPathMonitor`** | N/A | N/A | N/A |
| **Zero Third-Party Dependencies** | ✅ **100% Pure Swift** | ❌ | ❌ | ❌ |

---

## Install in 10 Seconds

### Option 1: Download Prebuilt `.app` (Recommended)

1. Download **`NearbyShareMac-v1.1.0-macOS.zip`** from [**GitHub Releases**](https://github.com/neavdak/NearbyShareMac/releases/latest).
2. Unzip and drag **`NearbyShareMac.app`** into `/Applications`.
3. Because the release build is ad-hoc signed (not Apple-notarized), clear macOS Gatekeeper quarantine once:
   ```bash
   xattr -cr /Applications/NearbyShareMac.app
   open /Applications/NearbyShareMac.app
   ```

### Option 2: Build from Source

Requires macOS 13.0+ and Xcode 15+ (Swift 5.9+):

```bash
git clone https://github.com/neavdak/NearbyShareMac.git
cd NearbyShareMac
bash ./Scripts/build_app.sh
open dist/NearbyShareMac.app
```

---

## Supported Devices & Modes

### 1. Native Quick Share (`_FC9F5ED42C8A._tcp.` + BLE `0xFE2C`)
- **Samsung Galaxy (One UI 6, 7 & newer)**: Tested with Samsung compact `0x32` endpoints, One UI connection response framing, and safe-disconnect drain handling.
- **Google Pixel & Stock Android**: Works natively with Google Quick Share / Nearby Share (Files by Google & system Quick Share sheet).
- **Android OEMs (OnePlus, Xiaomi, Nothing, Motorola, Sony, etc.)**: Any Android device running Google Play Services Quick Share.
- **Windows Quick Share & ChromeOS**: Native LAN discovery and UKEY2 encrypted file/text transfers.

> **Mac → Phone Tip:** Pull down Quick Settings on your phone and set Quick Share visibility to **"Everyone"** (or **"Everyone for 10 minutes"** on Samsung) while keeping the screen unlocked so the receiver advertises openly on mDNS.

### 2. Instant QR Wi-Fi Bridge (Universal Fallback)
Don't want to toggle phone settings, or sending to an **iPhone, iPad, Steam Deck, or Linux laptop**?
1. Switch to the **Instant QR Bridge** tab.
2. Scan the QR code with any phone camera (auto-refreshes if your Mac switches Wi-Fi or Hotspot via `NWPathMonitor`).
3. Download staged Mac files/folders/text directly in the mobile browser—or upload files from your phone straight into your Mac's `~/Downloads` folder (configurable).

### 3. Offline Mode (No Router / No Internet Needed)
Quick Share over mDNS and the Instant QR Bridge work over **any shared local IP link**, with zero internet traffic:
- **Phone Mobile Hotspot → Mac connects to phone Wi-Fi** (zero router required!)
- **Mac Internet Sharing hotspot → Phone connects to Mac Wi-Fi**
- **USB Tethering / USB-C Ethernet** between Android/Windows and Mac

---

## How the Native Protocol Works

NearbyShareMac implements the full **Nearby Connections Offline v1 + UKEY2 + Quick Share v1** stack from scratch in pure Swift without binary blobs or external protobuf dependencies:

```mermaid
sequenceDiagram
    autonumber
    participant Mac as NearbyShareMac (macOS)
    participant Phone as Android / Samsung / Windows

    Note over Mac,Phone: Discovery via Bonjour (_FC9F5ED42C8A._tcp.) + BLE 0xFE2C Wake Pulse
    Mac->>Phone: ConnectionRequest (mediums, keepAlive)
    Phone-->>Mac: UKEY2 ClientInit (P-256 ECDH Public Key)
    Mac->>Phone: UKEY2 ServerInit (P-256 Public Key + Selected Cipher)
    Phone-->>Mac: UKEY2 ClientFinished
    Note over Mac,Phone: Derive shared 4-digit PIN + AES-256-CBC / HMAC-SHA256 D2D keys

    Mac->>Phone: OfflineConnectionResponse (ACCEPT, OsInfo, safeToDisconnectVersion)
    Phone-->>Mac: OfflineConnectionResponse (ACCEPT)
    Mac->>Phone: PairedKeyEncryption (72-byte stub)
    Phone-->>Mac: PairedKeyEncryption + PairedKeyResult

    Mac->>Phone: Sharing Introduction (files / text metadata)
    Note over Phone: User taps Accept (matches 4-digit PIN)
    Phone-->>Mac: ConnectionResponse (ACCEPT)

    loop Chunked Encrypted Stream
        Mac->>Phone: PayloadHeader + PayloadChunk frames (E2EE)
    end

    Mac->>Phone: DisconnectionFrame (safe-disconnect drain)
    Phone-->>Mac: DisconnectionFrame ACK
```

---

## Project Structure

```text
NearbyShareMac/
├── Assets/
│   └── banner.svg                         # Repository vector hero banner
├── Scripts/
│   └── build_app.sh                       # Compiles release binary, creates .icns & signs .app
├── Sources/
│   ├── NearbyShareCore/
│   │   ├── Base64URL.swift                # URL-safe base64 & TXT record helper
│   │   ├── EndpointInfo.swift             # Quick Share TLV & Samsung 0x32 endpoint parser
│   │   ├── InboundQuickShareSession.swift # Receiver state machine (Phone → Mac)
│   │   ├── NearbyProtos.swift             # Hand-rolled Quick Share & Nearby protobufs
│   │   ├── OutboundQuickShareSession.swift# Sender state machine (Mac → Phone)
│   │   ├── ProtobufCodec.swift            # Zero-dependency wire protobuf reader/writer
│   │   ├── QuickShareDiscoveryService.swift# mDNS/Bonjour + CoreBluetooth 0xFE2C wake beacon
│   │   ├── QuickShareFramingSocket.swift  # Serialized POSIX framing & D2D encryption bridge
│   │   ├── TransferCoordinator.swift      # Central state, NWPathMonitor & history
│   │   ├── Ukey2Crypto.swift              # P-256 ECDH, HKDF-SHA256 & AES-CBC + HMAC
│   │   └── WiFiBridgeServer.swift         # Embedded HTTP server for Instant QR Bridge
│   └── NearbyShareMac/
│       ├── MainView.swift                 # Native SwiftUI workspace window
│       ├── MenuBarView.swift              # macOS menu bar quick controls & toggle
│       ├── NearbyShareMacApp.swift        # App lifecycle & UNUserNotificationCenter alerts
│       └── QRCodeGenerator.swift          # Native CoreImage QR renderer
└── Tests/
    └── NearbyShareCoreTests/
        └── NearbyShareCoreTests.swift     # Unit + loopback E2EE transfer verification
```

---

## FAQ & Troubleshooting

<details>
<summary><strong>1. My Samsung/Android phone shows up as "Contacts Only" or drops Mac → Phone sends</strong></summary>

Open **Quick Settings → Quick Share → Who can share with you** on your phone and select **Everyone** (or **Everyone for 10 minutes**), while keeping the phone awake. Devices set to *Contacts* or *Your devices* reject unauthenticated peer handshakes at the connection stage.
</details>

<details>
<summary><strong>2. Both devices are on Wi-Fi, why isn't my phone appearing in discovery?</strong></summary>

Some public, guest, or enterprise Wi-Fi networks enable **AP/Client Isolation**, which blocks mDNS (`_FC9F5ED42C8A._tcp.`) multicast packets between clients. Switch to a home Wi-Fi network, connect your Mac to your phone's **Mobile Hotspot**, or use **Instant QR Bridge**.
</details>

<details>
<summary><strong>3. Do I need Bluetooth turned on on my Mac?</strong></summary>

Wi-Fi/LAN does the heavy lifting for discovery and high-speed file transfer, so Quick Share works even over Wi-Fi alone. Enabling Bluetooth lets NearbyShareMac broadcast the `0xFE2C` BLE wake pulse so nearby phones wake up and respond faster.
</details>

<details>
<summary><strong>4. Why does macOS say NearbyShareMac is damaged or from an unidentified developer?</strong></summary>

GitHub Releases are ad-hoc signed without a paid Apple Developer notarization ticket. Run `xattr -cr /Applications/NearbyShareMac.app` once in Terminal, then open the app normally.
</details>

---

## Contributing & License

Pull requests, issue reports, and device compatibility logs (especially Samsung One UI, Pixel, Xiaomi, Windows Quick Share, and macOS Sequoia/Sonoma edge cases) are warmly welcome! See [CONTRIBUTING.md](CONTRIBUTING.md) for local build instructions.

Released under the [MIT License](LICENSE) — © 2026 [neavdak](https://github.com/neavdak).
