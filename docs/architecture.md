# Architecture

## Data flow

```mermaid
flowchart LR
  Car[Topolino / Ami CAN] --> BM[vLinker BM+]
  BM -->|BLE passive CAN| Android[Android Gateway]
  BM -->|BLE passive CAN| Mac[Mac CAN Monitor]
  Android --> Gauge[Landscape gauge]
  Android -->|opt-in GPS| Routes[Local route history]
  Android -->|optional HTTPS relay| Worker[Cloudflare Worker + D1]
  Worker --> iOS[iOS app, widget and Watch]
```

Android and Mac listen to BM+ passively. Android decodes frames, presents a gauge and optionally records routes. The relay forwards live data and the latest BM+ sample to iOS. Route snapshots sync through the same authenticated relay.

ESP32 + MCP2515 firmware lives in the separate TopolinoInfoDisplay repository.

## Signal confidence

Android and Mac receive CAN frames from vLinker BM+. The CAN decoder interprets known IDs such as `0x580`, `0x581`, `0x582`, `0x593`, `0x594`, `0x713`, and `0x714`. Some bit positions have conflicting community references; those fields stay labeled as candidates until confirmed against a live frame and vehicle display. Unknown frames remain available as raw data.

The firmware listens at 500 kbit/s and does not send CAN commands. The CAN hardware and vehicle connection require the correct board wiring and common ground. Firmware compilation verifies the source builds; it does not verify physical wiring, CAN reception, radio range, or a decoded signal's meaning.

## Source ownership

- `AndroidGateway/app`: Android input selection, BLE foreground service, USB-OTG serial, CAN decoding, display and local capture.
- `AndroidGateway/relay`: optional Cloudflare Worker, D1 schema/migrations and tests.
- `MacApp` and `Sources`: Mac USB serial monitor and Swift CAN parsing helpers.
- `MyCitroenPort`: iOS, widget and watch application; vehicle data arrives through the Android relay.
- `docs/BEGINNER_GUIDE.md`: physical pin map and first-run instructions.
- ESP32 firmware is maintained in the separate `servicemensch/TopolinoInfoDisplay` repository.
