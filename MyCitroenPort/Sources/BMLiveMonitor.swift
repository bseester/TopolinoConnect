import Combine
import Foundation

struct BMCaptureFrame: Identifiable {
    let id = UUID()
    let time: Date
    let identifier: UInt32
    let dlc: Int
    let bytes: [UInt8]
    let summary: String

    func milliseconds(since previous: BMCaptureFrame) -> Double {
        return time.timeIntervalSince(previous.time) * 1000
    }

    var idText: String { String(format: "0x%03X", identifier) }
    var dataText: String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }
}

struct MovingSpeedAverage {
    private var previous: (speed: UInt8, entry: BMCaptureFrame)?
    private var weightedSpeed = 0.0
    private var movingMilliseconds = 0.0

    mutating func accept(_ speed: UInt8, at entry: BMCaptureFrame) -> Double? {
        defer { previous = (speed, entry) }
        if let previous, previous.speed > 0, speed > 0 {
            let interval = entry.milliseconds(since: previous.entry)
            if interval > 0 && interval <= 5_000 {
                weightedSpeed += (Double(previous.speed) + Double(speed)) / 2 * interval
                movingMilliseconds += interval
            }
        }
        return movingMilliseconds > 0 ? weightedSpeed / movingMilliseconds : nil
    }

    mutating func pause() { previous = nil }
}

struct BMChargeReading: Equatable {
    let observedAt: Date
    let charging: Bool
    let remainingSeconds: Int?
    let powerKw: Double?
    let batteryPercent: Double?
    let estimateStart: Date?
    let estimateDuration: Int?

    func estimatedBatteryPercent(at now: Date) -> Double? {
        guard let batteryPercent, let estimateStart, let estimateDuration, estimateDuration > 0 else {
            return batteryPercent
        }
        let fraction = min(1, max(0, now.timeIntervalSince(estimateStart) / Double(estimateDuration)))
        return batteryPercent + (100 - batteryPercent) * fraction
    }

    func secondsRemaining(at now: Date) -> Double? {
        remainingSeconds.map { max(0, Double($0) - max(0, now.timeIntervalSince(observedAt))) }
    }

    func minutesRemaining(at now: Date) -> Int? {
        secondsRemaining(at: now).map { Int(ceil($0 / 60)) }
    }
}

final class BMLiveMonitor: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var bmWatching = false
    private(set) var bmReceiveMode: BMReceiveMode = .all
    private var bmRetry: DispatchWorkItem?
    private var bmSessionStarted = false
    private var bm: BMCanConnection?
    @Published private(set) var status = "BM+ bağlantısı bekleniyor"
    @Published private(set) var adapters: [BMNearbyAdapter] = []
    private var adapterID: UUID?
    @Published private(set) var vehicleVIN: String?
    private var vinDecoder = TopolinoVIN()
    @Published private(set) var frameCount = 0
    @Published private(set) var unresolvedFrameCount = 0
    @Published private(set) var metrics: [(String, String)] = []
    @Published private(set) var entries: [BMCaptureFrame] = []
    @Published private(set) var recognizedCounts: [UInt32: Int] = [:]
    @Published private(set) var frameCountsByID: [UInt32: Int] = [:]
    @Published private(set) var lastSeenByID: [UInt32: Date] = [:]
    @Published private(set) var latestFrameByID: [UInt32: BMCaptureFrame] = [:]
    @Published private(set) var speedSampleCount = 0
    @Published private(set) var speedFilteredKmh: Int?
    @Published private(set) var metricUpdatedAt: [String: Date] = [:]
    @Published private(set) var speedIntervalMilliseconds: Double?
    @Published private(set) var speedRateHz: Double?
    @Published private(set) var speedMaxGapMilliseconds: Double?
    @Published private(set) var captureURL: URL?
    @Published private(set) var captureError: String?

    private var speedSamples: [Int] = []
    private var currentSamples: [Double] = []
    private var voltageSamples: [Double] = []
    private var speedIntervals: [Double] = []
    private var lastSpeedEntry: BMCaptureFrame?
    private var lastPowerEntry: BMCaptureFrame?
    private var latestSpeedKmh: UInt8?
    @Published private(set) var chargeReading: BMChargeReading?
    private var lastPackPowerKw: Double?
    private var packIsCharging = false
    private var previousChargeReading: BMChargeReading?
    private var energyInKWh = 0.0
    private var energyOutKWh = 0.0
    private var energyRecoveryCandidateKWh = 0.0
    private var hasPowerInterval = false
    private var smoothedBatteryPowerW = 0.0
    private var hasBatteryPowerSample = false
    private var tripStartedAt: Date?
    private var tripStartOdometerKm: Double?
    private var tripStartSoc: Int?
    private var tripMaxSpeedKmh = 0
    private var movingSpeed = MovingSpeedAverage()
    private var isVehicleReady = false
    private var latestOdometerKm: Double?
    private var latestSocPercent: Int?
    private var latestTripSpeedKmh = 0
    private let logQueue = DispatchQueue(label: "local.topolinoconnect.can-log", qos: .utility)
    private var pendingCANFrames: [BMCaptureFrame] = []
    private var frameFlushScheduled = false
    private var logHandle: FileHandle?

    private func prepareCapture() {
        vehicleVIN = nil
        vinDecoder = TopolinoVIN()
        entries = []
        pendingCANFrames.removeAll(keepingCapacity: true)
        frameFlushScheduled = false
        recognizedCounts = [:]
        frameCountsByID = [:]
        lastSeenByID = [:]
        latestFrameByID = [:]
        metrics = []
        metricUpdatedAt = [:]
        speedSampleCount = 0
        speedSamples = []
        currentSamples = []
        voltageSamples = []
        speedFilteredKmh = nil
        speedIntervals = []
        lastSpeedEntry = nil
        lastPowerEntry = nil
        latestSpeedKmh = nil
        chargeReading = nil
        previousChargeReading = nil
        lastPackPowerKw = nil
        packIsCharging = false
        energyInKWh = 0
        energyOutKWh = 0
        energyRecoveryCandidateKWh = 0
        hasPowerInterval = false
        smoothedBatteryPowerW = 0
        hasBatteryPowerSample = false
        tripStartedAt = nil
        tripStartOdometerKm = nil
        tripStartSoc = nil
        tripMaxSpeedKmh = 0
        movingSpeed = MovingSpeedAverage()
        isVehicleReady = false
        latestOdometerKm = nil
        latestSocPercent = nil
        latestTripSpeedKmh = 0
        speedIntervalMilliseconds = nil
        speedRateHz = nil
        speedMaxGapMilliseconds = nil
        frameCount = 0
        unresolvedFrameCount = 0
        isConnected = true
        startCaptureLog()
    }

    func connectBM(mode: BMReceiveMode) {
        guard !bmWatching, bm == nil, !isConnected else { return }
        bmReceiveMode = mode
        adapterID = nil
        adapters = []
        bmWatching = true
        attemptBMConnection()
    }

    private func attemptBMConnection() {
        guard bmWatching, bm == nil else { return }
        let connection = BMCanConnection(mode: bmReceiveMode, selectedID: adapterID)
        bm = connection
        connection.onAdapters = { [weak self] in self?.adapters = $0 }
        connection.onStatus = { [weak self] in self?.status = $0 }
        connection.onStart = { [weak self] in
            guard let self else { return }
            if self.bmSessionStarted {
                self.vehicleVIN = nil
                self.isConnected = true
            } else {
                self.prepareCapture()
                self.bmSessionStarted = true
            }
        }
        connection.onPause = { [weak self] in
            guard let self else { return }
            self.flushPendingCANFrames()
            self.pauseBMTiming()
        }
        connection.onFrame = { [weak self] id, bytes, time in
            guard let self else { return }
            let frame = CANFrame(identifier: id, data: bytes)
            let summary = AmiCANDecoder.frameSummary(frame)
            let entry = BMCaptureFrame(time: time, identifier: id, dlc: bytes.count, bytes: bytes, summary: summary)
            self.accept(entry)
        }
        connection.onEnd = { [weak self] message, retry in
            guard let self else { return }
            self.flushPendingCANFrames()
            self.bm = nil
            self.adapters = []
            self.isConnected = false
            self.pauseBMTiming()
            if retry && self.bmWatching {
                self.status = message + " · Pasif bekleme, 20 sn sonra yeniden aranacak"
                let work = DispatchWorkItem { [weak self] in self?.attemptBMConnection() }
                self.bmRetry = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
            } else {
                self.finishBMSession(message)
            }
        }
        connection.start()
    }

    func chooseAdapter(_ id: UUID) {
        guard adapters.contains(where: { $0.id == id }), let bm else { return }
        adapterID = id
        adapters = []
        bm.selectAdapter(id)
    }

    private func pauseBMTiming() {
        vinDecoder = TopolinoVIN()
        movingSpeed.pause()
        lastPowerEntry = nil
        if let chargeReading { previousChargeReading = chargeReading }
        chargeReading = nil
        lastPackPowerKw = nil
        packIsCharging = false
        lastSpeedEntry = nil
        latestSpeedKmh = nil
        latestTripSpeedKmh = 0
        isVehicleReady = false
        tripStartedAt = nil
        tripStartOdometerKm = nil
        tripStartSoc = nil
        tripMaxSpeedKmh = 0
    }

    private func finishBMSession(_ message: String) {
        bmRetry?.cancel()
        bmRetry = nil
        bmWatching = false
        if bmSessionStarted {
            closeCaptureLog()
            bmSessionStarted = false
        }
        status = message
    }

    func disconnect() {
        if let bm {
            bm.stop()
        } else if bmWatching {
            finishBMSession("BM pasif bekleme durduruldu")
        }
    }

    private func accept(_ entry: BMCaptureFrame) {
        pendingCANFrames.append(entry)
        let shouldScheduleFlush = !frameFlushScheduled
        if shouldScheduleFlush { frameFlushScheduled = true }
        guard shouldScheduleFlush else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.flushPendingCANFrames()
        }
    }

    private func flushPendingCANFrames() {
        let batch = pendingCANFrames
        pendingCANFrames.removeAll(keepingCapacity: true)
        frameFlushScheduled = false
        guard !batch.isEmpty else { return }
        appendCaptureLog(batch)

        var newEntries = Array(batch.reversed()) + entries
        if newEntries.count > 250 { newEntries.removeLast(newEntries.count - 250) }
        var newLastSeen = lastSeenByID
        var newLatestFrames = latestFrameByID
        var newFrameCounts = frameCountsByID
        var newRecognizedCounts = recognizedCounts
        var latestWasDecoded = false
        var unresolvedBatchCount = 0

        for entry in batch {
            if vehicleVIN == nil,
               let vin = vinDecoder.accept(id: entry.identifier, data: entry.bytes, at: entry.time) {
                vehicleVIN = vin
            }
            newLastSeen[entry.identifier] = entry.time
            newLatestFrames[entry.identifier] = entry
            newFrameCounts[entry.identifier, default: 0] += 1
            if let decoded = AmiCANDecoder.decode(CANFrame(identifier: entry.identifier, data: entry.bytes)) {
                newRecognizedCounts[entry.identifier, default: 0] += 1
                apply(decoded, entry: entry)
                latestWasDecoded = true
            } else {
                latestWasDecoded = false
                unresolvedBatchCount += 1
            }
        }

        frameCount += batch.count
        entries = newEntries
        lastSeenByID = newLastSeen
        latestFrameByID = newLatestFrames
        frameCountsByID = newFrameCounts
        recognizedCounts = newRecognizedCounts
        unresolvedFrameCount += unresolvedBatchCount
        let latest = batch.last!
        status = latestWasDecoded
            ? "CAN canlı · \(frameCount) çerçeve · son \(latest.idText)"
            : "CAN ham veri canlı · \(frameCount) çerçeve · son \(latest.idText)"
    }

    private func apply(_ value: CommunityCANValues, entry: BMCaptureFrame) {
        var current = Dictionary(uniqueKeysWithValues: metrics)
        let now = entry.time
        if let soc = value.stateOfChargePercent { current["Batarya"] = "\(soc)%"; metricUpdatedAt["Batarya"] = now }
        if let voltage = value.batteryVoltageVolts {
            voltageSamples.append(voltage)
            if voltageSamples.count > 3 { voltageSamples.removeFirst(voltageSamples.count - 3) }
            let averageVoltage = voltageSamples.reduce(0, +) / Double(voltageSamples.count)
            current["Batarya gerilimi · ham"] = String(format: "%.2f V", voltage)
            current["Batarya gerilimi · 3 örnek ortalaması"] = String(format: "%.2f V", averageVoltage)
            metricUpdatedAt["Batarya gerilimi · ham"] = now
            metricUpdatedAt["Batarya gerilimi · 3 örnek ortalaması"] = now
        }
        if let amps = value.batteryCurrentAmps {
            currentSamples.append(amps)
            if currentSamples.count > 3 { currentSamples.removeFirst(currentSamples.count - 3) }
            let averageAmps = currentSamples.reduce(0, +) / Double(currentSamples.count)
            current["Batarya akımı · ham"] = String(format: "%.1f A", amps)
            current["Batarya akımı · 3 örnek ortalaması"] = String(format: "%.1f A", averageAmps)
            metricUpdatedAt["Batarya akımı · ham"] = now
            metricUpdatedAt["Batarya akımı · 3 örnek ortalaması"] = now
        }
        if let voltage = value.batteryVoltageVolts, let amps = value.batteryCurrentAmps {
            let instantaneousPowerW = voltage * amps
            // Keep some smoothing while letting the live power display respond quickly.
            smoothedBatteryPowerW = hasBatteryPowerSample
                ? 0.2 * smoothedBatteryPowerW + 0.8 * instantaneousPowerW
                : instantaneousPowerW
            hasBatteryPowerSample = true
            current["Batarya gücü"] = String(format: "%+.2f kW", smoothedBatteryPowerW / 1_000)
            metricUpdatedAt["Batarya gücü"] = now

            // Both display projects use consumption = -(battery current × voltage).
            // Keep the sign convention labelled as a community-source candidate until vehicle validation.
            let consumptionPowerKw = -(voltage * amps / 1_000)
            lastPackPowerKw = -consumptionPowerKw
            packIsCharging = amps > 0 && entry.bytes.count == 8 && [0x36, 0x6C].contains(entry.bytes[6])
            current["Batarya gücü · tüketim işaret adayı"] = String(format: "%+.2f kW", consumptionPowerKw)
            if consumptionPowerKw < 0 {
                current["Enerji akış yorumu"] = (latestSpeedKmh ?? 0) > 0
                    ? "Bataryaya dönüş adayı · rejenerasyon doğrulanmadı"
                    : "Şarj yönü adayı · CAN durumu doğrulanacak"
            } else {
                current["Enerji akış yorumu"] = "Bataryadan çekiş yönü adayı"
            }
            metricUpdatedAt["Batarya gücü · tüketim işaret adayı"] = now
            metricUpdatedAt["Enerji akış yorumu"] = now

            if let previous = lastPowerEntry {
                let deltaMs = entry.milliseconds(since: previous)
                // Ignore long gaps so a parked/offline interval is never counted as energy.
                if deltaMs > 0 && deltaMs <= 2_000 {
                    hasPowerInterval = true
                    let deltaHours = deltaMs / 3_600_000
                    if consumptionPowerKw < 0 {
                        energyInKWh += -consumptionPowerKw * deltaHours
                        let speedAge = lastSpeedEntry.map { entry.time.timeIntervalSince($0.time) }
                        let recentMotion = (latestSpeedKmh ?? 0) > 0 &&
                            speedAge.map { (0...5).contains($0) } == true
                        if recentMotion {
                            energyRecoveryCandidateKWh += -consumptionPowerKw * deltaHours
                        }
                    } else {
                        energyOutKWh += consumptionPowerKw * deltaHours
                    }
                }
            }
            lastPowerEntry = entry
            current["Enerji girişi · oturum tahmini"] = String(format: "%.4f kWh", energyInKWh)
            current["Enerji çıkışı · oturum tahmini"] = String(format: "%.4f kWh", energyOutKWh)
            current["Rejenerasyon · yalnızca aday"] = String(format: "%.4f kWh", energyRecoveryCandidateKWh)
            if hasPowerInterval {
                current["Rejenerasyon · Wh"] = String(format: "%.2f Wh", energyRecoveryCandidateKWh * 1_000)
            }
            metricUpdatedAt["Enerji girişi · oturum tahmini"] = now
            metricUpdatedAt["Enerji çıkışı · oturum tahmini"] = now
            metricUpdatedAt["Rejenerasyon · yalnızca aday"] = now
        }
        if entry.identifier == 0x581 && value.speedKmh == nil {
            latestSpeedKmh = nil
            lastSpeedEntry = nil
            speedSamples.removeAll()
            speedFilteredKmh = nil
            for key in ["Hız · son CAN örneği", "Hız · 5 örnek medyanı"] {
                current.removeValue(forKey: key)
                metricUpdatedAt.removeValue(forKey: key)
            }
        }
        if let speed = value.speedKmh {
            latestSpeedKmh = speed
            speedSampleCount += 1
            speedSamples.append(Int(speed))
            if speedSamples.count > 5 { speedSamples.removeFirst(speedSamples.count - 5) }
            let sorted = speedSamples.sorted()
            speedFilteredKmh = sorted[sorted.count / 2]
            current["Hız · son CAN örneği"] = "\(speed) km/sa"
            current["Hız · 5 örnek medyanı"] = "\(speedFilteredKmh!) km/sa"
            current["Hız · örnek sayısı"] = "\(speedSampleCount)"
            metricUpdatedAt["Hız · son CAN örneği"] = now
            metricUpdatedAt["Hız · 5 örnek medyanı"] = now
            metricUpdatedAt["Hız · örnek sayısı"] = now
            updateSpeedCadence(entry: entry, at: now, values: &current)
        }
        if let odo = value.odometerRawDBC { current["Kilometre"] = String(format: "%.1f km", Double(odo) * 0.1); metricUpdatedAt["Kilometre"] = now }
        if let range = value.remainingRangeKm { current["Menzil"] = "\(range) km"; metricUpdatedAt["Menzil"] = now }
        if let gear = value.gear { current["Vites"] = gear; metricUpdatedAt["Vites"] = now }
        if let ready = value.readyStateText { current["Araç hazır"] = ready; metricUpdatedAt["Araç hazır"] = now }
        if let brake = value.parkingBrake { current["Park freni"] = brake ? "Etkin" : "Kapalı"; metricUpdatedAt["Park freni"] = now }
        if let time = value.chargeTimeRawDBC { current["Şarj zamanı · DBC little-endian ham"] = "\(time)"; metricUpdatedAt["Şarj zamanı · DBC little-endian ham"] = now }
        if let minutes = value.chargeTimeMinutesTopolinoCandidate {
            current["Doluma kalan süre · Topolino aday"] = "\(minutes) dk"
            metricUpdatedAt["Doluma kalan süre · Topolino aday"] = now
        }
        if let v12 = value.twelveVoltVoltage { current["12 V akü"] = String(format: "%.2f V", v12); metricUpdatedAt["12 V akü"] = now }
        if let temp = value.batteryTemperature1C { current["Batarya sıcaklığı 1"] = "\(temp) °C"; metricUpdatedAt["Batarya sıcaklığı 1"] = now }
        if let temp = value.batteryTemperature2C { current["Batarya sıcaklığı 2"] = "\(temp) °C"; metricUpdatedAt["Batarya sıcaklığı 2"] = now }
        if let readyText = value.readyStateText { isVehicleReady = readyText == "Hazır" }
        if let rawOdometer = value.odometerRawDBC { latestOdometerKm = Double(rawOdometer) * 0.1 }
        if let soc = value.stateOfChargePercent { latestSocPercent = Int(soc) }
        if let rawSeconds = value.chargeTimeRawDBC,
           let lastPowerEntry, (0...10).contains(now.timeIntervalSince(lastPowerEntry.time)),
           let powerKw = lastPackPowerKw {
            // Recorded 0x36 charging traffic can carry READY bits 0b111.
            // The charging layout and positive pack power identify this reading.
            let charging = packIsCharging
            let remaining = charging && rawSeconds <= 36_000 ? Int(rawSeconds) : nil
            let soc = latestSocPercent.map(Double.init)
            let baseline = (chargeReading ?? previousChargeReading).flatMap { reading in
                let compatible = remaining.map { fresh in
                    reading.remainingSeconds.map { fresh <= $0 + 300 } ?? true
                } ?? true
                return compatible && reading.charging && reading.batteryPercent == soc &&
                    (0...900).contains(now.timeIntervalSince(reading.observedAt)) ? reading : nil
            }
            previousChargeReading = nil
            let hasEstimate = charging && (remaining ?? 0) > 0
            chargeReading = BMChargeReading(
                observedAt: now, charging: charging, remainingSeconds: remaining,
                powerKw: charging ? powerKw : nil, batteryPercent: soc,
                estimateStart: charging ? baseline?.estimateStart ?? (hasEstimate ? now : nil) : nil,
                estimateDuration: charging ? baseline?.estimateDuration ?? (hasEstimate ? remaining : nil) : nil
            )
        } else if entry.identifier == 0x580, !packIsCharging, chargeReading?.charging == true {
            previousChargeReading = nil
            chargeReading = BMChargeReading(observedAt: now, charging: false, remainingSeconds: nil,
                                            powerKw: nil, batteryPercent: latestSocPercent.map(Double.init),
                                            estimateStart: nil, estimateDuration: nil)
        }
        if let speed = value.speedKmh { latestTripSpeedKmh = Int(speed) }
        updateTripStatistics(at: now, metrics: &current)
        let filteredBM = bmReceiveMode == .speedAndPower
        if (filteredBM || isVehicleReady), let speed = value.speedKmh,
           let average = movingSpeed.accept(speed, at: entry), speed > 0 {
            current["Sürüş ortalama hızı"] = String(format: "%.1f km/sa", average)
            metricUpdatedAt["Sürüş ortalama hızı"] = now
        } else if (!filteredBM && !isVehicleReady) || (entry.identifier == 0x581 && value.speedKmh == nil) {
            movingSpeed.pause()
        }
        metrics = current.keys.sorted().map { ($0, current[$0] ?? "—") }
    }

    // AMI-Display and Topolino both derive trip data from 0x581 speed/odometer
    // plus 0x580 SoC. The AMI project estimates usable capacity as 0.06 kWh/%.
    private func updateTripStatistics(at now: Date, metrics: inout [String: String]) {
        let ready = isVehicleReady
        if ready, tripStartedAt == nil, let odometerKm = latestOdometerKm {
            tripStartedAt = now
            tripStartOdometerKm = odometerKm
            tripStartSoc = latestSocPercent
            tripMaxSpeedKmh = 0
            movingSpeed = MovingSpeedAverage()
            metrics.removeValue(forKey: "Sürüş ortalama hızı")
        }

        if ready {
            if tripStartSoc == nil { tripStartSoc = latestSocPercent }
            if let startOdo = tripStartOdometerKm,
               let odometerKm = latestOdometerKm {
                tripMaxSpeedKmh = max(tripMaxSpeedKmh, latestTripSpeedKmh)
                let distanceKm = max(0, odometerKm - startOdo)
                metrics["Sürüş mesafesi"] = String(format: "%.1f km", distanceKm)
                metrics["Sürüş azami hızı"] = "\(tripMaxSpeedKmh) km/sa"
                if let startSoc = tripStartSoc, let soc = latestSocPercent {
                    let usedPercent = max(0, startSoc - soc)
                    let usedKWh = Double(usedPercent) * 0.06
                    metrics["Sürüşte kullanılan enerji · tahmini"] = String(format: "%.2f kWh", usedKWh)
                    if distanceKm >= 0.1 {
                        metrics["Sürüş tüketimi · tahmini"] = String(format: "%.1f kWh/100 km", usedKWh / distanceKm * 100)
                    }
                }
                for key in ["Sürüş mesafesi", "Sürüş azami hızı", "Sürüşte kullanılan enerji · tahmini", "Sürüş tüketimi · tahmini"] {
                    if metrics[key] != nil { metricUpdatedAt[key] = now }
                }
            }
        } else if tripStartedAt != nil {
            tripStartedAt = nil
            tripStartOdometerKm = nil
            tripStartSoc = nil
            tripMaxSpeedKmh = 0
        }
    }

    private func updateSpeedCadence(entry: BMCaptureFrame, at now: Date, values: inout [String: String]) {
        if let previous = lastSpeedEntry {
            let intervalMs = entry.milliseconds(since: previous)
            if intervalMs > 0 && intervalMs < 30_000 {
                speedIntervals.append(intervalMs)
                if speedIntervals.count > 30 { speedIntervals.removeFirst(speedIntervals.count - 30) }
                let mean = speedIntervals.reduce(0, +) / Double(speedIntervals.count)
                let maxGap = speedIntervals.max() ?? intervalMs
                speedIntervalMilliseconds = intervalMs
                speedRateHz = mean > 0 ? 1_000 / mean : nil
                speedMaxGapMilliseconds = maxGap
                values["Hız mesaj aralığı · son"] = String(format: "%.1f ms", intervalMs)
                values["Hız mesaj sıklığı · 30 örnek ort."] = String(format: "%.1f Hz", speedRateHz ?? 0)
                values["Hız mesaj aralığı · en uzun"] = String(format: "%.1f ms", maxGap)
                metricUpdatedAt["Hız mesaj aralığı · son"] = now
                metricUpdatedAt["Hız mesaj sıklığı · 30 örnek ort."] = now
                metricUpdatedAt["Hız mesaj aralığı · en uzun"] = now
            }
        }
        lastSpeedEntry = entry
    }

    private func startCaptureLog() {
        captureURL = nil
        captureError = nil
        let prefix = bmReceiveMode == .speedAndPower ? "bm-speed-power" : "bm-can"
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Topolino BM CAN Monitor/Captures", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let files = try FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
                .filter {
                    $0.pathExtension == "jsonl" &&
                    ($0.lastPathComponent.hasPrefix("bm-can-") || $0.lastPathComponent.hasPrefix("bm-speed-power-"))
                }
            let byDate = files.sorted {
                let left = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let right = try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                return (left ?? .distantPast) > (right ?? .distantPast)
            }
            for old in byDate.dropFirst(19) { try? FileManager.default.removeItem(at: old) }
            let url = directory.appendingPathComponent("\(prefix)-\(UUID().uuidString).jsonl")
            try Data().write(to: url, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: url)
            logQueue.sync { logHandle = handle }
            captureURL = url
        } catch {
            captureError = "Kayıt dosyası açılamadı: \(error.localizedDescription)"
        }
    }

    private func appendCaptureLog(_ batch: [BMCaptureFrame]) {
        logQueue.async { [weak self] in
            guard let self, let handle = self.logHandle else { return }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions.insert(.withFractionalSeconds)
            do {
                var records = Data()
                for entry in batch {
                    let object: [String: Any] = [
                        "timestamp_utc": formatter.string(from: entry.time),
                        "source": "bm_ble",
                        "esp_timestamp_us": NSNull(),
                        "can_id": entry.idText,
                        "extended": false,
                        "dlc": entry.dlc,
                        "data_hex": entry.dataText,
                        "decoder_match": entry.summary
                    ]
                    records.append(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
                    records.append(0x0A)
                }
                if try handle.offset() + UInt64(records.count) <= 50 * 1024 * 1024 {
                    try handle.write(contentsOf: records)
                } else {
                    try handle.close()
                    self.logHandle = nil
                    DispatchQueue.main.async { [weak self] in self?.captureError = "CAN kaydı 50 MB sınırına ulaştı" }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.captureError = "Kayıt yazılamadı: \(error.localizedDescription)"
                }
            }
        }
    }

    private func closeCaptureLog() {
        logQueue.async { [weak self] in
            try? self?.logHandle?.synchronize()
            try? self?.logHandle?.close()
            self?.logHandle = nil
        }
    }
}
