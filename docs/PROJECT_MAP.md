# Project map

## Repository contents

This repository contains the Android Gateway, Mac CAN monitor, iOS/watch app, optional relay, Swift CAN helpers and project documentation. The separate `futboldata` repository in the parent folder is unrelated and must not be added here. ESP firmware remains maintained separately in the TopolinoInfoDisplay firmware repository.

## Data path

```text
Vehicle CAN → vLinker BM+ BLE
  ├─ Android Gateway → gauge, CAN decode, optional GPS route recording
  │                    └─ optional HTTPS relay → iOS app, widget and Watch
  └─ Mac CAN Monitor → live BM+ frames and power balance

ESP32 + MCP2515 firmware is maintained in the separate TopolinoInfoDisplay repository.
```

Android and Mac monitor BM+ passively. The Android relay keeps the latest sample available to iOS when live telemetry stops. Android records opted-in routes and synchronizes route snapshots with iOS through the relay.

## Component ownership

| Path | Responsibility |
|---|---|
| `AndroidGateway/app/src/main` | Android UI, BM+ BLE service, CAN decoder, gauge, route history and capture |
| `AndroidGateway/app/src/test` | Decoder, BM+ and route tests |
| `AndroidGateway/relay/cloudflare` | Worker, D1 schema/migrations and worker tests |
| `Sources/AmiCANDecoder.swift` | Swift CAN frame interpretation helpers |
| `Sources/MCP2515SerialMonitor.swift` | Mac serial port and CAN frame stream |
| `MacApp` | Mac monitor UI |
| `MyCitroenPort` | iOS, watch and widget application; Android relay client |
| `docs/BEGINNER_GUIDE.md` | Pin wiring and first-use instructions |

## Change guide

- CAN signal interpretation belongs in Android `TopolinoCanDecoder.kt` and Swift `AmiCANDecoder.swift`. Update matching fixtures when the evidence supports a change.
- BM+ BLE lifecycle belongs in `BmCanConnection.kt` and `BMLiveMonitor.swift`.
- Android BM+ BLE connection lifecycle belongs in `GatewayService.kt` and `BmCanConnection.kt`.
- iOS relay compatibility spans `AndroidRelayClient.kt`, the Worker and `MyCitroenPort/Sources/AndroidGatewayClient.swift`.
- Keep decoding math out of UI views. Keep unknown values null/raw and retain candidate labels for uncertain CAN fields.

## Generated and private files

Build folders, local signing data, device identifiers, credentials, raw vehicle captures and GPS trip logs must not enter Git. See `.gitignore` and `RELEASE_CHECKLIST.md` before publishing.
