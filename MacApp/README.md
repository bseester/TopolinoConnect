# Topolino Güç Dengesi BM

Run `zsh build_mac_app.sh` from the project root to build the macOS app. Select **BM+ ile pasif izle**, confirm the vehicle is parked, choose a receive mode, then select the adapter.

The monitor shares the BM+ connection, CAN decoder and session calculations with iOS. **Tüm CAN** includes VIN, gear and range when the vehicle broadcasts them. **Hız + güç** focuses on frames `0x580` and `0x581`. Raw frames are saved locally as JSONL.
