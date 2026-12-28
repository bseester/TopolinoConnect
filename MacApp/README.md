# Topolino Güç Dengesi BM

Run `zsh build_mac_app.sh` from the project root to build the macOS app. Select **BM+ ile pasif izle** and connect to the vLinker BM+ BLE adapter. The monitor reads CAN passively and shows live frames, decoded values and power balance.

**Tüm CAN** shows decoded and raw frames, VIN, gear and range when broadcast. **Hız + güç** focuses on frames `0x580` and `0x581`. Raw frames are saved locally as JSONL. Unknown signal meanings remain unconfirmed until supported by evidence.
