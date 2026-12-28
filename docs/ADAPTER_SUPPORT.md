# CAN adapter compatibility

Topolino Connect separates the CAN decoder from the physical adapter. Adapter support requires a transport driver and a protocol profile that can deliver timestamped CAN frames. A CAN-capable product is not automatically compatible just because it exposes Bluetooth or USB.

## Compatibility today

| Adapter or transport | State | Notes |
|---|---|---|
| vLinker BM+ BLE | Supported on Android, iOS direct monitor, and Mac monitor | Current tested driver uses the BM ELM BLE service and passive monitor setup. |
| Generic ELM327 BLE | Not yet supported | BLE service UUIDs, characteristic layout, command framing and monitor behavior vary by vendor and firmware. |
| Bluetooth Classic ELM327 | Not yet supported | Requires an RFCOMM transport and an ELM327 protocol profile. |
| USB serial CAN adapter | Not currently a supported vehicle input in the BM-based Android app | Needs a serial transport, adapter-specific frame format and hardware validation. |
| SocketCAN / CANable / candleLight | Not yet supported | Needs a compatible host transport and framing driver. |
| ESP32 + MCP2515 | Firmware is maintained in the separate TopolinoInfoDisplay repository | This app repository does not flash or configure the vehicle-side firmware. |

## Driver boundary

A future adapter driver should expose a small common stream to the app:

- connection state and adapter identity
- timestamped standard or extended CAN frames, DLC and payload bytes
- transport errors and reconnect state
- start and stop of passive monitoring

The driver must not send ECU write, diagnostic clear, actuator or control commands. Adapter setup commands should be limited to documented actions needed to enable passive frame reception. The shared Topolino decoder consumes normalized CAN frames and remains independent from transport details.

## Adding a profile

1. Record the adapter model, firmware, transport and published protocol documentation.
2. Implement discovery and frame transport behind an adapter-specific driver.
3. Normalize received frames without changing identifier, DLC, payload or timestamp semantics.
4. Verify passive-only behavior and add captured, redacted protocol fixtures.
5. Confirm signal mappings independently from adapter compatibility. Unknown CAN meanings stay unknown.
6. Test the adapter on real hardware before listing it as supported.

Do not advertise a device as compatible based only on a successful Bluetooth connection. It must deliver the vehicle's CAN frames reliably and preserve the project's passive monitoring boundary.
