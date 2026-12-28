import SwiftUI
import UIKit
import CoreLocation
import MapKit

/// Original dark navy and mint palette used by the first test UI.
private enum CitroenTheme {
    static let brand = Color.mint
    static let brandBright = Color.mint
    static let electric = Color.mint
    static let navy = Color(red: 0.035, green: 0.055, blue: 0.105)
    static let blueGrey = Color(red: 0.34, green: 0.44, blue: 0.56)
    static let red = Color.orange
    static let text = Color.white
    static let muted = Color.white.opacity(0.72)
    static let mutedLight = Color.gray
    static let divider = Color.white.opacity(0.15)
    static let surface = Color(red: 0.07, green: 0.11, blue: 0.19)
    static let canvas = Color(red: 0.035, green: 0.055, blue: 0.105)
    static let softSurface = Color.white.opacity(0.06)
    static let success = Color.mint
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

@main
struct MyCitroenPortApp: App {
    @StateObject private var vehicle = VehicleStore.shared
    @StateObject private var gateway = AndroidGatewayClient()
    @StateObject private var bm = BMLiveMonitor()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MyCitroenShell(vehicle: vehicle, gateway: gateway, bm: bm)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        gateway.startPolling(vehicle: vehicle)
                    } else if phase == .background {
                        gateway.stopPolling()
                    }
                }
        }
    }
}

private struct BMChargeTime {
    let minutes: Int?
    let isEstimated: Bool
    let charging: Bool?
    let projectedSOC: Double?
    let direct: BMChargeReading?
    let batteryPercent: Double?
    let rangeKm: Double?

    init(monitor: BMLiveMonitor, relay: AndroidGatewayCANTelemetry?,
         snapshot: ESPChargeSnapshot?, estimate: ESPClassicChargeEstimate?, now: Date) {
        direct = relay == nil && monitor.isConnected ? monitor.chargeReading.flatMap {
            (0...30).contains(now.timeIntervalSince($0.observedAt)) ? $0 : nil
        } : nil
        charging = direct?.charging ?? relay?.charging
        let rawRemaining = direct == nil ? relay?.liveChargeSeconds(at: now) : direct?.secondsRemaining(at: now)
        let cachedRemaining = snapshot.flatMap { sample -> Double? in
            guard sample.charging, let initial = sample.chargeMinutesRemaining, initial > 0 else { return nil }
            return max(0, Double(initial) * 60 - max(0, now.timeIntervalSince(sample.observedAt)))
        }
        let remaining: Double?
        if charging == false {
            remaining = nil
            isEstimated = false
        } else if let rawRemaining {
            remaining = rawRemaining
            isEstimated = false
        } else if direct != nil {
            remaining = nil
            isEstimated = false
        } else if charging == true {
            let reported = relay?.chargeMinutesRemaining.map { Double($0) * 60 }
            // A relay can keep forwarding the same whole-minute reading between CAN samples.
            // Continue the estimate from the original charge observation in that interval.
            remaining = Self.estimatedRemaining(reported: reported, clock: cachedRemaining)
            isEstimated = remaining != nil
        } else {
            remaining = estimate?.minutesRemaining.map { Double($0) * 60 }
            isEstimated = remaining != nil
        }
        minutes = remaining.map { Int(ceil($0 / 60)) }
        if charging == true, let remaining, let direct,
           let startSOC = direct.batteryPercent, let startSeconds = direct.estimateDuration {
            projectedSOC = Self.projectSOC(startSOC, initial: Double(startSeconds), remaining: remaining)
        } else if direct == nil, charging == true, let remaining, let snapshot, snapshot.charging,
                  let initial = snapshot.chargeMinutesRemaining {
            projectedSOC = Self.projectSOC(snapshot.batteryPercent, initial: Double(initial) * 60, remaining: remaining)
        } else {
            projectedSOC = nil
        }
        if let relay {
            batteryPercent = projectedSOC ?? relay.batteryPercent.map(Double.init) ?? estimate?.batteryPercent
            let measuredRange = relay.rangeKm.flatMap { $0 > 0 ? Double($0) : nil }
            rangeKm = relay.charging == true || relay.rangeEstimated == true
                ? batteryPercent.map(estimatedRange(for:)) : measuredRange ?? batteryPercent.map(estimatedRange(for:))
        } else if let direct {
            batteryPercent = projectedSOC ?? direct.batteryPercent
            rangeKm = batteryPercent.map(estimatedRange(for:))
        } else {
            batteryPercent = estimate?.batteryPercent
            rangeKm = estimate?.rangeKm
        }
    }

    private static func estimatedRemaining(reported: Double?, clock: Double?) -> Double? {
        if let reported, let clock { return min(reported, clock) }
        return reported ?? clock
    }

    private static func projectSOC(_ start: Double, initial: Double, remaining: Double) -> Double {
        guard initial > 0 else { return start }
        let progress = min(1, max(0, 1 - remaining / initial))
        return start + (100 - start) * progress
    }
}

private struct MyCitroenShell: View {
    @ObservedObject var vehicle: VehicleStore
    @ObservedObject var gateway: AndroidGatewayClient
    @ObservedObject var bm: BMLiveMonitor
    @Environment(\.scenePhase) private var scenePhase
    @State private var selected = 0
    @State private var showChargeDetails = false

    private var activeCan: AndroidGatewayCANTelemetry? { gateway.liveEspCan }
    private var classicCharge: ESPClassicChargeEstimate? { gateway.classicChargeEstimate(at: vehicle.estimateNow) }
    private var chargeTime: BMChargeTime {
        BMChargeTime(monitor: bm, relay: activeCan, snapshot: gateway.lastESPChargeSnapshot, estimate: classicCharge, now: max(vehicle.estimateNow, Date()))
    }
    private var relayRecord: AndroidGatewayCANTelemetry? { gateway.latestEspCan }
    private var offlineRelayRecord: AndroidGatewayCANTelemetry? { activeCan == nil ? relayRecord : nil }
    private var displayedBatterySOC: Double? {
        offlineRelayRecord?.batteryPercent.map(Double.init) ?? chargeTime.batteryPercent
    }
    private var displayedRangeKm: Double? {
        offlineRelayRecord?.rangeKm.map(Double.init) ?? chargeTime.rangeKm
    }
    private var rangeIsEstimated: Bool {
        if let record = offlineRelayRecord, record.rangeKm != nil { return record.rangeEstimated == true }
        return chargeTime.charging == true || activeCan?.rangeEstimated == true || (activeCan?.rangeKm ?? 0) <= 0
    }

    var body: some View {
        VStack(spacing: 0) {
            appHeader
            tabContainer
        }
        .background(CitroenTheme.canvas.ignoresSafeArea())
        .foregroundStyle(CitroenTheme.text)
        .tint(CitroenTheme.brand)
        .onAppear {
            syncWidgetSnapshot()
            gateway.startPolling(vehicle: vehicle)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active || phase == .background { syncWidgetSnapshot() }
        }
        .onChange(of: vehicle.estimateNow) { _ in syncWidgetSnapshot() }
        .onChange(of: gateway.latestEspCan?.timestamp) { _ in syncWidgetSnapshot() }
        .onChange(of: bm.chargeReading) { reading in
            if let reading, gateway.liveEspCan == nil {
                let stamp = ISO8601DateFormatter().string(from: reading.observedAt)
                vehicle.acceptGatewayChargeSample(charging: reading.charging,
                    batteryPercent: reading.batteryPercent, odometerKm: nil, timestamp: stamp, at: reading.observedAt)
            }
            syncWidgetSnapshot()
        }
        .onChange(of: bm.isConnected) { _ in syncWidgetSnapshot() }
        .onChange(of: vehicle.gatewayConnected) { _ in syncWidgetSnapshot() }
        .sheet(isPresented: $showChargeDetails) {
            NavigationStack {
                ChargePage(vehicle: vehicle, gateway: gateway, bm: bm)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Kapat") { showChargeDetails = false } } }
            }
             .preferredColorScheme(.dark)
        }
    }

    private func syncWidgetSnapshot() {
        let can = activeCan
        let direct = chargeTime.direct
        let formatter = ISO8601DateFormatter()
        let fresh = direct != nil || can != nil
        let snapshot = WidgetVehicleSnapshot(
            batteryPercent: displayedBatterySOC,
            rangeKm: displayedRangeKm,
            odometerKm: direct == nil ? (can?.odometerKm ?? classicCharge?.odometerKm) : nil,
            gear: direct == nil && can?.canLive != false ? can?.gear : nil,
            charging: chargeTime.charging ?? classicCharge?.isCharging,
            chargeMinutesRemaining: chargeTime.minutes,
            chargeSampleBatteryPercent: direct == nil ? gateway.lastESPChargeSnapshot?.batteryPercent : direct?.batteryPercent,
            chargeSampleTimestamp: direct == nil ? gateway.lastESPChargeSnapshot?.timestamp : direct?.estimateStart.map { formatter.string(from: $0) },
            chargeInitialMinutes: direct == nil ? gateway.lastESPChargeSnapshot?.chargeMinutesRemaining : direct?.estimateDuration.map { Int(ceil(Double($0) / 60)) },
            isConnected: fresh,
            timestamp: direct.map { formatter.string(from: $0.observedAt) } ?? can?.timestamp ?? gateway.lastESPChargeSnapshot?.timestamp
        )
        WidgetSnapshotStore.save(snapshot)
        WatchSnapshotBridge.shared.publish(WatchVehicleSnapshot(
            batteryPercent: snapshot.batteryPercent,
            rangeKm: snapshot.rangeKm,
            odometerKm: snapshot.odometerKm,
            gear: snapshot.gear,
            charging: snapshot.charging,
            chargeMinutesRemaining: snapshot.chargeMinutesRemaining,
            chargeSampleBatteryPercent: snapshot.chargeSampleBatteryPercent,
            chargeSampleTimestamp: snapshot.chargeSampleTimestamp,
            chargeInitialMinutes: snapshot.chargeInitialMinutes,
            timestamp: snapshot.timestamp
        ))
    }

    @ViewBuilder
    private var tabContainer: some View {
        if #available(iOS 26.0, *) {
            nativeTabs.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            nativeTabs
        }
    }

    private var nativeTabs: some View {
        TabView(selection: $selected) {
            dashboard
                .tabItem { Label("Araç", systemImage: "car.side.fill") }
                .tag(0)
            ChargePage(vehicle: vehicle, gateway: gateway, bm: bm)
                .tabItem { Label("Şarj", systemImage: "bolt.fill") }
                .tag(1)
            AlertsPage(vehicle: vehicle, gateway: gateway)
                .tabItem { Label("Araç durumu", systemImage: "checkmark.shield.fill") }
                .tag(2)
            BMDashboardPage(monitor: bm, gateway: gateway)
                .tabItem { Label("BM+", systemImage: "cable.connector") }
                .tag(4)
            MorePage(vehicle: vehicle, gateway: gateway)
                .tabItem { Label("Diğer", systemImage: "ellipsis") }
                .tag(3)
        }
        .toolbarBackground(CitroenTheme.canvas, for: .tabBar)
        .toolbarColorScheme(.dark, for: .tabBar)
        .tint(CitroenTheme.brand)
    }

    private var appHeader: some View {
        HStack(spacing: 12) {
            if let logoURL = Bundle.main.url(forResource: "fiat-wordmark", withExtension: "png", subdirectory: "assets"),
               let image = UIImage(contentsOfFile: logoURL.path) {
                Image(uiImage: image).resizable().scaledToFit().frame(width: 82, height: 42)
                    .accessibilityLabel("FIAT")
            } else {
                Text("my FIAT").font(.system(size: 17, weight: .heavy, design: .rounded)).foregroundStyle(CitroenTheme.brand)
            }
            Spacer()
            if selected == 4 {
                Label("BM+ OBD", systemImage: "cable.connector")
                    .font(.caption.bold()).foregroundStyle(CitroenTheme.brand)
            } else {
                Label(vehicle.gatewayConnected ? "BM+ bağlı" : "BM+ bekleniyor",
                      systemImage: vehicle.gatewayConnected ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                    .font(.caption.bold()).foregroundStyle(vehicle.gatewayConnected ? CitroenTheme.brand : CitroenTheme.muted)
            }
        }
        .padding(.horizontal, 18).padding(.top, 7).padding(.bottom, 4)
    }

    private func apkTabIcon(_ name: String) -> Image {
        Image(systemName: name == "icon_user" ? "person.crop.circle.fill" : name)
    }

    private var dashboard: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        apkTabIcon("icon_user")
                            .frame(width: 42, height: 42).foregroundStyle(CitroenTheme.brand)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Topolino").font(.custom("CitroenType-Bold", size: 17))
                            Text("Araç profili").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Circle().fill(vehicle.gatewayConnected ? CitroenTheme.brand : CitroenTheme.mutedLight)
                            .frame(width: 10, height: 10)
                        Text(vehicle.gatewayConnected ? "Canlı BM+ verisi" : "BM+ bekleniyor")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Araç durumu").font(.caption).foregroundStyle(.secondary)
                        Text("Topolino").font(.custom("CitroenType-Bold", size: 28))
                        Text("Elektrikli şehir otomobili").font(.subheadline).foregroundStyle(.secondary)
                    }

                    carArtwork
                        .frame(maxWidth: .infinity)
                        .frame(height: 205)
                        .padding(.horizontal, 8)
                        .background(Color(red: 0.055, green: 0.09, blue: 0.16), in: RoundedRectangle(cornerRadius: 24))

                    HStack(spacing: 10) {
                        locationCard
                        parkTimeCard
                    }

                    HStack(spacing: 0) {
                        batteryGauge
                        Rectangle().fill(CitroenTheme.divider).frame(width: 1, height: 54)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(displayRangeText).font(.custom("CitroenType-Bold", size: 26)).foregroundStyle(CitroenTheme.brand)
                            Text("Kalan menzil").font(.caption).foregroundStyle(CitroenTheme.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 16)
                    }
                    .padding(16)
                    .background(Color(red: 0.02, green: 0.25, blue: 0.27), in: RoundedRectangle(cornerRadius: 22))

                    chargeEfficiencyCard

                    if let can = activeCan {
                        espDriveCard(can)
                    } else if let classicCharge {
                        classicChargeCard(classicCharge)
                    }

                    Button { showChargeDetails = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "bolt.fill").font(.title3).foregroundStyle(CitroenTheme.brand)
                                .frame(width: 48, height: 48).background(CitroenTheme.brand.opacity(0.12), in: Circle())
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Şarj ve araç bilgisi").font(.custom("CitroenType-Bold", size: 16))
                Text("Şarj: \(chargeStatus) · Kalan süre: \(chargeTime.minutes.map(chargeMinutesText) ?? chargeDelayText)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(CitroenTheme.brand)
                        }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(CitroenTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                    }.buttonStyle(.plain)


                    VStack(alignment: .leading, spacing: 10) {
                        Text("Araç bilgileri").font(.custom("CitroenType-Bold", size: 17))
                        HStack(spacing: 10) {
                            infoTile("Kilometre sayacı", value: odometerText, detail: "Son araç verisi")
                            infoTile("Vites", value: relayRecord?.gear ?? classicCharge?.gear ?? "—", detail: connectionLabel)
                        }
                        infoTile("Son veri", value: latestTimestamp, detail: vehicleDataSourceLabel)
                    }

                    if gateway.isEnabled {
                        Label(vehicle.gatewayConnected ? "BM+ CAN · Android’den canlı veri alınıyor" : "BM+ CAN · son bilinen veri kullanılıyor",
                              systemImage: vehicle.gatewayConnected ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                            .font(.footnote)
                            .foregroundStyle(vehicle.gatewayConnected ? CitroenTheme.brand : CitroenTheme.muted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 8)
                        if let can = activeCan {
                            if can.canLive != false {
                                HStack(spacing: 10) {
                                    infoTile("Batarya", value: batteryText, detail: can.charging == true ? "BM+ şarj tahmini" : "BM+ CAN")
                                    infoTile("Menzil", value: rangeText, detail: rangeIsEstimated ? "SOC’den yaklaşık" : "BM+ CAN")
                                }
                                HStack(spacing: 10) {
                                    infoTile("Vites", value: can.gear ?? "—", detail: "BM+ CAN")
                                    infoTile("READY", value: can.ready.map { $0 ? "Hazır" : "Kapalı" } ?? "—", detail: "BM+ CAN")
                                }
                                HStack(spacing: 10) {
                                    infoTile("El freni", value: can.handbrake.map { $0 ? "Çekili" : "İndirilmiş" } ?? "—", detail: "BM+ CAN")
                                    infoTile("Çekiş gerilimi", value: can.voltageV.map { "\($0.formatted(.number.precision(.fractionLength(1)))) V" } ?? "—", detail: "BM+ CAN")
                                }
                                HStack(spacing: 10) {
                                    infoTile("Çekiş akımı", value: can.currentA.map { "\($0.formatted(.number.precision(.fractionLength(1)))) A" } ?? "—", detail: "BM+ CAN")
                                    infoTile("12 V akü", value: can.battery12V.map { "\($0.formatted(.number.precision(.fractionLength(1)))) V" } ?? "—", detail: "BM+ CAN")
                                }
                            }
                            HStack(spacing: 10) {
                                infoTile("Şarj", value: can.charging.map { $0 ? "Şarj oluyor" : "Şarjda değil" } ?? "—", detail: "BM+ CAN")
                                infoTile("Doluma kalan", value: chargeTime.minutes.map(chargeMinutesText) ?? "—", detail: chargeTime.isEstimated ? "Tahmin" : "BM+ CAN")
                            }
                            if let power = can.chargePowerKw {
                                infoTile("Şarj gücü", value: "\(power.formatted(.number.precision(.fractionLength(1)))) kW", detail: "BM+ CAN")
                            }
                            if can.canLive != false, let power = can.batteryPowerKw {
                                infoTile("Batarya akışı · işaret adayı", value: "\(power.formatted(.number.precision(.fractionLength(2)))) kW", detail: "Araçta doğrulanacak")
                                PowerFlowMeter(powerKw: power)
                            }
                        }
                    } else {
                        Button { gateway.setEnabled(true, vehicle: vehicle) } label: {
                            Label("BM+ CAN Android ağ geçidini kullan", systemImage: "point.3.connected.trianglepath.dotted")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(gateway.accessKey.isEmpty)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 24)
            }
            .background(CitroenTheme.canvas)
            .navigationBarHidden(true)
        }
    }

    private var batteryText: String {
        guard let displayedBatterySOC else { return "—%" }
        let charging = chargeTime.charging == true
        let approximate = offlineRelayRecord?.batteryPercent == nil && (charging || activeCan?.batteryPercent == nil)
        let value = displayedBatterySOC.formatted(.number.precision(.fractionLength(charging ? 1 : 0)))
        return "\(approximate ? "≈ " : "")\(value)%"
    }
    private var rangeText: String {
        guard let displayedRangeKm else { return "— km" }
        let value = displayedRangeKm.formatted(.number.precision(.fractionLength(chargeTime.charging == true ? 1 : 0)))
        return "\(rangeIsEstimated ? "≈ " : "")\(value) km"
    }
    private var displayBatteryText: String {
        batteryText
    }
    private var displayRangeText: String {
        rangeText
    }
    private var odometerText: String { relayRecord?.odometerKm.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) km" } ?? classicCharge?.odometerKm.map { "≈ \($0.formatted(.number.precision(.fractionLength(0...1)))) km" } ?? "— km" }
    private var chargeStatus: String {
        if chargeTime.charging == true { return "Şarj oluyor" }
        if chargeTime.charging == false { return "Şarjda değil" }
        guard let can = activeCan else {
            guard let classicCharge else { return "BM+ verisi bekleniyor" }
            return classicCharge.isCharging ? "Klasik hesap · son şarjdan beri" : "Son BM+ kaydı"
        }
        if can.ready == true { return "Hazır · \(can.gear ?? "?")" }
        return "Araç beklemede"
    }
    private func chargeMinutesText(_ minutes: Int) -> String {
        minutes == 0 ? "Tamamlandı" : "\(minutes / 60) sa \(minutes % 60) dk"
    }
    private var chargeDelayText: String {
        "BM+ CAN süre bilgisi sağlamıyor"
    }
    private var connectionLabel: String {
        if vehicle.gatewayConnected { return "BM+ CAN · Android ağ geçidinden canlı veri" }
        return classicCharge == nil ? "BM+ CAN verisi bekleniyor" : "Son BM+ kaydı · klasik hesap"
    }
    private var vehicleDataSourceLabel: String {
        if activeCan != nil { return "BM+ CAN · Android ağ geçidi" }
        if relayRecord != nil { return "Röledeki son BM+ kaydı" }
        return classicCharge == nil ? "BM+ CAN verisi bekleniyor" : "Android’den kaydedilen son BM+ verisi"
    }
    private var latestTimestamp: String {
        guard let stamp = relayRecord?.timestamp ?? classicCharge?.sourceTimestamp,
              let date = GatewayTimestamp.parse(stamp) else { return "Henüz kayıt yok" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private var locationCard: some View {
        Button {
            guard let point = vehicle.lastParkedLocation,
                  let url = URL(string: "http://maps.apple.com/?ll=\(point.latitude),\(point.longitude)") else { return }
            UIApplication.shared.open(url)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "location.fill").foregroundStyle(CitroenTheme.brand)
                VStack(alignment: .leading, spacing: 4) {
                    Text(vehicle.lastParkedLocation == nil ? "Araç konumu" : "Aracınızı burada park ettiniz")
                        .font(.caption.bold()).foregroundStyle(CitroenTheme.text)
                    Text(vehicle.lastParkedLocation.map { String(format: "%.5f, %.5f", $0.latitude, $0.longitude) } ?? "Henüz park kaydı yok")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }.padding(12).frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
                .background(CitroenTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain).disabled(vehicle.lastParkedLocation == nil)
    }

    private var parkTimeCard: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "clock.fill").foregroundStyle(CitroenTheme.brand)
            VStack(alignment: .leading, spacing: 4) {
                Text("Park zamanı").font(.caption.bold())
                Text(vehicle.lastParkedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Henüz park kaydı yok")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }.padding(12).frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
            .background(CitroenTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private var chargeEfficiencyCard: some View {
        let summary = chargeEfficiencySummary(for: vehicle.savedTrips)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Enerji verimliliği", systemImage: "bolt.fill")
                    .font(.subheadline.bold()).foregroundStyle(CitroenTheme.text)
                Spacer()
                if let summary {
                    Text(summary.efficiencyLabel)
                        .font(.caption.bold()).foregroundStyle(efficiencyTint(summary.kWhPer100Km))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(efficiencyTint(summary.kWhPer100Km).opacity(0.13), in: Capsule())
                }
            }
            if let summary {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 12) {
                        ZStack {
                            Circle().stroke(CitroenTheme.brand.opacity(0.16), lineWidth: 7)
                            Circle().trim(from: 0, to: CGFloat(min(1, max(0, summary.kWhPer100Km / 12))))
                                .stroke(efficiencyTint(summary.kWhPer100Km), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Image(systemName: "bolt.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(efficiencyTint(summary.kWhPer100Km))
                        }.frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(summary.kWhPer100Km.formatted(.number.precision(.fractionLength(1))))
                                    .font(.system(size: 27, weight: .bold, design: .rounded)).foregroundStyle(CitroenTheme.text).monospacedDigit()
                                Text("kWh / 100 km").font(.caption.bold()).foregroundStyle(CitroenTheme.muted)
                            }
                            Text("Daha düşük tüketim, daha verimli sürüş demek")
                                .font(.caption2).foregroundStyle(CitroenTheme.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(CitroenTheme.divider.opacity(0.6))
                            Capsule().fill(efficiencyTint(summary.kWhPer100Km))
                                .frame(width: max(8, geometry.size.width * min(1, max(0, summary.kWhPer100Km / 12))))
                        }
                    }.frame(height: 6)
                    HStack {
                        Text("Daha verimli")
                        Spacer()
                        Text("Yüksek tüketim")
                    }.font(.system(size: 9, weight: .medium)).foregroundStyle(CitroenTheme.muted)
                }
                HStack(spacing: 9) {
                    efficiencyDetail(icon: "creditcard.fill", value: "\(summary.tlPer100Km.formatted(.number.precision(.fractionLength(0...1)))) TL", title: "100 km tahmini maliyet")
                    efficiencyDetail(icon: "point.topleft.down.to.point.bottomright.curvepath", value: "\(summary.kmPerFullCharge.formatted(.number.precision(.fractionLength(0...1)))) km", title: "Tahmini tam dolu menzil")
                }
                HStack(spacing: 12) {
                    Label("\(summary.tripCount)/\(summary.totalTripCount) rota", systemImage: "map")
                    Label("10 km’de %\(summary.percentPer10Km.formatted(.number.precision(.fractionLength(0...1))))", systemImage: "battery.50percent")
                }.font(.system(size: 10, weight: .medium)).foregroundStyle(CitroenTheme.muted)
                Text("\(summary.measuredTripCount) batarya ölçümlü · \(summary.tripCount - summary.measuredTripCount) geçmiş ortalamadan tahmini · 5 TL/kWh")
                    .font(.system(size: 9)).foregroundStyle(CitroenTheme.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "battery.100percent").font(.system(size: 28)).foregroundStyle(CitroenTheme.brand)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("İlk sürüş ölçümü bekleniyor").font(.subheadline.bold()).foregroundStyle(CitroenTheme.text)
                        Text("Tamamlanan bir rotada mesafe ve batarya değişimi kaydedilince verimlilik ve maliyet burada gösterilir.")
                            .font(.caption).foregroundStyle(CitroenTheme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(CitroenTheme.softSurface, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(LinearGradient(colors: [Color(red: 0.04, green: 0.20, blue: 0.22), CitroenTheme.surface], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(CitroenTheme.brand.opacity(0.18), lineWidth: 1))
        }
    }

    private func espDriveCard(_ can: AndroidGatewayCANTelemetry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("VİTES").font(.caption.bold()).foregroundStyle(CitroenTheme.muted)
                    Text(can.gear ?? "—")
                        .font(.system(size: 48, weight: .bold, design: .rounded).monospacedDigit())
                    Text(can.ready == true ? "READY" : "ARAÇ DURUMU").font(.caption).foregroundStyle(CitroenTheme.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(can.batteryPowerKw.map { String(format: "%+.2f kW", $0) } ?? "— kW")
                        .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                    Text("Batarya güç dengesi").font(.caption).foregroundStyle(CitroenTheme.muted)
                    Text("\(can.batteryPercent.map(String.init) ?? "—")% · \(can.rangeKm.map(String.init) ?? "—") km")
                        .font(.caption.bold()).foregroundStyle(CitroenTheme.brand)
                }
            }
            if let power = can.batteryPowerKw { PowerFlowMeter(powerKw: power) }
            HStack(spacing: 9) {
                infoTile("Sürüş", value: can.sessionTripDistanceKm.map { "\($0.formatted(.number.precision(.fractionLength(1)))) km" } ?? "—", detail: "Bu Android oturumu")
                infoTile("Enerji", value: can.sessionEnergyOutKwh.map { "\($0.formatted(.number.precision(.fractionLength(2)))) kWh" } ?? "—", detail: "Bataryadan çıkış")
            }
            Text("\(gateway.latestIsStale ? "Son alınan BM+ verisi" : "BM+ CAN canlı") · + çekiş/tüketim adayı · − bataryaya giriş/geri kazanım adayı")
                .font(.caption2).foregroundStyle(CitroenTheme.muted)
        }
        .padding(15)
        .background(LinearGradient(colors: [Color(red: 0.04, green: 0.20, blue: 0.22), CitroenTheme.surface], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))
    }

    private func classicChargeCard(_ estimate: ESPClassicChargeEstimate) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("Klasik hesap · son şarj BM+ verisi", systemImage: "function")
                .font(.caption.bold()).foregroundStyle(.orange)
            HStack(spacing: 10) {
                infoTile("Batarya", value: "≈ \(Int(estimate.batteryPercent.rounded()))%", detail: "BM+ şarj verisinden")
                infoTile("Tahmini menzil", value: "≈ \(Int(estimate.rangeKm.rounded())) km", detail: "Klasik SOC hesabı")
            }
            HStack(spacing: 10) {
                infoTile("Kalan şarj", value: estimate.minutesRemaining.map(chargeMinutesText) ?? "—", detail: estimate.isCharging ? "Süre hesabı" : "Şarj tamamlanmış")
                infoTile("Şarj gücü", value: estimate.lastChargePowerKw.map { "\($0.formatted(.number.precision(.fractionLength(1)))) kW" } ?? "—", detail: "BM+’nin son şarj ölçümü")
            }
            Text("Hesap, son şarj kaydındaki batarya yüzdesini kullanır.")
                .font(.caption2).foregroundStyle(CitroenTheme.muted)
            Text("BM+ şarj kaydı: \(estimate.sourceTimestamp)")
                .font(.caption2.monospaced()).foregroundStyle(CitroenTheme.muted)
        }
        .padding(15)
        .background(LinearGradient(colors: [Color(red: 0.22, green: 0.14, blue: 0.04), CitroenTheme.surface], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))
    }

    private func efficiencyTint(_ kWhPer100Km: Double) -> Color {
        kWhPer100Km <= 8.5 ? CitroenTheme.brand : (kWhPer100Km <= 10 ? .orange : CitroenTheme.red)
    }

    private func efficiencyDetail(icon: String, value: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.system(size: 9, weight: .medium)).foregroundStyle(CitroenTheme.muted).lineLimit(1).minimumScaleFactor(0.75)
            Text(value).font(.system(size: 17, weight: .bold, design: .rounded)).foregroundStyle(CitroenTheme.brand).lineLimit(1).minimumScaleFactor(0.75)
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(CitroenTheme.softSurface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var batteryGauge: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(CitroenTheme.blueGrey.opacity(0.22), lineWidth: 5)
                Circle().trim(from: 0, to: CGFloat(displayedBatterySOC ?? 0) / 100)
                    .stroke(CitroenTheme.electric, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "battery.100percent").font(.system(size: 17, weight: .semibold)).foregroundStyle(CitroenTheme.text)
            }.frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                            Text(displayBatteryText).font(.custom("CitroenType-Bold", size: 24)).foregroundStyle(CitroenTheme.brand)
                Text(activeCan == nil ? "Son BM+ kaydı · hesap" : "BM+ CAN batarya")
                    .font(.caption).foregroundStyle(CitroenTheme.muted)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func infoTile(_ title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.custom("CitroenType-Bold", size: 17)).lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .padding(12)
        .background(CitroenTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var carArtwork: some View {
        if let url = Bundle.main.url(forResource: "topolino-green", withExtension: "png", subdirectory: "assets"),
           let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().scaledToFit()
                .padding(.horizontal, 8)
        } else {
            Image(systemName: "car.side.fill")
                .font(.system(size: 68))
                .foregroundStyle(CitroenTheme.brand)
        }
    }

    private func metric(title: String, value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Image(systemName: symbol).foregroundStyle(CitroenTheme.brand)
            Text(value).font(.system(size: 26, weight: .bold, design: .rounded)).minimumScaleFactor(0.7).lineLimit(1)
            Text(title).font(.caption).foregroundStyle(CitroenTheme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChargePage: View {
    @ObservedObject var vehicle: VehicleStore
    @ObservedObject var gateway: AndroidGatewayClient
    @ObservedObject var bm: BMLiveMonitor
    private var direct: BMChargeReading? { chargeTime.direct }
    private var hasLiveCharge: Bool { direct != nil || can != nil }
    private var chargeTime: BMChargeTime {
        BMChargeTime(monitor: bm, relay: can, snapshot: gateway.lastESPChargeSnapshot, estimate: classicCharge, now: max(vehicle.estimateNow, Date()))
    }
    private var charging: Bool? { chargeTime.charging }
    private var can: AndroidGatewayCANTelemetry? { gateway.liveEspCan }
    private var classicCharge: ESPClassicChargeEstimate? { gateway.classicChargeEstimate(at: vehicle.estimateNow) }
    private var hasClassicFallback: Bool { classicCharge != nil }
    private var isOffline: Bool {
        !hasLiveCharge
    }
    private var chargeStatus: String {
        if charging == true { return "Şarj oluyor" }
        if charging == false { return "Şarjda değil" }
        if can?.ready == true { return "Araç hazır" }
        if let classicCharge { return classicCharge.isCharging ? "Son BM+ şarj verisinden hesaplanıyor" : "Son BM+ kaydı" }
        return "BM+ şarj verisi bekleniyor"
    }
    private var displayedChargeTime: String {
        guard let minutes = chargeTime.minutes else { return "—" }
        return minutes == 0 ? "Dolum sonu bekleniyor" : "\(minutes / 60) sa \(minutes % 60) dk"
    }
    private var displayedSOC: Double? { chargeTime.batteryPercent }
    private var displayedRange: Double? { chargeTime.rangeKm }
    var body: some View {
        TestPage(title: "Şarj", subtitle: "Batarya durumunu ve şarj tahminini takip edin") {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 18) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.12), lineWidth: 10)
                        Circle().trim(from: 0, to: CGFloat(min(100, max(0, displayedSOC ?? 0)) / 100))
                            .stroke(AngularGradient(colors: [CitroenTheme.brand, Color(hex: 0x8DF5D5)], center: .center),
                                    style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 2) {
                            Image(systemName: "bolt.fill").font(.caption).foregroundStyle(CitroenTheme.brand)
                            Text(displayedSOC.map { "\(Int($0.rounded()))%" } ?? "—%")
                                .font(.system(size: 25, weight: .bold, design: .rounded))
                            Text(direct?.estimateStart != nil ? "TAHMİN" : (!hasLiveCharge ? "SON ŞARJ" : "BM+ CAN"))
                                .font(.system(size: 9, weight: .bold)).tracking(1.1).foregroundStyle(CitroenTheme.muted)
                        }
                    }.frame(width: 108, height: 108)
                    VStack(alignment: .leading, spacing: 13) {
                        Label(!hasLiveCharge ? (hasClassicFallback ? "Son şarj BM+ verisinden hesap" : "BM+ verisi bekleniyor") : "BM+ CAN canlı", systemImage: isOffline ? "clock" : "dot.radiowaves.left.and.right")
                            .font(.caption.bold()).foregroundStyle(isOffline ? Color.orange : CitroenTheme.brand)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayedRange.map { "≈ \(Int($0.rounded())) km" } ?? "Menzil bekleniyor").font(.title3.bold())
                            Text("Tahmini kalan menzil").font(.caption).foregroundStyle(CitroenTheme.muted)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayedChargeTime).font(.subheadline.bold())
                            Text(chargeTime.isEstimated ? "Doluma kalan süre · tahmin" : "Doluma kalan süre").font(.caption).foregroundStyle(CitroenTheme.muted)
                        }
                    }
                }
                ProgressView(value: min(100, max(0, displayedSOC ?? 0)), total: 100).tint(CitroenTheme.brand)
                HStack(spacing: 8) {
                    Image(systemName: charging == true ? "powerplug.fill" : "battery.0percent")
                    Text(chargeStatus).font(.subheadline.weight(.semibold))
                    Spacer()
                    if isOffline && hasClassicFallback {
                        Text("TAHMİN").font(.caption2.bold()).tracking(1).padding(.horizontal, 9).padding(.vertical, 5).background(.white.opacity(0.1), in: Capsule())
                    }
                }.foregroundStyle(CitroenTheme.brand)
            }
            .padding(20)
            .background {
                RoundedRectangle(cornerRadius: 24)
                    .fill(LinearGradient(colors: [Color(hex: 0x073D3A), CitroenTheme.surface, Color(hex: 0x101A31)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "bolt.fill").font(.system(size: 100, weight: .black)).rotationEffect(.degrees(14))
                            .foregroundStyle(.white.opacity(0.035)).padding(10)
                    }
            }

            TestCard(title: "Durum güncellemesi") {
                HStack(spacing: 10) {
                    Image(systemName: isOffline ? "clock.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isOffline ? .orange : CitroenTheme.brand)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(!hasLiveCharge ? (hasClassicFallback ? "Son şarj sırasında kaydedilen BM+ verisi kullanılıyor" : "BM+ CAN verisi bekleniyor") : "Araçtan güncel BM+ bilgisi alınıyor")
                            .font(.subheadline.bold()).foregroundStyle(CitroenTheme.text)
                        Text((direct?.observedAt ?? can.flatMap { GatewayTimestamp.parse($0.timestamp) })?.formatted(date: .abbreviated, time: .shortened)
                            ?? classicCharge?.sourceTimestamp ?? "Henüz araç verisi alınmadı")
                            .font(.caption).foregroundStyle(CitroenTheme.muted)
                    }
                    Spacer(minLength: 0)
                }
                if let power = direct.map({ $0.powerKw }) ?? can?.chargePowerKw {
                    valueRow("Anlık şarj gücü", value: "\(power.formatted(.number.precision(.fractionLength(1)))) kW")
                }
                if !hasLiveCharge, let power = classicCharge?.lastChargePowerKw {
                    valueRow("Şarj sırasında son BM+ gücü", value: "\(power.formatted(.number.precision(.fractionLength(1)))) kW")
                }
                if isOffline, hasClassicFallback {
                    Text("BM+ canlı değil. Batarya yüzdesi ve kalan süre son şarj kaydından; menzil klasik SOC formülünden hesaplanıyor.")
                        .font(.caption).foregroundStyle(CitroenTheme.muted)
                }
            }
            TestCard(title: "Şarj geçmişi") {
                if vehicle.chargeSessions.isEmpty {
                    Text("Şarj geçmişin burada görünecek. Araçtan yeterli şarj bilgisi alındığında başlangıç ve bitiş saatleri kaydedilir.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(vehicle.chargeSessions.prefix(12)) { session in
                        let sessionIsFresh = session.endedAt == nil &&
                            vehicle.estimateNow.timeIntervalSince(session.lastObservedAt) <= 30
                        let sessionIsEstimated = false
                        let sessionDisplayedEndBattery = session.endBatteryPercent
                        let sessionDisplayedGain: Double? = {
                            guard let start = session.startBatteryPercent,
                                  let end = sessionDisplayedEndBattery else { return nil }
                            return max(0, end - start)
                        }()
                        let sessionIcon = session.endedAt == nil && sessionIsFresh ? "bolt.fill" : "battery.100percent"
                        let sessionTitle: String = {
                            if session.endedAt == nil { return sessionIsFresh ? "Şarj oturumu sürüyor" : "Son şarj kaydı" }
                            return session.endReason ?? "Şarj oturumu sona erdi"
                        }()
                        VStack(alignment: .leading, spacing: 11) {
                            HStack {
                                Image(systemName: sessionIcon)
                                    .font(.system(size: 15, weight: .bold)).foregroundStyle(CitroenTheme.brand)
                                    .frame(width: 34, height: 34).background(CitroenTheme.brand.opacity(0.13), in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sessionTitle).font(.subheadline.bold())
                                    Text(session.startedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(chargeSessionDuration(session, now: vehicle.estimateNow, estimatedCompletionAt: nil)).font(.caption.bold()).foregroundStyle(CitroenTheme.brand)
                                    .padding(.horizontal, 9).padding(.vertical, 6)
                                    .background(CitroenTheme.brand.opacity(0.12), in: Capsule())
                            }
                            HStack(spacing: 0) {
                                chargeTimelinePoint(title: "Takıldı", date: session.startedAt, icon: "powerplug.fill", trailing: false)
                                Rectangle().fill(CitroenTheme.brand.opacity(session.endedAt == nil && sessionIsFresh ? 0.35 : 0.75))
                                    .frame(height: 2).frame(maxWidth: .infinity).padding(.horizontal, 8)
                                if let endedAt = session.endedAt {
                                    let endLabel = session.endReason == "Şarj tamamlandı" ? "Doldu" : "Bitti"
                                    chargeTimelinePoint(title: endLabel, date: endedAt, icon: "checkmark", trailing: true)
                                } else {
                                    VStack(alignment: .trailing, spacing: 4) {
                                        Label(sessionIsFresh ? "Devam ediyor" : "Son gözlem", systemImage: "clock")
                                            .font(.caption.bold()).foregroundStyle(sessionIsFresh ? .orange : CitroenTheme.muted)
                                        Text(sessionIsFresh ? "Araçtan veri geliyor" : "Güncel durum doğrulanmıyor")
                                            .font(.system(size: 9)).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            HStack(spacing: 6) {
                                Text(session.startBatteryPercent.map { "%\(Int($0.rounded()))" } ?? "—")
                                Image(systemName: "arrow.right").font(.caption2)
                                Text(sessionDisplayedEndBattery.map { "\(sessionIsEstimated ? "≈" : "")%\(Int($0.rounded()))" } ?? "—")
                                Text("batarya").foregroundStyle(.secondary)
                                if sessionIsEstimated {
                                    Text("tahmini").foregroundStyle(.orange)
                                }
                                Spacer()
                                if let start = session.startBatteryPercent,
                                   let end = sessionDisplayedEndBattery, end >= start {
                                    let addedRange = estimatedRange(for: end) - estimatedRange(for: start)
                                    Text("+\(addedRange.formatted(.number.precision(.fractionLength(0...1)))) km menzil")
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Menzil artışı bekleniyor").foregroundStyle(.secondary)
                                }
                            }.font(.caption)
                            ProgressView(value: min(100, max(0, sessionDisplayedEndBattery ?? session.startBatteryPercent ?? 0)), total: 100)
                                .tint(CitroenTheme.brand)
                            HStack {
                                Label(sessionDisplayedGain.map { "\(sessionIsEstimated ? "≈" : "+")\(Int($0.rounded()))% batarya artışı\(sessionIsEstimated ? " · tahmini" : "")" } ?? "Batarya artışı ölçülemedi", systemImage: "arrow.up.right")
                                Spacer()
                            }.font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                            if session.id != vehicle.chargeSessions.prefix(12).last?.id { Divider() }
                        }
                        .padding(13)
                        .background {
                            RoundedRectangle(cornerRadius: 15)
                                .fill(LinearGradient(colors: [CitroenTheme.brand.opacity(0.09), CitroenTheme.softSurface], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .overlay(RoundedRectangle(cornerRadius: 15).stroke(CitroenTheme.brand.opacity(0.14), lineWidth: 1))
                        }
                    }
                }
            }
        }
    }
}

private struct AlertsPage: View {
    @ObservedObject var vehicle: VehicleStore
    @ObservedObject var gateway: AndroidGatewayClient
    private var can: AndroidGatewayCANTelemetry? { gateway.latestEspCan }
    private var classicCharge: ESPClassicChargeEstimate? { gateway.classicChargeEstimate(at: vehicle.estimateNow) }
    private var isStale: Bool { can == nil || gateway.latestIsStale || can?.isStale == true }
    private var checks: [(String, String, String)] {
        guard let can, can.canLive != false else { return [] }
        return [
            ("READY", can.ready.map { $0 ? "Hazır" : "Hazır değil" } ?? "Veri yok", "bolt.circle"),
            ("Park freni", can.handbrake.map { $0 ? "Çekili" : "İndirilmiş" } ?? "Veri yok", "parkingsign.circle"),
            ("Çekiş gerilimi", can.voltageV.map { "\($0.formatted(.number.precision(.fractionLength(1)))) V" } ?? "Veri yok", "bolt.fill"),
            ("Sıcaklık 1", can.temperature1C.map { "\($0) °C" } ?? "Veri yok", "thermometer.medium"),
            ("Sıcaklık 2", can.temperature2C.map { "\($0) °C" } ?? "Veri yok", "thermometer.medium")
        ]
    }
    var body: some View {
        TestPage(title: "Araç durumları", subtitle: "BM+ CAN üzerinden gelen anlık durum alanları") {
            TestCard(title: "Bağlantı") {
                Label(isStale ? "Son BM+ kaydı gösteriliyor" : "BM+ CAN canlı", systemImage: isStale ? "clock" : "checkmark.circle.fill")
                    .font(.subheadline.bold()).foregroundStyle(isStale ? .orange : CitroenTheme.brand)
                Text(gateway.status).font(.caption).foregroundStyle(.secondary)
                if let can { valueRow("Son paket", value: GatewayTimestamp.parse(can.timestamp)?.formatted(date: .abbreviated, time: .shortened) ?? can.timestamp) }
            }
            TestCard(title: "BM+ durum alanları") {
                if checks.isEmpty {
                    if let classicCharge {
                        valueRow("Son BM+ kaydı", value: classicCharge.sourceTimestamp)
                        valueRow("Batarya", value: "≈ \(Int(classicCharge.batteryPercent.rounded()))%")
                        valueRow("Tahmini menzil", value: "≈ \(Int(classicCharge.rangeKm.rounded())) km")
                        Text("BM+ canlı değil; bu, son şarj kaydından hesaplanan tahmindir. Üretici arıza kodu değildir.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("BM+ CAN durumu ve yerel klasik kayıt bekleniyor. Firmware arıza kodu göndermiyorsa burada gerçek arıza uyarısı üretilemez.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(Array(checks.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 10) {
                            Image(systemName: item.2).foregroundStyle(CitroenTheme.brand).frame(width: 24)
                            Text(item.0).font(.subheadline)
                            Spacer()
                            Text(item.1).font(.subheadline.bold()).foregroundStyle(CitroenTheme.text)
                        }
                        .padding(12).background(CitroenTheme.softSurface, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            TestCard(title: "Uyarı verisinin sınırı") {
                Text("Bu aktarımda üretici arıza kodları veya gerçek arıza bayrakları yok. READY, park freni, gerilim ve sıcaklık bilgilerini arıza uyarısı gibi göstermiyoruz.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ServicePage: View {
    @ObservedObject var vehicle: VehicleStore
    @ObservedObject var gateway: AndroidGatewayClient
    private var classicCharge: ESPClassicChargeEstimate? { gateway.classicChargeEstimate(at: vehicle.estimateNow) }
    private var odometer: Double? { gateway.liveEspCan?.odometerKm ?? classicCharge?.odometerKm }
    private var remaining: Double? {
        odometer.map { value in let r = value.truncatingRemainder(dividingBy: 20_000); return r < 0.05 ? 0 : 20_000 - r }
    }
    var body: some View {
        TestPage(title: "Servis ve bakım", subtitle: "BM+ CAN kilometre verisine göre yerel bakım hatırlatması") {
            TestCard(title: "Bakım eşiği · 20.000 km") {
                valueRow("Kilometre", value: odometer.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) km\(gateway.liveEspCan == nil && classicCharge != nil ? " · son şarj BM+ kaydı" : "")" } ?? "BM+ verisi bekleniyor")
                valueRow("Kalan", value: remaining.map { $0 == 0 ? "Bakım zamanı" : "\(Int($0)) km" } ?? "—")
                Text("Bu, MyFiat sunucu bakım planı değildir; son BM+ CAN kilometresine göre yerel hatırlatmadır.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Servis ve bakım")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MorePage: View {
    @ObservedObject var vehicle: VehicleStore
    @ObservedObject var gateway: AndroidGatewayClient
    var body: some View {
        NavigationStack {
            List {
                Section("Araç") {
                    NavigationLink { VehicleInfoPage(vehicle: vehicle, gateway: gateway) } label: { Label("Aracım", systemImage: "car.side") }
                    NavigationLink { ParkedLocationPage(vehicle: vehicle, gateway: gateway) } label: { Label("Son park konumu", systemImage: "location") }
                    NavigationLink { AndroidGatewaySettingsPage(client: gateway, vehicle: vehicle) } label: {
                        Label("Android araç telefonu", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
                Section("Bakım ve destek") {
                    NavigationLink { ServicePage(vehicle: vehicle, gateway: gateway) } label: { Label("Servis ve bakım", systemImage: "wrench.and.screwdriver") }
                }
                Section("Kayıtlar ve tanılama") {
                    NavigationLink { TripsPage(vehicle: vehicle, gateway: gateway) } label: { Label("Yolculuklar ve rotalar · \(vehicle.savedTrips.count)", systemImage: "map") }
                    NavigationLink { CANPage(gateway: gateway, vehicle: vehicle) } label: { Label("CAN verileri · BM+", systemImage: "waveform.path.ecg") }
                    NavigationLink { DebugPage(vehicle: vehicle, gateway: gateway) } label: { Label("BM+ tanılama · CAN çerçeveleri", systemImage: "ant +") }
                }
                Section("Yardım") {
                    Link(destination: URL(string: "tel:4442255")!) { Label("Fiat yol yardım · 444 22 55", systemImage: "phone.fill") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CitroenTheme.canvas)
            .navigationTitle("Diğer")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct AndroidGatewaySettingsPage: View {
    @ObservedObject var client: AndroidGatewayClient
    @ObservedObject var vehicle: VehicleStore
    @State private var endpoint: String
    @State private var accessKey: String
    @State private var formError: String?

    init(client: AndroidGatewayClient, vehicle: VehicleStore) {
        self.client = client
        self.vehicle = vehicle
        _endpoint = State(initialValue: client.endpoint)
        _accessKey = State(initialValue: client.accessKey)
    }

    var body: some View {
        Form {
            Section("Cloudflare internet rölesi") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Röle adresi")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(endpoint)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
                SecureField("Android API erişim anahtarı", text: $accessKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Kaydet ve bağlan") {
                    if let error = client.save(accessKey: accessKey) {
                        formError = error
                    } else {
                        formError = nil
                        client.setEnabled(true, vehicle: vehicle)
                    }
                }
                if let formError {
                    Text(formError).font(.caption).foregroundStyle(.orange)
                }
                Toggle("Android verisini kullan", isOn: Binding(
                    get: { client.isEnabled },
                    set: { client.setEnabled($0, vehicle: vehicle) }
                ))
                .disabled(client.endpoint.isEmpty || client.accessKey.isEmpty)
            }

            Section("Araç verisi") {
                Label("BM+ → Android → iOS rölesi", systemImage: "point.3.connected.trianglepath.dotted")
                Text("Araç göstergeleri BM+ CAN verisini Android ağ geçidinden alır.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Bağlantı durumu") {
                let hasFreshVehicleData = client.isReachable && client.latestEspCan != nil &&
                    !client.latestIsStale
                Label(
                    hasFreshVehicleData ? "BM+ CAN · Android’den canlı veri alınıyor" :
                        (client.latestEspCan != nil ? "BM+ CAN · son bilinen veri" :
                            (client.isReachable ? "Röleye ulaşılıyor · BM+ verisi bekleniyor" : "Android rölesi bekleniyor")),
                    systemImage: hasFreshVehicleData ? "checkmark.circle.fill" :
                        (client.latestEspCan != nil ? "clock.arrow.circlepath" : "antenna.radiowaves.left.and.right")
                )
                .foregroundStyle(client.latestIsStale ? Color.orange :
                    (hasFreshVehicleData ? Color.mint : Color.secondary))
                Text(client.status).font(.caption).foregroundStyle(.secondary)
                if let lastFetchAt = client.lastFetchAt {
                    LabeledContent("Son istek", value: lastFetchAt.formatted(date: .omitted, time: .shortened))
                }
                if let can = client.latestEspCan {
                    if can.canLive != false {
                        LabeledContent("Vites", value: can.gear ?? "—")
                        LabeledContent("Batarya", value: can.batteryPercent.map { "\($0)%" } ?? "—")
                        LabeledContent("Kalan menzil", value: can.rangeKm.map { "\($0) km" } ?? "—")
                        LabeledContent("Kilometre", value: can.odometerKm.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) km" } ?? "—")
                    }
                    LabeledContent("Şarj", value: can.charging.map { $0 ? "Şarj oluyor" : "Şarjda değil" } ?? "—")
                    LabeledContent("Doluma kalan", value: can.chargeMinutesRemaining.map { "\($0 / 60) sa \($0 % 60) dk" } ?? "—")
                    LabeledContent("Paket zamanı", value: GatewayTimestamp.parse(can.timestamp)?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                }
                Button("Şimdi yenile") { client.fetchNow(vehicle: vehicle) }
                    .disabled(!client.isEnabled)
            }


            Section("Veri kullanımı") {
                Text("Android, en son gerçek araç paketini internetteki röleye kaydeder. Yeni paket gelmezse iPhone son bilinen değeri gösterir ve eski veriyi canlı diye işaretlemez. Test HEX’leri ayrı bölümde kalır.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Android telefon BM+’dan yeni CAN verisi aldığında bu röleye gönderir; araç çevrimdışıyken son alınan değerler saklanır. Röle adresi otomatik doldurulur. Android’deki erişim anahtarını bir kez girip kaydet; iki telefon farklı internet ağlarında olabilir.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(CitroenTheme.canvas)
        .navigationTitle("Android ağ geçidi")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
    }
}

private struct CANPage: View {
    @ObservedObject var gateway: AndroidGatewayClient
    @ObservedObject var vehicle: VehicleStore

    var body: some View {
        TestPage(title: "CAN verileri", subtitle: "BM+ CAN · Android araç telefonundan canlı aktarım") {
            TestCard(title: "BM+ CAN · tüm araç verileri") {
                HStack(spacing: 8) {
                    Image(systemName: vehicle.gatewayConnected ? "checkmark.circle.fill" : "point.3.connected.trianglepath.dotted")
                        .foregroundStyle(vehicle.gatewayConnected ? CitroenTheme.brand : CitroenTheme.mutedLight)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(vehicle.gatewayConnected ? "Android ağ geçidi bağlı" : gateway.isEnabled ? "Android rölesinden veri bekleniyor" : "Android ağ geçidi kapalı")
                            .font(.subheadline.bold())
                        Text(gateway.status).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                if !gateway.isEnabled {
                    Button { gateway.setEnabled(true, vehicle: vehicle) } label: {
                        Label("BM+ CAN veri bağlantısını etkinleştir", systemImage: "antenna.radiowaves.left.and.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(gateway.accessKey.isEmpty)
                    if gateway.accessKey.isEmpty {
                        NavigationLink {
                            AndroidGatewaySettingsPage(client: gateway, vehicle: vehicle)
                        } label: {
                            Label("Android erişim anahtarını ayarla", systemImage: "key.horizontal")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                if let can = gateway.liveEspCan {
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("VİTES").font(.caption.bold()).foregroundStyle(.secondary)
                            Text(can.gear ?? "—")
                                .font(.system(size: 48, weight: .bold, design: .rounded).monospacedDigit())
                            Text(can.ready == true ? "READY" : "ARAÇ DURUMU").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(can.batteryPercent.map { "\($0)%" } ?? "—%")
                                .font(.system(size: 27, weight: .bold, design: .rounded)).foregroundStyle(CitroenTheme.brand)
                            Text(can.rangeKm.map { "\($0) km menzil" } ?? "Menzil —")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(13)
                    .background(CitroenTheme.softSurface, in: RoundedRectangle(cornerRadius: 14))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 9)], spacing: 9) {
                        if can.canLive != false {
                            canCard("Vites", value: can.gear ?? "—")
                            canCard("READY", value: can.ready.map { $0 ? "Evet" : "Hayır" } ?? "—")
                            canCard("El freni", value: can.handbrake.map { $0 ? "Çekili" : "İndirilmiş" } ?? "—")
                            canCard("Batarya", value: can.batteryPercent.map { "\($0)%" } ?? "—")
                            canCard("Kalan menzil", value: can.rangeKm.map { "\($0) km" } ?? "—")
                            canCard("Kilometre sayacı", value: can.odometerKm.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) km" } ?? "—")
                            canCard("Çekiş gerilimi", value: can.voltageV.map { "\($0.formatted(.number.precision(.fractionLength(1)))) V" } ?? "—")
                            canCard("Çekiş akımı", value: can.currentA.map { "\($0.formatted(.number.precision(.fractionLength(1)))) A" } ?? "—")
                            canCard("12 V akü", value: can.battery12V.map { "\($0.formatted(.number.precision(.fractionLength(1)))) V" } ?? "—")
                            canCard("Sıcaklık 1", value: can.temperature1C.map { "\($0) °C" } ?? "—")
                            canCard("Sıcaklık 2", value: can.temperature2C.map { "\($0) °C" } ?? "—")
                        }
                        canCard("Şarj durumu", value: can.charging.map { $0 ? "Şarj oluyor" : "Şarjda değil" } ?? "—")
                        canCard("Şarj süresi", value: can.chargeMinutesRemaining.map(chargeMinutesText) ?? "—")
                        canCard("Şarj gücü", value: can.chargePowerKw.map { "\($0.formatted(.number.precision(.fractionLength(1)))) kW" } ?? "—")
                        canCard("Batarya akışı · işaret adayı", value: can.batteryPowerKw.map { "\($0.formatted(.number.precision(.fractionLength(2)))) kW" } ?? "—")
                        if can.canLive != false, let power = can.batteryPowerKw {
                            PowerFlowMeter(powerKw: power)
                        }
                    }
                    if can.canLive != false {
                        TestCard(title: "Sürüş oturumu ve enerji") {
                            valueRow("Sürüş mesafesi", value: can.sessionTripDistanceKm.map { "\($0.formatted(.number.precision(.fractionLength(2)))) km" } ?? "—")
                            valueRow("Tahmini sürüş enerjisi", value: can.sessionEstimatedDriveEnergyKwh.map { "\($0.formatted(.number.precision(.fractionLength(3)))) kWh" } ?? "—")
                            valueRow("Tahmini tüketim", value: can.sessionEstimatedConsumptionKwhPer100Km.map { "\($0.formatted(.number.precision(.fractionLength(1)))) kWh/100 km" } ?? "—")
                            valueRow("Enerji çıkışı / bataryaya giriş", value: "\(can.sessionEnergyOutKwh?.formatted(.number.precision(.fractionLength(3))) ?? "—") / \(can.sessionEnergyInKwh?.formatted(.number.precision(.fractionLength(3))) ?? "—") kWh")
                            valueRow("Geri kazanım adayı", value: can.sessionRegenCandidateKwh.map { "\($0.formatted(.number.precision(.fractionLength(3)))) kWh" } ?? "—")
                            Text("Güç işareti: + çekiş/tüketim adayı · − bataryaya giriş/geri kazanım adayı. Bu batarya gücüdür; motor çıkış gücü değildir.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    TestCard(title: "Canlı CAN çerçeveleri · son \(can.canFrames?.count ?? 0)") {
                        valueRow("Toplam alınan", value: can.canFrameCount.map(String.init) ?? "—")
                        valueRow("BM+ çerçeve kanalı", value: can.gattFrameStatus ?? "Durum bilgisi yok")
                        if let frames = can.canFrames, !frames.isEmpty {
                            ForEach(frames) { frame in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(frame.id).font(.caption.bold().monospaced())
                                    Text("DLC \(frame.dlc)").font(.caption2.monospaced()).foregroundStyle(.secondary)
                                    Text(frame.data).font(.caption.monospaced()).textSelection(.enabled)
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 2)
                            }
                        } else {
                            Text("Ham CAN çerçeveleri için BM+’de güncel FDE1/FDE2 BLE firmware’i çalışmalı.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    valueRow("Son CAN paketi", value: GatewayTimestamp.parse(can.timestamp)?.formatted(date: .abbreviated, time: .standard) ?? can.timestamp)
                    valueRow("Veri kaynağı", value: "BM+ CAN · Android ağ geçidi")
                    valueRow("Paket durumu", value: can.isStale == true || gateway.latestIsStale ? "Son bilinen veri · yeni paket bekleniyor" : "Güncel")
                } else if let classicCharge = gateway.classicChargeEstimate(at: vehicle.estimateNow) {
                    TestCard(title: "Klasik hesap · son şarj BM+ kaydı") {
                        valueRow("Şarj BM+ örneği", value: classicCharge.sourceTimestamp)
                        valueRow("Batarya", value: "≈ \(Int(classicCharge.batteryPercent.rounded()))%")
                        valueRow("Tahmini menzil", value: "≈ \(Int(classicCharge.rangeKm.rounded())) km")
                        valueRow("Kalan şarj", value: classicCharge.minutesRemaining.map(chargeMinutesText) ?? "—")
                        valueRow("Şarj sırasında son güç", value: classicCharge.lastChargePowerKw.map { "\($0.formatted(.number.precision(.fractionLength(1)))) kW" } ?? "—")
                        valueRow("Paket gerilimi", value: classicCharge.voltageV.map { "\($0.formatted(.number.precision(.fractionLength(1)))) V" } ?? "—")
                        valueRow("Paket akımı", value: classicCharge.currentA.map { "\($0.formatted(.number.precision(.fractionLength(1)))) A" } ?? "—")
                        valueRow("Kilometre", value: classicCharge.odometerKm.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) km" } ?? "—")
                        Text("BM+ canlı değil. Batarya yüzdesi ve menzil son şarj örneğinden, klasik menzil formülüyle hesaplandı.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("BM+ CAN verisi henüz gelmedi ve klasik yerel kayıt bulunamadı. Android araç telefonunda ağ geçidini başlat; kayıtlı sürüş verisi geldikçe klasik hesap da kullanılabilir.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("CAN verileri")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func canCard(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.system(.title3, design: .rounded).weight(.bold))
                .foregroundStyle(CitroenTheme.brandBright).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }

    private func chargeMinutesText(_ minutes: Int) -> String {
        minutes == 0 ? "Tamamlandı" : "\(minutes / 60) sa \(minutes % 60) dk"
    }

}

private struct DebugPage: View {
    @ObservedObject var vehicle: VehicleStore
    @ObservedObject var gateway: AndroidGatewayClient
    private var can: AndroidGatewayCANTelemetry? { gateway.latestEspCan }
    private var classicCharge: ESPClassicChargeEstimate? { gateway.classicChargeEstimate(at: vehicle.estimateNow) }
    var body: some View {
        TestPage(title: "BM+ tanılama", subtitle: "Android ağ geçidi, canlı CAN alanları ve ham çerçeveler") {
            TestCard(title: "Bağlantı") {
                valueRow("Ağ geçidi", value: gateway.status)
                valueRow("Röle", value: gateway.isReachable ? "Erişilebilir" : "Erişilemiyor")
                valueRow("BM+ CAN", value: can == nil ? "Veri yok" : (gateway.latestIsStale ? "Son kayıt" : "Canlı"))
                valueRow("Son istek", value: gateway.lastFetchAt?.formatted(date: .omitted, time: .standard) ?? "—")
                valueRow("CAN zaman damgası", value: can?.timestamp ?? "—")
            }
            if can == nil, let classicCharge {
                TestCard(title: "Son şarj BM+ örneği · klasik hesap") {
                    valueRow("Örnek zamanı", value: classicCharge.sourceTimestamp)
                    valueRow("Batarya", value: "≈ \(Int(classicCharge.batteryPercent.rounded()))%")
                    valueRow("Klasik menzil", value: "≈ \(Int(classicCharge.rangeKm.rounded())) km")
                    valueRow("Tahmini süre", value: classicCharge.minutesRemaining.map { $0 == 0 ? "Tamamlandı" : "\($0 / 60) sa \($0 % 60) dk" } ?? "—")
                    valueRow("Örnek gerilim / akım", value: "\(classicCharge.voltageV?.formatted(.number.precision(.fractionLength(1))) ?? "—") V / \(classicCharge.currentA?.formatted(.number.precision(.fractionLength(1))) ?? "—") A")
                }
            }
            TestCard(title: "Ham CAN") {
                valueRow("Toplam çerçeve", value: can?.canFrameCount.map(String.init) ?? "—")
                valueRow("Çerçeve kanalı", value: can?.gattFrameStatus ?? "—")
                if let frames = can?.canFrames, !frames.isEmpty {
                    ForEach(frames) { frame in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(frame.id).font(.caption.bold().monospaced())
                                Text("DLC \(frame.dlc)").font(.caption2.monospaced()).foregroundStyle(.secondary)
                                if frame.extended == true { Text("EXT").font(.caption2.bold()).foregroundStyle(CitroenTheme.brand) }
                                Spacer()
                                Text(frame.timestamp ?? "").font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                            Text(frame.data).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                        Divider()
                    }
                } else {
                    Text("Ham çerçeve yok. BM+ firmware’inin FDE1/FDE2 çerçeve yayınını açtığını doğrula.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ParkedLocationPage: View {
    @ObservedObject var vehicle: VehicleStore
    @ObservedObject var gateway: AndroidGatewayClient
    var body: some View {
        TestPage(title: "Araç konumu", subtitle: "Android telefonun kaydettiği son park noktası") {
            TestCard(title: "Son park") {
                HStack {
                    Text(gateway.routeHistoryStatus).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Yenile") { gateway.refreshRouteHistoryNow() }
                        .disabled(!gateway.isEnabled || gateway.accessKey.isEmpty)
                }
                if let point = vehicle.lastParkedLocation {
                    valueRow("Koordinat", value: String(format: "%.5f, %.5f", point.latitude, point.longitude))
                    valueRow("GPS doğruluğu", value: "±\(Int(point.horizontalAccuracyMeters.rounded())) m")
                    valueRow("Park zamanı", value: vehicle.lastParkedAt?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                    TripRoutePreview(points: [point])
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay(alignment: .topLeading) {
                            Label("Son park noktası", systemImage: "mappin.and.ellipse")
                                .font(.caption.bold()).padding(8)
                                .background(.ultraThinMaterial, in: Capsule()).padding(10)
                        }
                    if let url = URL(string: "https://maps.apple.com/?ll=\(point.latitude),\(point.longitude)") {
                        Link(destination: url) {
                            Label("Harita’da yol tarifi al", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                                .font(.subheadline.bold()).frame(maxWidth: .infinity).padding(12)
                                .background(CitroenTheme.brand.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                } else {
                    Text("Park noktası alınmadı. Android’de rota kaydını açıp son park konumunu eşitle; ardından Yenile’ye bas.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Araç konumu")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TripsPage: View {
    @ObservedObject var vehicle: VehicleStore
    @ObservedObject var gateway: AndroidGatewayClient
    @State private var tripToDelete: VehicleTrip?
    private var trips: [VehicleTrip] { vehicle.savedTrips.sorted { $0.startedAt > $1.startedAt } }
    private var totalDistance: Double {
        trips.compactMap(tripDistanceValue).reduce(0, +)
    }

    var body: some View {
        let historicalRate = chargeEfficiencySummary(for: trips)?.kWhPer100Km
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Yolculukların").font(.custom("CitroenType-Bold", size: 26)).foregroundStyle(CitroenTheme.text)
                    Text("Sürüşlerin ve rotaların burada saklanır.").font(.subheadline).foregroundStyle(CitroenTheme.muted)
                    HStack(spacing: 10) {
                        Text(gateway.routeHistoryStatus)
                            .font(.caption)
                            .foregroundStyle(CitroenTheme.muted)
                        Spacer(minLength: 0)
                        Button {
                            gateway.refreshRouteHistoryNow()
                        } label: {
                            Label("Yenile", systemImage: "arrow.clockwise")
                                .font(.caption.bold())
                        }
                        .disabled(!gateway.isEnabled || gateway.accessKey.isEmpty)
                    }
                }
                HStack(spacing: 10) {
                    routeOverviewMetric(icon: "point.topleft.down.to.point.bottomright.curvepath", value: "\(trips.count)", title: "Kayıtlı yolculuk")
                    routeOverviewMetric(icon: "map.fill", value: totalDistance > 0 ? "\(totalDistance.formatted(.number.precision(.fractionLength(0...1)))) km" : "—", title: "Toplam mesafe")
                }
                if trips.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "map.circle.fill").font(.system(size: 52)).foregroundStyle(CitroenTheme.brand)
                        Text("İlk rotan burada görünecek").font(.headline).foregroundStyle(CitroenTheme.text)
                        Text("Android’de rota kaydını açıp araçla sürüş yaptıktan sonra burada Yenile’ye bas. Son park konumu da Android’den eşitlenir.")
                            .font(.subheadline).foregroundStyle(CitroenTheme.muted).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(22)
                    .background(CitroenTheme.surface, in: RoundedRectangle(cornerRadius: 20))
                } else {
                    ForEach(trips) { trip in
                        tripCard(trip, historicalRate: historicalRate)
                    }
                }
            }
            .padding(18)
        }
        .background(CitroenTheme.canvas)
        .navigationTitle("Yolculuklar")
        .navigationBarTitleDisplayMode(.inline)
        .task { gateway.refreshRouteHistoryNow() }
        .confirmationDialog("Yolculuk iPhone’da gizlensin mi?", isPresented: Binding(
            get: { tripToDelete != nil },
            set: { if !$0 { tripToDelete = nil } }
        ), titleVisibility: .visible) {
            Button("iPhone’da gizle", role: .destructive) {
                if let tripToDelete { vehicle.deleteSavedTrip(id: tripToDelete.id) }
                tripToDelete = nil
            }
            Button("Vazgeç", role: .cancel) { tripToDelete = nil }
        } message: {
            Text("Araç telefonundaki rota kaydı korunur.")
        }
    }

    private func routeOverviewMetric(icon: String, value: String, title: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(CitroenTheme.brand)
                .frame(width: 38, height: 38).background(CitroenTheme.brand.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.system(size: 17, weight: .bold, design: .rounded)).foregroundStyle(CitroenTheme.text).lineLimit(1).minimumScaleFactor(0.75)
                Text(title).font(.caption2).foregroundStyle(CitroenTheme.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(11).frame(maxWidth: .infinity, alignment: .leading)
        .background(CitroenTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private func tripCard(_ trip: VehicleTrip, historicalRate: Double?) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(trip.startedAt.formatted(date: .complete, time: .shortened))
                        .font(.subheadline.bold()).foregroundStyle(CitroenTheme.text)
                    Text(trip.endedAt.map { "Bitti · \($0.formatted(date: .omitted, time: .shortened))" } ?? "Yolculuk devam ediyor")
                        .font(.caption).foregroundStyle(CitroenTheme.muted)
                }
                Spacer()
                Button {
                    tripToDelete = trip
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CitroenTheme.muted)
                        .frame(width: 34, height: 34)
                        .background(CitroenTheme.softSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Bu yolculuğu iPhone’da gizle")
                Label(trip.endedAt == nil ? "Devam ediyor" : "Tamamlandı", systemImage: trip.endedAt == nil ? "car.side" : "checkmark.circle.fill")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(CitroenTheme.brand)
                    .padding(.horizontal, 9).padding(.vertical, 6).background(CitroenTheme.brand.opacity(0.12), in: Capsule())
            }
            if let first = trip.points.first, let last = trip.points.last {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Başlangıç", systemImage: "circle.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(CitroenTheme.muted)
                        Text(coordinateText(first)).font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(CitroenTheme.text).lineLimit(1).minimumScaleFactor(0.75)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right").font(.caption.bold()).foregroundStyle(CitroenTheme.brand)
                    VStack(alignment: .trailing, spacing: 3) {
                        Label("Varış", systemImage: "mappin.and.ellipse").font(.system(size: 9, weight: .semibold)).foregroundStyle(CitroenTheme.muted)
                        Text(coordinateText(last)).font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(CitroenTheme.text).lineLimit(1).minimumScaleFactor(0.75)
                    }.frame(maxWidth: .infinity, alignment: .trailing)
                }
                TripRoutePreview(points: trip.points)
                    .frame(height: 180).clipShape(RoundedRectangle(cornerRadius: 14))
                    if trip.points.count > 1,
                       let url = URL(string: "https://maps.apple.com/?saddr=\(first.latitude),\(first.longitude)&daddr=\(last.latitude),\(last.longitude)") {
                        Link(destination: url) {
                            Label("Rotayı haritada aç", systemImage: "arrow.up.right.square.fill")
                                .font(.caption.bold()).frame(maxWidth: .infinity).padding(11)
                                .background(CitroenTheme.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        }.tint(CitroenTheme.brand)
                    }
            } else {
                Label("Bu yolculukta konum kaydı alınmamış.", systemImage: "location.slash")
                    .font(.caption).foregroundStyle(CitroenTheme.muted)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(CitroenTheme.softSurface, in: RoundedRectangle(cornerRadius: 12))
            }
            TripStatsGrid(trip: trip, historicalRate: historicalRate)
            TripBatteryBars(start: trip.startBatteryPercent, end: trip.endBatteryPercent)
        }
        .padding(15).background {
            RoundedRectangle(cornerRadius: 20)
                .fill(LinearGradient(colors: [Color(red: 0.08, green: 0.16, blue: 0.23), CitroenTheme.surface], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(CitroenTheme.brand.opacity(0.12), lineWidth: 1))
        }
    }
}

private func tripDistanceValue(_ trip: VehicleTrip) -> Double? {
    if let start = trip.startOdometerKm, let end = trip.endOdometerKm, end > start { return end - start }
    let gps = tripDistanceKm(trip.points)
    return gps > 0 ? gps : nil
}

private struct TripStatsGrid: View {
    let trip: VehicleTrip
    let historicalRate: Double?

    private var distance: Double? { tripDistanceValue(trip) }
    private var batteryUsed: Double? { tripBatteryUse(trip) }
    private var energyUsedKWh: Double? {
        if let batteryUsed { return batteryUsed / 100 * topolinoBatteryCapacityKWh }
        guard let distance, let historicalRate else { return nil }
        return distance * historicalRate / 100
    }
    private var estimateSource: String {
        batteryUsed == nil ? "Sürüş ortalaması" : "Batarya farkı"
    }
    private var routeCostTL: Double? {
        energyUsedKWh.map { $0 * homeElectricityPricePerKWh }
    }
    private var costPer100Km: Double? {
        guard let distance, distance > 0, let routeCostTL else { return nil }
        return routeCostTL / distance * 100
    }
    private var efficiencyLabel: String? {
        guard let distance, distance > 0, let energyUsedKWh else { return nil }
        return efficiencyRating(energyUsedKWh / distance * 100)
    }
    private func number(_ value: Double?) -> String {
        value.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "—"
    }
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)], spacing: 7) {
            stat("Başlangıç", value: number(trip.startOdometerKm), unit: trip.startOdometerKm == nil ? "Sayaç verisi yok" : "km sayacı")
            stat("Bitiş", value: number(trip.endOdometerKm), unit: trip.endOdometerKm == nil ? "Sayaç verisi yok" : "km sayacı")
            stat("Mesafe", value: number(distance), unit: distance == nil ? "Mesafe verisi yok" : "km")
            stat("İlk batarya", value: trip.startBatteryPercent.map { "%\(Int($0.rounded()))" } ?? "—", unit: "")
            stat("Son batarya", value: trip.endBatteryPercent.map { "%\(Int($0.rounded()))" } ?? "—", unit: "")
            stat("Süre", value: tripDuration(trip), unit: "")
            stat("Enerji tüketimi", value: number(energyUsedKWh), unit: energyUsedKWh == nil ? "Tüketim verisi yok" : "kWh · " + estimateSource)
            stat("Yolculuk maliyeti", value: routeCostTL.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) TL" } ?? "—", unit: "tahmini")
            stat("100 km maliyeti", value: costPer100Km.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) TL" } ?? "—", unit: costPer100Km == nil ? "Ölçüm bekleniyor" : batteryUsed == nil ? "Sürüş ortalaması" : efficiencyLabel ?? "Tahmini")
        }
        .accessibilityElement(children: .contain)
    }
    private func stat(_ title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 9, weight: .semibold)).foregroundStyle(CitroenTheme.muted).lineLimit(1).minimumScaleFactor(0.72)
            Text(value).font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(CitroenTheme.text).lineLimit(1).minimumScaleFactor(0.7)
            if !unit.isEmpty { Text(unit).font(.system(size: 9, weight: .medium)).foregroundStyle(CitroenTheme.muted).lineLimit(1).minimumScaleFactor(0.7) }
        }
        .frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(CitroenTheme.softSurface, in: RoundedRectangle(cornerRadius: 10))
    }
}

private func coordinateText(_ point: TripLocationPoint) -> String {
    String(format: "%.5f, %.5f", point.latitude, point.longitude)
}

private func tripDuration(_ trip: VehicleTrip) -> String {
    let seconds = max(0, (trip.endedAt ?? .now).timeIntervalSince(trip.startedAt))
    let minutes = Int(seconds / 60)
    let hours = minutes / 60
    return hours > 0 ? "\(hours) sa \(minutes % 60) dk" : "\(minutes) dk"
}

private func chargeSessionDuration(_ session: ChargeSession, now: Date = .now,
                                  estimatedCompletionAt: Date? = nil) -> String {
    let isFresh = now.timeIntervalSince(session.lastObservedAt) <= 30
    let activeEnd = estimatedCompletionAt.map { min(now, $0) } ?? (isFresh ? now : session.lastObservedAt)
    let end = session.endedAt ?? activeEnd
    let minutes = max(0, Int(end.timeIntervalSince(session.startedAt) / 60))
    return minutes >= 60 ? "\(minutes / 60) sa \(minutes % 60) dk" : "\(minutes) dk"
}

private func estimatedRange(for batteryPercent: Double) -> Double {
    max(0, 18 + (batteryPercent - 27) * (11.0 / 14.0))
}

private func chargeBatteryGain(_ session: ChargeSession) -> Double? {
    guard let start = session.startBatteryPercent, let end = session.endBatteryPercent else { return nil }
    return max(0, end - start)
}

private func chargeTimelinePoint(title: String, date: Date, icon: String, trailing: Bool) -> some View {
    VStack(alignment: trailing ? .trailing : .leading, spacing: 4) {
        Label(title, systemImage: icon).font(.caption.bold()).foregroundStyle(CitroenTheme.brand)
        Text(date.formatted(date: .omitted, time: .shortened)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
    }.fixedSize(horizontal: true, vertical: false)
}

private struct TripBatteryBars: View {
    let start: Double?
    let end: Double?
    private let segments = 6

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(0..<segments, id: \.self) { index in
                    Capsule().fill(segmentColor(index)).frame(height: 7)
                }
            }
            .accessibilityLabel("Varış batarya seviyesi \(end.map { "yüzde \(Int($0.rounded()))" } ?? "bilinmiyor")")
            if start != nil || end != nil {
                Text("\(batteryLabel(start)) → \(batteryLabel(end))")
                    .font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
            } else {
                Text("Batarya ölçümü yok").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func batteryLabel(_ value: Double?) -> String {
        value.map { "%\(Int($0.rounded()))" } ?? "—"
    }

    private func segmentColor(_ index: Int) -> Color {
        guard let end else { return CitroenTheme.divider }
        let filled = Int(ceil(min(100, max(0, end)) / 100 * Double(segments)))
        guard index < filled else { return CitroenTheme.divider }
        return end <= 20 ? CitroenTheme.red : CitroenTheme.brand
    }
}

private struct ChargeEfficiencySummary {
    let kmPerFullCharge: Double
    let percentPer10Km: Double
    let kWhPer100Km: Double
    let tlPer100Km: Double
    let efficiencyLabel: String
    let tripCount: Int
    let totalTripCount: Int
    let measuredTripCount: Int
}

private func chargeEfficiencySummary(for trips: [VehicleTrip]) -> ChargeEfficiencySummary? {
    let completed = trips.filter { $0.endedAt != nil }
    let routes = completed.compactMap { trip -> (distance: Double, percent: Double?)? in
        guard let distance = tripDistanceValue(trip), distance.isFinite, distance > 0 else { return nil }
        return (distance, tripBatteryUse(trip))
    }
    // Very short trips can distort the baseline because battery level is rounded.
    let measuredRates = routes.compactMap { route -> Double? in
        guard route.distance > 0.05, let percent = route.percent else { return nil }
        return percent / route.distance * 100
    }
    guard !measuredRates.isEmpty else { return nil }
    let baseline = measuredRates.reduce(0, +) / Double(measuredRates.count)
    let rates = routes.map { route -> Double in
        guard route.distance > 0.05, let percent = route.percent else { return baseline }
        return percent / route.distance * 100
    }
    let percentPer100Km = rates.reduce(0, +) / Double(rates.count)
    let kWhPer100Km = percentPer100Km * topolinoBatteryCapacityKWh / 100
    return ChargeEfficiencySummary(kmPerFullCharge: 10_000 / percentPer100Km,
                                   percentPer10Km: percentPer100Km / 10,
                                   kWhPer100Km: kWhPer100Km,
                                   tlPer100Km: kWhPer100Km * homeElectricityPricePerKWh,
                                   efficiencyLabel: efficiencyRating(kWhPer100Km),
                                   tripCount: rates.count,
                                   totalTripCount: completed.count,
                                   measuredTripCount: measuredRates.count)
}

private func tripBatteryUse(_ trip: VehicleTrip) -> Double? {
    guard let start = trip.startBatteryPercent, let end = trip.endBatteryPercent,
          start > end, start <= 100, end >= 0 else { return nil }
    return start - end
}

private let topolinoBatteryCapacityKWh = 5.4
private let homeElectricityPricePerKWh = 5.0

private func efficiencyRating(_ kWhPer100Km: Double) -> String {
    if kWhPer100Km <= 7.2 { return "Çok verimli" }
    if kWhPer100Km <= 8.5 { return "Verimli" }
    if kWhPer100Km <= 10 { return "İyi" }
    return "Yüksek tüketim"
}

private func tripDistanceKm(_ points: [TripLocationPoint]) -> Double {
    guard points.count > 1 else { return 0 }
    return zip(points, points.dropFirst()).reduce(0.0) { total, pair in
        let distance = CLLocation(latitude: pair.0.latitude, longitude: pair.0.longitude)
            .distance(from: CLLocation(latitude: pair.1.latitude, longitude: pair.1.longitude))
        return total + (distance < 1000 ? distance : 0)
    } / 1000
}

private struct TripRoutePreview: View {
    let points: [TripLocationPoint]
    var body: some View {
        Group {
            if #available(iOS 17.0, *) { modernMap }
            else { canvasRoute }
        }
    }

    @available(iOS 17.0, *)
    private var modernMap: some View {
        let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let displayCoordinates = smoothedRouteCoordinates(points)
        let center = coordinates.first ?? CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let minLat = displayCoordinates.map(\.latitude).min() ?? center.latitude
        let maxLat = displayCoordinates.map(\.latitude).max() ?? center.latitude
        let minLon = displayCoordinates.map(\.longitude).min() ?? center.longitude
        let maxLon = displayCoordinates.map(\.longitude).max() ?? center.longitude
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(0.003, (maxLat - minLat) * 1.5),
                                  longitudeDelta: max(0.003, (maxLon - minLon) * 1.5))
        )
        return Map(initialPosition: .region(region)) {
            if coordinates.count > 1 {
                MapPolyline(coordinates: displayCoordinates).stroke(Color.mint, lineWidth: 4)
                Annotation("Başlangıç", coordinate: coordinates[0]) {
                    Circle().fill(.white).frame(width: 11, height: 11).overlay(Circle().stroke(Color.mint, lineWidth: 2))
                }
                Annotation("Varış", coordinate: coordinates[coordinates.count - 1]) {
                    Circle().fill(Color.mint).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 2))
                }
            } else if let point = coordinates.first {
                Annotation("Kayıtlı GPS noktası", coordinate: point) {
                    Circle().fill(Color.mint).frame(width: 13, height: 13).overlay(Circle().stroke(.white, lineWidth: 2))
                }
            }
        }
        .mapStyle(.standard(elevation: .flat))
        .mapControlVisibility(.hidden)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel("GPS rotası harita üzerinde")
    }

    private var canvasRoute: some View {
        Canvas { context, size in
            guard !points.isEmpty,
                  let minLat = points.map(\.latitude).min(), let maxLat = points.map(\.latitude).max(),
                  let minLon = points.map(\.longitude).min(), let maxLon = points.map(\.longitude).max() else { return }
            let latSpan = max(maxLat - minLat, 0.00001)
            let lonSpan = max(maxLon - minLon, 0.00001)
            let pad: CGFloat = 16
            let rect = CGRect(x: pad, y: pad, width: max(1, size.width - 2 * pad), height: max(1, size.height - 2 * pad))
            let coordinates = smoothedRouteCoordinates(points).map { point in
                CGPoint(x: rect.minX + CGFloat((point.longitude - minLon) / lonSpan) * rect.width,
                        y: rect.maxY - CGFloat((point.latitude - minLat) / latSpan) * rect.height)
            }
            var path = Path()
            path.move(to: coordinates[0])
            for point in coordinates.dropFirst() { path.addLine(to: point) }
            context.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 14),
                         with: .color(Color(red: 0.08, green: 0.13, blue: 0.22)))
            context.stroke(path, with: .color(Color.mint), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            for (index, point) in [coordinates.first, coordinates.last].compactMap({ $0 }).enumerated() {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)),
                             with: .color(index == 0 ? .white : Color.mint))
            }
        }
        .accessibilityLabel("GPS rota çizgisi · \(points.count) nokta")
    }
}

// Smooth only the rendered path; stored GPS points and trip-distance calculations remain unchanged.
private func smoothedRouteCoordinates(_ points: [TripLocationPoint]) -> [CLLocationCoordinate2D] {
    let source = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    guard source.count > 2 else { return source }

    var smoothed = source
    for _ in 0..<3 {
        var next = [smoothed[0]]
        next.reserveCapacity(smoothed.count * 2)
        for (start, end) in zip(smoothed, smoothed.dropFirst()) {
            next.append(CLLocationCoordinate2D(
                latitude: start.latitude * 0.75 + end.latitude * 0.25,
                longitude: start.longitude * 0.75 + end.longitude * 0.25
            ))
            next.append(CLLocationCoordinate2D(
                latitude: start.latitude * 0.25 + end.latitude * 0.75,
                longitude: start.longitude * 0.25 + end.longitude * 0.75
            ))
        }
        next.append(smoothed[smoothed.count - 1])
        smoothed = next
    }
    return smoothed
}

private struct VehicleInfoPage: View {
    @ObservedObject var vehicle: VehicleStore
    @ObservedObject var gateway: AndroidGatewayClient
    private var can: AndroidGatewayCANTelemetry? { gateway.liveEspCan }
    private var classicCharge: ESPClassicChargeEstimate? { gateway.classicChargeEstimate(at: vehicle.estimateNow) }
    var body: some View {
        TestPage(title: "Belgeler", subtitle: "BM+ CAN araç bilgileri ve ağ geçidi durumu") {
            TestCard(title: "Araç teknik bilgileri") {
                valueRow("Model", value: "Topolino")
                valueRow("Kilometre sayacı", value: (can?.odometerKm ?? classicCharge?.odometerKm).map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) km\(can == nil && classicCharge != nil ? " · son şarj BM+ kaydı" : "")" } ?? "Veri bekleniyor")
                valueRow("Batarya", value: can?.batteryPercent.map { "\($0)%" } ?? classicCharge.map { "≈ \(Int($0.batteryPercent.rounded()))%" } ?? "Veri bekleniyor")
                valueRow("Kalan menzil", value: can?.rangeKm.map { "\($0) km" } ?? classicCharge.map { "≈ \(Int($0.rangeKm.rounded())) km" } ?? "Veri bekleniyor")
                valueRow("Vites", value: can?.gear ?? "Veri bekleniyor")
                valueRow("Son araç verisi", value: can?.timestamp ?? classicCharge?.sourceTimestamp ?? "Henüz kayıt yok")
            }
            TestCard(title: "Araç bağlantısı") {
                valueRow("Durum", value: can != nil ? "BM+ CAN canlı · Android ağ geçidi" : classicCharge != nil ? "Son BM+ kaydı · klasik hesap" : "BM+ verisi bekleniyor")
                Text(gateway.status).font(.subheadline).foregroundStyle(.secondary)
            }
            TestCard(title: "Yol yardım") {
                Link(destination: URL(string: "tel:4442255")!) {
                    Label("Fiat yol yardım · 444 22 55", systemImage: "phone.fill")
                }
            }
        }
    }
}
private struct TestPage<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.custom("CitroenType-Bold", size: 24))
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                content
            }.padding(18)
        }
        .background(CitroenTheme.canvas)
    }
}

private struct TestCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CitroenTheme.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct PowerFlowMeter: View {
    let powerKw: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("ANLIK GÜÇ DENGESİ").font(.caption.bold()).foregroundStyle(CitroenTheme.muted)
                Spacer()
                Text("\(powerKw.formatted(.number.precision(.fractionLength(2)))) kW")
                    .font(.system(.callout, design: .rounded).bold()).monospacedDigit()
            }
            HStack {
                Text("−\nGeri kazanım").font(.caption2.bold()).multilineTextAlignment(.center).foregroundStyle(.blue)
                GeometryReader { geometry in
                    let middle = geometry.size.width / 2
                    let barWidth = max(3, min(middle - 2, abs(powerKw) / 15 * (middle - 2)))
                    ZStack {
                        Capsule().fill(Color.secondary.opacity(0.22)).frame(height: 6)
                        Rectangle().fill(powerKw < 0 ? Color.blue : Color.teal)
                            .frame(width: barWidth, height: 8)
                            .position(x: middle + (powerKw < 0 ? -barWidth / 2 : barWidth / 2), y: geometry.size.height / 2)
                        Rectangle().fill(Color.primary.opacity(0.7)).frame(width: 2, height: 14)
                            .position(x: middle, y: geometry.size.height / 2)
                    }
                }
                .frame(height: 18)
                Text("+\nÇekiş").font(.caption2.bold()).multilineTextAlignment(.center).foregroundStyle(.teal)
            }
            Text("+ çekiş/tüketim adayı · − bataryaya giriş/geri kazanım adayı. Bu, motor çıkışı değil batarya gücüdür.")
                .font(.caption2).foregroundStyle(CitroenTheme.muted)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Anlık güç dengesi \(powerKw.formatted(.number.precision(.fractionLength(2)))) kilovat. Artı çekiş adayı, eksi bataryaya giriş ve geri kazanım adayı.")
    }
}

private func valueRow(_ title: String, value: String) -> some View {
    HStack {
        Text(title).foregroundStyle(.secondary)
        Spacer(minLength: 8)
        Text(value).multilineTextAlignment(.trailing).fontWeight(.medium)
    }
    .font(.subheadline)
    .padding(.vertical, 3)
}

private extension View {
    func cardStyle() -> some View {
        background(CitroenTheme.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct BMDashboardPage: View {
    @ObservedObject var monitor: BMLiveMonitor
    @ObservedObject var gateway: AndroidGatewayClient
    @State private var confirmParked = false
    @State private var showRawFrames = false

    private var values: [String: String] { Dictionary(uniqueKeysWithValues: monitor.metrics) }
    private let vehicleFields: [(String, String)] = [
        ("Batarya doluluğu", "Batarya"), ("Menzil", "Menzil"), ("Vites", "Vites"),
        ("Kilometre sayacı", "Kilometre"), ("Batarya gerilimi", "Batarya gerilimi · ham"),
        ("Batarya akımı", "Batarya akımı · ham"), ("Batarya gücü · yumuşatılmış", "Batarya gücü"),
        ("12 V akü", "12 V akü"), ("Batarya sıcaklığı 1", "Batarya sıcaklığı 1"),
        ("Batarya sıcaklığı 2", "Batarya sıcaklığı 2"),
        ("Kalan şarj süresi", "Doluma kalan süre · Topolino aday"),
        ("Araç hazır", "Araç hazır"), ("Park freni", "Park freni")
    ]
    private let tripFields: [(String, String)] = [
        ("Sürüş mesafesi", "Sürüş mesafesi"), ("Azami hız", "Sürüş azami hızı"),
        ("Ortalama hız · hareket", "Sürüş ortalama hızı"),
        ("Kullanılan enerji · tahmini", "Sürüşte kullanılan enerji · tahmini"),
        ("Tüketim · tahmini", "Sürüş tüketimi · tahmini")
    ]
    private let diagnostics: [(String, String)] = [
        ("Gerilim · 3 örnek ortalaması", "Batarya gerilimi · 3 örnek ortalaması"),
        ("Akım · 3 örnek ortalaması", "Batarya akımı · 3 örnek ortalaması"),
        ("Hız · 5 örnek medyanı", "Hız · 5 örnek medyanı"),
        ("Hız örneği sayısı", "Hız · örnek sayısı"),
        ("Son hız mesajı aralığı", "Hız mesaj aralığı · son"),
        ("Hız mesaj sıklığı", "Hız mesaj sıklığı · 30 örnek ort."),
        ("En uzun hız aralığı", "Hız mesaj aralığı · en uzun"),
        ("Şarj süresi · DBC ham", "Şarj zamanı · DBC little-endian ham")
    ]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            TestPage(title: "BM+ OBD", subtitle: "Topolino CAN · Doğrudan Bluetooth bağlantısı") {
                connectionCard
                TestCard(title: "Rota ve park") {
                    Text("Rota ve son park konumu araçtaki Android telefonun GPS’inden alınır.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(gateway.routeHistoryStatus).font(.caption).foregroundStyle(.secondary)
                    Button("Android rotalarını yenile") { gateway.refreshRouteHistoryNow() }
                        .buttonStyle(.bordered)
                }
                TestCard(title: "Hız") {
                    HStack(alignment: .firstTextBaseline) {
                        Text(values["Hız · son CAN örneği"] ?? "— km/sa")
                            .font(.system(size: 38, weight: .bold, design: .rounded)).monospacedDigit()
                        Spacer()
                        Text(ageLabel("Hız · son CAN örneği", now: timeline.date, limit: 2))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let interval = monitor.speedIntervalMilliseconds {
                        Text("Son mesaj aralığı \((interval / 1000).formatted(.number.precision(.fractionLength(2)))) sn")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                TestCard(title: "Güç dengesi") {
                    if let text = values["Batarya gücü · tüketim işaret adayı"],
                       let power = Double(text.replacingOccurrences(of: " kW", with: "")) {
                        PowerFlowMeter(powerKw: power)
                        Text(ageLabel("Batarya gücü · tüketim işaret adayı", now: timeline.date, limit: 4))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Batarya gerilimi ve akımı bekleniyor").foregroundStyle(.secondary)
                    }
                    valueRow("Enerji çıkışı · tahmini", value: values["Enerji çıkışı · oturum tahmini"] ?? "— kWh")
                    valueRow("Enerji girişi · tahmini", value: values["Enerji girişi · oturum tahmini"] ?? "— kWh")
                    valueRow("Rejenerasyon adayı", value: values["Rejenerasyon · Wh"] ?? "— Wh")
                    if let flow = values["Enerji akış yorumu"] {
                        Text(flow).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Enerji ve mesaj aralıkları iPhone’un BLE alım zamanına göre hesaplanır.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                TestCard(title: "Araç ve batarya") {
                    valueRow("Şasi numarası (VIN)", value: monitor.vehicleVIN ?? "—")
                        .textSelection(.enabled)
                    if monitor.bmWatching && monitor.bmReceiveMode == .speedAndPower {
                        Text("VIN, vites ve menzil Tüm CAN modunda okunur.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    metricRows(vehicleFields, now: timeline.date)
                }
                TestCard(title: "Sürüş özeti") { metricRows(tripFields) }
                TestCard(title: "Örnekleme") {
                    DisclosureGroup("Bağlantı ve örnek ayrıntıları") { metricRows(diagnostics).padding(.top, 8) }
                }
                rawCard
            }
        }
        .confirmationDialog("Araç park halinde mi?", isPresented: $confirmParked, titleVisibility: .visible) {
            Button("Park halinde · Tüm CAN") { monitor.connectBM(mode: .all) }
            Button("Park halinde · Hız + güç") { monitor.connectBM(mode: .speedAndPower) }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            Text("Tüm CAN vites, menzil ve VIN’i de okur. Hız + güç yalnızca 0x580 ve 0x581 çerçevelerini alır.")
        }
    }

    private var connectionCard: some View {
        TestCard(title: "Bağlantı") {
            Text(monitor.status).font(.subheadline).foregroundStyle(.secondary)
            if monitor.bmWatching {
                Text(monitor.bmReceiveMode == .all ? "Tüm CAN" : "Hız + güç")
                    .font(.caption.bold()).foregroundStyle(CitroenTheme.brand)
                ForEach(Array(monitor.adapters.enumerated()), id: \.element.id) { index, adapter in
                    Button {
                        monitor.chooseAdapter(adapter.id)
                    } label: {
                        Label("\(adapter.name) · \(index + 1)", systemImage: "link")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("İzlemeyi durdur", role: .destructive) { monitor.disconnect() }
                    .buttonStyle(.bordered)
            } else {
                Button("BM+ ile pasif izle") { confirmParked = true }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var rawCard: some View {
        TestCard(title: "Ham CAN çerçeveleri") {
            Text("Toplam \(monitor.frameCount) · Ana eşleme dışı \(monitor.unresolvedFrameCount)")
                .font(.caption).foregroundStyle(.secondary)
            if let captureError = monitor.captureError {
                Text(captureError).font(.caption).foregroundStyle(.orange)
            }
            if let url = monitor.captureURL, monitor.frameCount > 0 {
                ShareLink(item: url) { Label("CAN kaydını paylaş", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered)
            }
            DisclosureGroup("Son \(min(40, monitor.entries.count)) çerçeve", isExpanded: $showRawFrames) {
                ForEach(monitor.entries.prefix(40)) { frame in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(frame.time.formatted(.dateTime.hour().minute().second())) · \(frame.idText) · DLC \(frame.dlc)")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(frame.dataText).font(.system(.caption, design: .monospaced))
                        Text(frame.summary).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func metricRows(_ fields: [(String, String)], now: Date? = nil) -> some View {
        ForEach(fields, id: \.1) { title, key in
            VStack(alignment: .trailing, spacing: 0) {
                valueRow(title, value: values[key] ?? "—")
                if let now, values[key] != nil {
                    let freshness = ageLabel(key, now: now, limit: 3)
                    Text(freshness).font(.caption2)
                        .foregroundStyle(freshness == "Canlı" ? Color.green : Color.secondary)
                }
            }
        }
    }

    private func ageLabel(_ key: String, now: Date, limit: TimeInterval) -> String {
        guard let updated = monitor.metricUpdatedAt[key] else { return "Veri bekleniyor" }
        return monitor.isConnected && now.timeIntervalSince(updated) < limit ? "Canlı" : "Son okunan"
    }
}
