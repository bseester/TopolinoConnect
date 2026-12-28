import Combine
import Foundation
import Security

struct AndroidGatewayEnvelope: Decodable {
    let status: String?
    let isStale: Bool?
    let espCan: AndroidGatewayCANTelemetry?
}

struct AndroidGatewayCANTelemetry: Decodable {
    let source: String?

    var isBM: Bool { source?.hasPrefix("BM BLE") == true }

    let timestamp: String
    let canLive: Bool?
    let odometerKm: Double?
    let batteryPercent: Int?
    let batteryPercentSampleAt: String?
    let rangeKm: Int?
    let rangeEstimated: Bool?
    let voltageV: Double?
    let currentA: Double?
    let batteryPowerKw: Double?
    let battery12V: Double?
    let temperature1C: Int?
    let temperature2C: Int?
    let gear: String?
    let ready: Bool?
    let handbrake: Bool?
    let charging: Bool?
    let chargeMinutesRemaining: Int?
    let chargePowerKw: Double?
    let sessionTripDistanceKm: Double?
    let sessionEnergyOutKwh: Double?
    let sessionEnergyInKwh: Double?
    let sessionRegenCandidateKwh: Double?
    let sessionEstimatedDriveEnergyKwh: Double?
    let sessionEstimatedConsumptionKwhPer100Km: Double?
    let canFrameCount: Int?
    let gattFrameStatus: String?
    let canFrames: [AndroidGatewayCANFrame]?
    let isStale: Bool?

    func liveChargeMinutes(at now: Date) -> Int? {
        guard charging == true else { return nil }
        return liveChargeSeconds(at: now).map { Int(ceil($0 / 60)) } ?? chargeMinutesRemaining
    }

    func liveChargeSeconds(at now: Date) -> Double? {
        guard charging == true else { return nil }
        if let frame = canFrames?.first(where: { $0.id.lowercased() == "0x582" }),
           let timestamp = frame.timestamp.flatMap(GatewayTimestamp.parse),
           (0...45).contains(now.timeIntervalSince(timestamp)) {
            let bytes = frame.data.split(separator: " ").compactMap { UInt8($0, radix: 16) }
            guard frame.extended != true, frame.dlc == 8, bytes.count == 8 else { return nil }
            let seconds = Int(bytes[0]) | (Int(bytes[1]) << 8)
            guard seconds <= 36_000 else { return nil }
            return max(0, Double(seconds) - now.timeIntervalSince(timestamp))
        }
        return nil
    }
}

struct AndroidGatewayCANFrame: Decodable, Identifiable {
    let id: String
    let extended: Bool?
    let dlc: Int
    let data: String
    let timestampUs: UInt32?
    let timestamp: String?
}

struct ESPChargeSnapshot: Codable {
    var timestamp: String
    var socSampleTimestamp: String?
    var observedAt: Date
    var batteryPercent: Double
    var odometerKm: Double?
    var measuredRangeKm: Double? = nil
    var gear: String?
    var chargeMinutesRemaining: Int?
    var chargePowerKw: Double?
    var voltageV: Double?
    var currentA: Double?
    var batteryPowerKw: Double?
    var charging: Bool
}

struct ESPClassicChargeEstimate {
    let batteryPercent: Double
    let rangeKm: Double
    let minutesRemaining: Int?
    let isCharging: Bool
    let sourceTimestamp: String
    let lastChargePowerKw: Double?
    let odometerKm: Double?
    let gear: String?
    let voltageV: Double?
    let currentA: Double?
    let batteryPowerKw: Double?
}

private struct AndroidGatewayRoutes: Decodable {
    let trips: [VehicleTrip]
    let deletedTripIDs: [String]?
    let lastParkedLocation: AndroidGatewayLocation?
    let lastParkedAt: String?
}

struct AndroidGatewayLocation: Decodable {
    let latitude: Double
    let longitude: Double
    let accuracyMeters: Double
    let speedMetersPerSecond: Double
    let timestamp: String

    enum CodingKeys: String, CodingKey { case latitude, longitude, accuracyMeters, horizontalAccuracyMeters, speedMetersPerSecond, timestamp }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        latitude = try values.decode(Double.self, forKey: .latitude)
        longitude = try values.decode(Double.self, forKey: .longitude)
        accuracyMeters = try values.decodeIfPresent(Double.self, forKey: .accuracyMeters)
            ?? values.decode(Double.self, forKey: .horizontalAccuracyMeters)
        speedMetersPerSecond = try values.decodeIfPresent(Double.self, forKey: .speedMetersPerSecond) ?? 0
        timestamp = try values.decode(String.self, forKey: .timestamp)
    }

    var observedAt: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: timestamp) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: timestamp)
    }
}

enum GatewayTimestamp {
    static func parse(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }

        // Android Instant.toString() can emit 1–9 fractional digits; some
        // Foundation versions only parse milliseconds. Keep the first three
        // digits, which is sufficient for freshness and UI timestamps.
        let pattern = #"\.(\d+)(?=Z|[+-]\d{2}:?\d{2}$)"#
        let normalized: String
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
           let fullRange = Range(match.range, in: value),
           let fractionRange = Range(match.range(at: 1), in: value) {
            let milliseconds = String((String(value[fractionRange]) + "000").prefix(3))
            normalized = value.replacingCharacters(in: fullRange, with: ".\(milliseconds)")
        } else {
            normalized = value
        }
        if let date = formatter.date(from: normalized) { return date }

        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

}

@MainActor
final class AndroidGatewayClient: ObservableObject {
    @Published private(set) var endpoint: String
    @Published private(set) var accessKey: String
    @Published private(set) var isEnabled: Bool
    @Published private(set) var status = "Android ağ geçidi ayarlanmadı"
    @Published private(set) var isReachable = false
    @Published private(set) var lastFetchAt: Date?
    @Published private(set) var latestEspCan: AndroidGatewayCANTelemetry?
    @Published private(set) var latestIsStale = false
    @Published private(set) var lastESPChargeSnapshot: ESPChargeSnapshot?
    @Published private(set) var routeHistoryStatus = "Android rotaları bekleniyor"

    var liveEspCan: AndroidGatewayCANTelemetry? {
        guard isEnabled, isReachable, !latestIsStale, let can = latestEspCan,
              can.isStale != true, can.canLive != false || can.charging == true,
              let observed = GatewayTimestamp.parse(can.timestamp),
              (-5..<45).contains(Date().timeIntervalSince(observed)) else { return nil }
        return latestEspCan
    }

    private let defaults = UserDefaults.standard
    private let defaultEndpoint = "https://topolino-gateway-relay.88doruk55.workers.dev"
    private let enabledKey = "androidGatewayEnabled"
    private let chargeSnapshotKey = "androidGateway.lastESPChargeSnapshot"
    private var pollTask: Task<Void, Never>?
    private weak var vehicle: VehicleStore?
    private var routeFetchInFlight = false
    private var lastRoutesFetchAt: Date = .distantPast
    // Aktif uygulamada veri yokken de 15 sn'de kontrol et; Android sonradan
    // paketi röleye yazarsa iPhone'un 5 dk beklemesini önler. GET yanıtı küçüktür.
    private let livePollInterval: UInt64 = 1_000_000_000
    private let offlinePollInterval: UInt64 = 15_000_000_000
    // Recover quickly after a temporary network hiccup. A one-minute backoff
    // made a healthy Android stream look dead after a single failed request.
    private let errorPollInterval: UInt64 = 5_000_000_000
    private var nextPollInterval: UInt64 = 300_000_000_000

    init() {
        // Use the deployed relay consistently. A stale endpoint persisted by an
        // earlier local-IP/Tailscale build must not silently route iOS elsewhere.
        let relayEndpoint = "https://topolino-gateway-relay.88doruk55.workers.dev"
        endpoint = relayEndpoint
        UserDefaults.standard.set(relayEndpoint, forKey: "androidGatewayEndpoint")
        accessKey = GatewayKeychain.load() ?? ""
        isEnabled = UserDefaults.standard.bool(forKey: "androidGatewayEnabled")
        if let data = defaults.data(forKey: chargeSnapshotKey) {
            lastESPChargeSnapshot = try? JSONDecoder().decode(ESPChargeSnapshot.self, from: data)
        }
    }

    func classicChargeEstimate(at date: Date = .now) -> ESPClassicChargeEstimate? {
        guard let sample = lastESPChargeSnapshot else { return nil }
        let elapsedMinutes = sample.charging ? max(0, date.timeIntervalSince(sample.observedAt) / 60) : 0
        let soc: Double
        let remaining: Int?
        let projectionIsCurrent = sample.charging && sample.chargeMinutesRemaining.map {
            elapsedMinutes <= Double($0 + 120)
        } == true
        if projectionIsCurrent, let initialMinutes = sample.chargeMinutesRemaining, initialMinutes > 0 {
            let elapsed = min(Double(initialMinutes), elapsedMinutes)
            soc = min(100, sample.batteryPercent + (100 - sample.batteryPercent) * elapsed / Double(initialMinutes))
            remaining = max(0, initialMinutes - Int(elapsedMinutes))
        } else {
            soc = sample.batteryPercent
            remaining = sample.charging ? sample.chargeMinutesRemaining : nil
        }
        let range = max(0, 18 + (soc - 27) * (11.0 / 14.0))
        let estimatedCharging = sample.charging && projectionIsCurrent && (remaining.map { $0 > 0 } ?? true)
        return ESPClassicChargeEstimate(
            batteryPercent: soc,
            rangeKm: sample.measuredRangeKm ?? range,
            minutesRemaining: remaining,
            isCharging: estimatedCharging,
            sourceTimestamp: sample.timestamp,
            lastChargePowerKw: sample.chargePowerKw,
            odometerKm: sample.odometerKm,
            gear: sample.gear,
            voltageV: sample.voltageV,
            currentA: sample.currentA,
            batteryPowerKw: sample.batteryPowerKw
        )
    }

    func save(accessKey: String) -> String? {
        let cleanedEndpoint = defaultEndpoint
        guard !accessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Android uygulamasındaki erişim anahtarını gir."
        }
        self.endpoint = cleanedEndpoint
        self.accessKey = accessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(cleanedEndpoint, forKey: "androidGatewayEndpoint")
        GatewayKeychain.save(self.accessKey)
        status = "Adres kaydedildi · bağlantı denenebilir"
        return nil
    }

    func setEnabled(_ enabled: Bool, vehicle: VehicleStore) {
        isEnabled = enabled
        defaults.set(enabled, forKey: enabledKey)
        if enabled {
            startPolling(vehicle: vehicle)
        } else {
            stopPolling()
            isReachable = false
            vehicle.setGatewayState(connected: false)
        }
    }

    func startPolling(vehicle: VehicleStore) {
        self.vehicle = vehicle
        guard isEnabled, !endpoint.isEmpty, !accessKey.isEmpty else { return }
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await fetchLatest()
                do { try await Task.sleep(nanoseconds: nextPollInterval) }
                catch { break }
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        isReachable = false
        vehicle?.setGatewayState(connected: false)
    }

    func fetchNow(vehicle: VehicleStore) {
        self.vehicle = vehicle
        Task { await fetchLatest() }
    }

    private func fetchLatest() async {
        guard isEnabled else { return }
        if !routeFetchInFlight && Date().timeIntervalSince(lastRoutesFetchAt) >= 25 {
            Task { await fetchRouteHistory() }
        }
        guard let url = latestURL() else {
            status = "Android API adresini kontrol et"
            isReachable = false
            vehicle?.setGatewayState(connected: false)
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        let requestedKey = accessKey
        request.setValue(requestedKey, forHTTPHeaderField: "X-Topolino-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled, isEnabled, accessKey == requestedKey, latestURL() == url else { return }
            guard let http = response as? HTTPURLResponse else { throw GatewayClientError.badResponse }
            lastFetchAt = Date()
            isReachable = true
            if http.statusCode == 204 {
                latestIsStale = latestEspCan != nil
                nextPollInterval = offlinePollInterval
                status = "Röle yanıt veriyor · BM+ CAN yayını bekleniyor"
                vehicle?.setGatewayState(connected: false)
                return
            }
            guard http.statusCode == 200 else { throw GatewayClientError.http(http.statusCode) }
            let envelope = try JSONDecoder().decode(AndroidGatewayEnvelope.self, from: data)
            let received = envelope.espCan.flatMap { $0.isBM ? $0 : nil }
            if let received { latestEspCan = received }
            latestIsStale = received == nil || (envelope.isStale ?? false)
            if let can = received {
                let observedAt = GatewayTimestamp.parse(can.timestamp)
                latestIsStale = latestIsStale || (observedAt.map { !(-5..<45).contains(Date().timeIntervalSince($0)) } ?? true)
                let live = !latestIsStale && (can.canLive != false || can.charging == true)
                if let observedAt, observedAt.timeIntervalSinceNow <= 5,
                   can.canLive != false || can.charging == true {
                    persistChargeSnapshot(from: can, observedAt: observedAt)
                }
                nextPollInterval = livePollInterval
                status = !live ? "BM+ CAN · Android’den son bilinen veri" : "BM+ CAN · Android’den canlı veri alınıyor"
                vehicle?.setGatewayState(connected: live)
                if live, let observedAt {
                    vehicle?.acceptGatewayChargeSample(
                        charging: can.charging,
                        batteryPercent: can.batteryPercent.map(Double.init),
                        odometerKm: can.odometerKm,
                        timestamp: can.timestamp,
                        at: observedAt
                    )
                }
            } else {
                nextPollInterval = offlinePollInterval
                status = "BM+ CAN verisi bekleniyor · 15 sn sonra yeniden denenecek"
                vehicle?.setGatewayState(connected: false)
            }
        } catch {
            guard !Task.isCancelled, isEnabled, accessKey == requestedKey, latestURL() == url else { return }
            isReachable = false
            if latestEspCan != nil { latestIsStale = true }
            nextPollInterval = errorPollInterval
            status = Self.connectionMessage(for: error)
            vehicle?.setGatewayState(connected: false)
        }
    }

    private func persistChargeSnapshot(from can: AndroidGatewayCANTelemetry, observedAt: Date) {
        let existing = lastESPChargeSnapshot
        if let existing, observedAt <= existing.observedAt { return }
        if can.charging == true {
            guard let batteryPercent = can.batteryPercent.map(Double.init) ?? existing?.batteryPercent else { return }
            let minutes = can.liveChargeMinutes(at: observedAt)
            let socSampleDate = can.batteryPercentSampleAt.flatMap(GatewayTimestamp.parse)
            if let existing = lastESPChargeSnapshot, existing.charging {
                // Repeated SOC and decreasing time belong to the same charge estimate.
                if abs(existing.batteryPercent - batteryPercent) < 0.5,
                   let initial = existing.chargeMinutesRemaining, initial > 0,
                   minutes.map({ $0 <= initial + 5 }) ?? true { return }
            } else if let socSampleDate, observedAt.timeIntervalSince(socSampleDate) > 12 * 60 * 60 {
                return
            }
            lastESPChargeSnapshot = ESPChargeSnapshot(
                timestamp: can.timestamp,
                socSampleTimestamp: can.batteryPercentSampleAt,
                observedAt: observedAt,
                batteryPercent: batteryPercent,
                odometerKm: can.odometerKm,
                gear: can.gear,
                chargeMinutesRemaining: minutes,
                chargePowerKw: can.chargePowerKw,
                voltageV: can.voltageV,
                currentA: can.currentA,
                batteryPowerKw: can.batteryPowerKw,
                charging: true
            )
            saveChargeSnapshot()
        } else {
            if can.charging == nil, existing?.charging == true { return }
            guard let soc = can.batteryPercent.map(Double.init) ?? existing?.batteryPercent else { return }
            let range = can.rangeEstimated != true ? can.rangeKm.flatMap { $0 > 0 ? Double($0) : nil } : nil
            lastESPChargeSnapshot = ESPChargeSnapshot(
                timestamp: can.timestamp,
                socSampleTimestamp: can.batteryPercentSampleAt ?? existing?.socSampleTimestamp,
                observedAt: observedAt,
                batteryPercent: soc,
                odometerKm: can.odometerKm ?? existing?.odometerKm,
                measuredRangeKm: range ?? existing?.measuredRangeKm,
                gear: can.gear ?? existing?.gear,
                chargeMinutesRemaining: nil,
                chargePowerKw: nil,
                voltageV: can.voltageV,
                currentA: can.currentA,
                batteryPowerKw: can.batteryPowerKw,
                charging: false
            )
            saveChargeSnapshot()
        }
    }

    private func saveChargeSnapshot() {
        guard let snapshot = lastESPChargeSnapshot,
              let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: chargeSnapshotKey)
    }

    func refreshRouteHistoryNow() {
        Task { await fetchRouteHistory(force: true) }
    }

    private func fetchRouteHistory(force: Bool = false) async {
        guard isEnabled else {
            routeHistoryStatus = "Android aktarımı kapalı · Diğer → Android araç telefonu ayarını aç"
            return
        }
        guard !accessKey.isEmpty else {
            routeHistoryStatus = "Android anahtarı eksik · erişim anahtarını iOS’a kaydet"
            return
        }
        guard force || Date().timeIntervalSince(lastRoutesFetchAt) >= 25 else { return }
        guard !endpoint.isEmpty, let url = routeHistoryURL() else {
            routeHistoryStatus = "Rota alınamadı · Android röle adresi hatalı"
            return
        }
        guard !routeFetchInFlight else { return }
        routeFetchInFlight = true
        defer { routeFetchInFlight = false }
        lastRoutesFetchAt = Date()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "GET"
        let requestedKey = accessKey
        request.setValue(requestedKey, forHTTPHeaderField: "X-Topolino-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard isEnabled, accessKey == requestedKey, routeHistoryURL() == url else { return }
            guard let http = response as? HTTPURLResponse else {
                routeHistoryStatus = "Rota eşitleme başarısız · geçersiz sunucu yanıtı"
                return
            }
            guard http.statusCode == 200 else {
                routeHistoryStatus = http.statusCode == 401
                    ? "Rota alınamadı · Android erişim anahtarını iOS’a aynen kopyala"
                    : "Rota alınamadı · sunucu HTTP \(http.statusCode) döndürdü"
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { decoder in
                let container = try decoder.singleValueContainer()
                let value = try container.decode(String.self)
                guard let date = GatewayTimestamp.parse(value) else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "Rota zamanı çözümlenemedi")
                }
                return date
            }
            let routes = try decoder.decode(AndroidGatewayRoutes.self, from: data)
            let parkedPoint: TripLocationPoint? = routes.lastParkedLocation.flatMap { remote in
                guard let date = remote.observedAt else { return nil }
                return TripLocationPoint(timestamp: date, latitude: remote.latitude, longitude: remote.longitude,
                                         horizontalAccuracyMeters: remote.accuracyMeters,
                                         speedMetersPerSecond: max(0, remote.speedMetersPerSecond))
            }
            let parkedAt = routes.lastParkedAt.flatMap(GatewayTimestamp.parse)
            vehicle?.replaceAndroidRouteData(trips: routes.trips,
                                             deletedTripIDs: routes.deletedTripIDs ?? [],
                                             parkedLocation: parkedPoint,
                                             parkedAt: parkedAt)
            let parkedText = parkedPoint == nil ? "park konumu yok" : "park konumu alındı"
            routeHistoryStatus = "Android’den \(routes.trips.count) rota alındı · \(parkedText)"
        } catch {
            routeHistoryStatus = "Rota verisi çözümlenemedi · \(error.localizedDescription)"
        }
    }


    private static func connectionMessage(for error: Error) -> String {
        if case GatewayClientError.http(let code) = error {
            if code == 401 { return "Erişim anahtarı hatalı · Android ekranındaki anahtarı kopyala" }
            return "Android API HTTP hatası · \(code)"
        }
        let networkError = error as? URLError
        switch networkError?.code {
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost, .notConnectedToInternet, .timedOut:
            return "Cloudflare rölesine ulaşılamıyor · internet bağlantısını kontrol et"
        case .appTransportSecurityRequiresSecureConnection:
            return "iOS bu HTTP bağlantısını engelledi · Android adresini ve yerel ağ iznini kontrol et"
        default:
            return error.localizedDescription
        }
    }

    private func latestURL() -> URL? {
        guard var components = URLComponents(string: endpoint) else { return nil }
        let latestRoute = "api/v1/vehicle/latest"
        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if basePath == latestRoute {
            return components.url
        }
        components.path = "/" + ([basePath, latestRoute].filter { !$0.isEmpty }.joined(separator: "/"))
        return components.url
    }

    private func routeHistoryURL() -> URL? {
        guard var components = URLComponents(string: endpoint) else { return nil }
        var path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix("api/v1/vehicle/latest") { path.removeLast("api/v1/vehicle/latest".count) }
        components.path = "/" + ([path, "api/v1/vehicle/routes"].filter { !$0.isEmpty }.joined(separator: "/"))
        return components.url
    }
}

private enum GatewayClientError: LocalizedError {
    case badResponse
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .badResponse: return "Android API geçerli yanıt vermedi"
        case .http(401): return "Erişim anahtarı hatalı"
        case .http(let code): return "Android API yanıtı: HTTP \(code)"
        }
    }
}

private enum GatewayKeychain {
    private static let account = "android-gateway-access-key"

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "MyCitroenPort",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "MyCitroenPort",
            kSecAttrAccount as String: account
        ]
        let data = Data(value.utf8)
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(insert as CFDictionary, nil)
        }
    }
}
