    import Foundation

/// Parser for community-published AMI/Rocks-e CAN descriptions only.
/// It is deliberately separate from DCarBTDecoder: CAN signal positions cannot decode 27D5 BLE bytes.
struct CANFrame: Equatable {
    let identifier: UInt32
    let data: [UInt8]
    var isExtended: Bool = false
}

struct CommunityCANValues: Equatable {
    let rawFrame: CANFrame
    // Canonical values use the interpretation shared by the published DBC and
    // display projects where possible. Source-specific alternatives are kept
    // alongside them when the references disagree.
    var stateOfChargePercent: UInt8? = nil
    var batteryVoltageVolts: Double? = nil
    var batteryCurrentAmps: Double? = nil
    var batteryCurrentDBCCandidateAmps: Double? = nil
    var twelveVoltVoltage: Double? = nil
    var twelveVoltVoltageDBCCandidateVolts: Double? = nil
    var batteryTemperature1C: Int8? = nil
    var batteryTemperature2C: Int8? = nil
    var batteryTemperature1DBCRaw: UInt16? = nil
    var batteryTemperature2DBCRaw: UInt16? = nil
    var speedKmh: UInt8? = nil
    var remainingRangeKm: UInt8? = nil
    var gear: String? = nil
    var odometerRawDBC: UInt32? = nil
    var chargeTimeRawDBC: UInt16? = nil
    var chargeTimeMinutesTopolinoCandidate: Int? = nil
    var readyStateText: String? = nil
    var parkingBrake: Bool? = nil
}

enum AmiCANDecoder {
    static func decode(_ frame: CANFrame) -> CommunityCANValues? {
        guard !frame.isExtended, frame.data.count >= 2 else { return nil }
        var values = CommunityCANValues(rawFrame: frame)
        switch frame.identifier {
        case 0x580:
            guard frame.data.count == 8 else { return nil }
            // B5 is a verified SOC candidate only for B6=0x13. Charging
            // layouts (B6=0x36/0x6C) use different, unresolved fields.
            if frame.data[6] == 0x13 && frame.data[5] <= 100 {
                values.stateOfChargePercent = frame.data[5]
            }
            let currentUnsigned = littleEndian16(frame.data, 0)
            let currentRaw = Int16(bitPattern: currentUnsigned)
            if currentRaw != -1 { values.batteryCurrentAmps = Double(currentRaw) * 0.1 }
            // The DBC encodes this as unsigned 0.1 A with a -6553.5 A offset;
            // TopolinoInfoDisplay treats the same bits as signed Int16 × 0.1.
            // Keep the DBC math available for comparison, while using the
            // signed interpretation used by the working display implementation.
            let dbcCurrent = Double(currentUnsigned) * 0.1 - 6553.5
            if dbcCurrent.isFinite && abs(dbcCurrent) <= 700 {
                values.batteryCurrentDBCCandidateAmps = dbcCurrent
            }
            let voltageRaw = littleEndian16(frame.data, 2)
            if voltageRaw != UInt16.max && voltageRaw <= 8_000 {
                values.batteryVoltageVolts = Double(voltageRaw) * 0.01
            }
        case 0x581:
            guard frame.data.count == 8 else { return nil }
            // 0xFF is the unavailable sentinel; preserve any real byte value.
            if frame.data[7] != 0xFF { values.speedKmh = frame.data[7] }
            let odometer = UInt32(frame.data[4])
                | (UInt32(frame.data[5]) << 8) | (UInt32(frame.data[6]) << 16)
            if odometer != 0x00FF_FFFF { values.odometerRawDBC = odometer }
        case 0x582:
            guard frame.data.count == 8 else { return nil }
            // DBC defines a little-endian 16-bit count; TopolinoInfoDisplay
            // interprets it as seconds, so expose the display value in minutes.
            values.chargeTimeRawDBC = littleEndian16(frame.data, 0)
            let remainingSeconds = Int(values.chargeTimeRawDBC ?? 0)
            if remainingSeconds <= 36_000 { values.chargeTimeMinutesTopolinoCandidate = remainingSeconds / 60 }
        case 0x593:
            guard frame.data.count == 8 else { return nil }
            let raw = littleEndian16(frame.data, 0)
            if raw != UInt16.max && raw <= 2_000 { values.twelveVoltVoltage = Double(raw) * 0.01 }
            // DBC marks this as an unscaled voltage. Realistic readings from
            // the display project use 0.01 V/count; preserve the DBC raw value
            // without presenting it as a verified physical voltage.
            if raw != UInt16.max { values.twelveVoltVoltageDBCCandidateVolts = Double(raw) }
        case 0x594:
            guard frame.data.count == 8 else { return nil }
            values.batteryTemperature1C = Int8(bitPattern: frame.data[0])
            values.batteryTemperature2C = Int8(bitPattern: frame.data[3])
            // DBC describes two 16-bit little-endian fields at byte offsets
            // 0 and 3; TopolinoInfoDisplay uses their low bytes as signed °C.
            // Keep raw DBC fields so later captures can validate that mapping.
            values.batteryTemperature1DBCRaw = littleEndian16(frame.data, 0)
            values.batteryTemperature2DBCRaw = littleEndian16(frame.data, 3)
        case 0x713:
            guard frame.data.count == 7 else { return nil }
            // AMI-Display reads all seven range bits; Topolino's implementation
            // masks this to six bits. The DBC has no 0x713 definition, so use
            // AMI-Display's 7-bit field and reserve 0x7F as unavailable.
            let range = frame.data[0] & 0x7F
            if range < 0x7F { values.remainingRangeKm = range }
            let rawGear = ((frame.data[0] >> 7) & 1) | ((frame.data[1] & 1) << 1)
            let readyState = frame.data[2] & 0x07
            // AMI-Display defines READY as data[2] bit 2; Topolino further
            // distinguishes the documented 101 and 011 states. Requiring the
            // READY bit prevents the off-state zero bits from being shown as R.
            let ready = (frame.data[2] & 0x04) != 0
            if ready {
                values.gear = ["R", "N", "D", "—"][Int(rawGear)]
                values.readyStateText = "Hazır"
            } else {
                values.gear = "—"
                values.readyStateText = readyState == 0b011
                    ? "Hazır değil"
                    : "Belirsiz (\(readyState))"
            }
            values.parkingBrake = ((frame.data[3] >> 5) & 1) != 0
        case 0x714:
            guard frame.data.count == 2 else { return nil }
            values.parkingBrake = frame.data[0] == 0x01
        default:
            return nil
        }
        return values
    }

    static func frameSummary(_ frame: CANFrame) -> String {
        // Experimental definitions from ami_topolino_extra.dbc (95c0b85).
        // These descriptions never enter the power, SoC, or trip calculations.
        let data = frame.data
        if !frame.isExtended, TopolinoVIN.part(id: frame.identifier, data: data) != nil {
            return "VIN parçası"
        }
        if !frame.isExtended, data.count == 8 {
            switch frame.identifier {
            case 0x595:
                let fields = [littleEndian16(data, 0), littleEndian16(data, 2)]
                let values = zip(["A", "B"], fields).map { label, raw in
                    label + " " + ((4201...6499).contains(raw) ? String(format: "%.2f V", Double(raw) / 100) : "aralık dışı")
                }
                return "Paket gerilimi adayı · " + values.joined(separator: " · ")
            case 0x024:
                let volts = data[6]
                return (43...64).contains(volts) ? "Paket gerilimi adayı · \(volts) V" : "B6 gerilim adayı · aralık dışı"
            case 0x060:
                let raw = (UInt16(data[2]) << 8) | UInt16(data[3])
                let counter = data[5] & 0x0F
                let candidate = (421...649).contains(raw) ? String(format: "%.1f V", Double(raw) / 10) : "aralık dışı"
                return "Gerilim adayı \(candidate) · Sayaç adayı \(counter)"
            case 0x4E8:
                return "Sıcaklık adayı · B1 \(data[1]), B2 \(data[2]) · ham"
            default:
                break
            }
        }
        return decode(frame) == nil ? "Ham · eşleşme yok" : "DBC alanı çözüldü"
    }

    private static func littleEndian16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }
}


struct TopolinoVIN {
    private static let order: [UInt32] = [0x712, 0x710, 0x711]
    private static let lengths: [UInt32: Int] = [0x712: 3, 0x710: 6, 0x711: 8]
    private var pieces: [UInt32: (text: String, at: Date)] = [:]

    static func part(id: UInt32, data: [UInt8]) -> String? {
        guard let length = lengths[id], data.count == length, data.allSatisfy({
            (0x30...0x39).contains($0) || ((0x41...0x5A).contains($0) && ![0x49, 0x4F, 0x51].contains($0))
        }) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    mutating func accept(id: UInt32, data: [UInt8], at: Date) -> String? {
        guard let text = Self.part(id: id, data: data) else { return nil }
        pieces = pieces.filter { abs(at.timeIntervalSince($0.value.at)) <= 5 }
        if let old = pieces[id], old.text != text { pieces.removeAll() }
        pieces[id] = (text, at)
        guard pieces.count == Self.order.count else { return nil }
        return Self.order.compactMap { pieces[$0]?.text }.joined()
    }
}
