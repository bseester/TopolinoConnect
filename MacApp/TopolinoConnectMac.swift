import AppKit
import SwiftUI

@main
struct AmiTopolinoCANMonitorApp: App {
    @StateObject private var monitor = BMLiveMonitor()

    var body: some Scene {
        WindowGroup {
            VehicleDashboard(monitor: monitor)
                .frame(minWidth: 760, minHeight: 620)
        }
        .windowResizability(.contentSize)
    }
}

private struct VehicleDashboard: View {
    @ObservedObject var monitor: BMLiveMonitor
    @State private var confirmParked = false

    private var values: [String: String] { Dictionary(uniqueKeysWithValues: monitor.metrics) }
    private var lastVehicleFrame: Date? { monitor.lastSeenByID.values.max() }
    private var canTrafficIsLive: Bool {
        guard monitor.isConnected, let lastVehicleFrame else { return false }
        return Date().timeIntervalSince(lastVehicleFrame) < 10.0
    }
    private var amiSignalsAreLive: Bool { canTrafficIsLive && monitor.recognizedCounts.values.reduce(0, +) > 0 }

    // Sadece CAN çerçevesinden çözülen araç sinyalleri. Hesaplanan/teşhis değerleri gösterilmez.
    private let tiles: [(String, String, String)] = [
        ("Batarya doluluğu", "Batarya", "battery.100percent"),
        ("Menzil", "Menzil", "road.lanes"),
        ("Vites", "Vites", "arrow.up.arrow.down"),
        ("Kilometre sayacı", "Kilometre", "road.lanes.curved"),
        ("Batarya gerilimi", "Batarya gerilimi · ham", "bolt"),
        ("Batarya akımı", "Batarya akımı · ham", "arrow.left.arrow.right"),
        ("Batarya gücü", "Batarya gücü", "bolt.fill"),
        ("12 V akü", "12 V akü", "car.battery.0"),
        ("Batarya sıcaklığı 1", "Batarya sıcaklığı 1", "thermometer.medium"),
        ("Batarya sıcaklığı 2", "Batarya sıcaklığı 2", "thermometer.medium"),
        ("Sürüş mesafesi", "Sürüş mesafesi", "point.topleft.down.to.point.bottomright.curvepath"),
        ("Sürüş azami hızı", "Sürüş azami hızı", "speedometer"),
        ("Sürüş ortalama hızı · hareket", "Sürüş ortalama hızı", "gauge.with.dots.needle.67percent"),
        ("Sürüş enerjisi · tahmini", "Sürüşte kullanılan enerji · tahmini", "battery.50percent"),
        ("Sürüş tüketimi · tahmini", "Sürüş tüketimi · tahmini", "chart.line.uptrend.xyaxis"),
        ("Kalan şarj süresi", "Doluma kalan süre · Topolino aday", "clock"),
        ("Araç hazır", "Araç hazır", "power"),
        ("Park freni", "Park freni", "parkingsign.circle")
    ]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    connectionRow
                    HStack {
                        Label("Şasi numarası (VIN)", systemImage: "car")
                        Text(monitor.vehicleVIN ?? "—").monospaced().textSelection(.enabled)
                        if monitor.bmWatching && monitor.bmReceiveMode == .speedAndPower && monitor.vehicleVIN == nil {
                            Text("Tüm CAN modunda okunur").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    speedCard(at: timeline.date)
                    powerBalancePanel
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                        ForEach(tiles, id: \.0) { title, key, icon in
                            valueTile(title: title, key: key, icon: icon)
                        }
                    }
                    liveCANFramePanel
                }
                .padding(22)
                .frame(maxWidth: 1040, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .confirmationDialog("Araç park halinde mi?", isPresented: $confirmParked, titleVisibility: .visible) {
            Button("Park halinde · Hız + güç") { monitor.connectBM(mode: .speedAndPower) }
            Button("Park halinde · Tüm CAN") { monitor.connectBM(mode: .all) }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            Text("Hız + güç modunda BM yalnızca 0x580 ve 0x581 çerçevelerini aktarır. Vites, menzil ve diğer çerçeveler için Tüm CAN’ı seç. Her iki mod sessiz dinler.")
        }
        .onDisappear {
            if monitor.bmWatching { monitor.disconnect() }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Okunan CAN Sinyalleri").font(.largeTitle.bold())
                Text("CAN hattından gelen araç değerleri · AMI, Topolino ve DBC sinyalleri")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Circle().fill(amiSignalsAreLive ? .green : (canTrafficIsLive ? .orange : (monitor.isConnected ? .orange : .gray))).frame(width: 10, height: 10)
                Text(amiSignalsAreLive ? "Ami verisi canlı" : (canTrafficIsLive ? "CAN trafik var · Ami sinyali yok" : (monitor.bmWatching ? "Pasif bekleme" : (monitor.isConnected ? "Araç verisi bekleniyor" : "Bağlantı yok"))))
                    .font(.callout.bold())
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.quaternary.opacity(0.45), in: Capsule())
        }
    }

    private var connectionRow: some View {
        HStack(spacing: 10) {
            if monitor.bmWatching {
                ForEach(monitor.adapters) { adapter in
                    Button(adapter.name) { monitor.chooseAdapter(adapter.id) }
                }
                Button("İzlemeyi durdur") { monitor.disconnect() }
                Text(monitor.bmReceiveMode == .speedAndPower ? "Hız + güç" : "Tüm CAN")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button("BM+ ile pasif izle") { confirmParked = true }
                    .buttonStyle(.borderedProminent)
            }
            Spacer()
            if !monitor.status.isEmpty {
                Text(monitor.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func speedCard(at now: Date) -> some View {
        let updateTime = monitor.metricUpdatedAt["Hız · son CAN örneği"]
        let fresh = updateTime.map { now.timeIntervalSince($0) < 2 } ?? false
        return HStack(alignment: .center, spacing: 14) {
            Image(systemName: "speedometer").font(.system(size: 30, weight: .semibold)).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 3) {
                Text("Hız").font(.caption.bold()).foregroundStyle(.secondary)
                Text(values["Hız · son CAN örneği"] ?? "— km/sa")
                    .font(.system(size: 54, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                if let interval = monitor.speedIntervalMilliseconds {
                    Text(String(format: "Son hız mesajı aralığı %.2f sn", interval / 1000))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            let hasSpeed = values["Hız · son CAN örneği"] != nil
            Text(fresh ? "Canlı" : (hasSpeed ? "Son okunan değer" : (canTrafficIsLive ? "CAN trafik var · Ami hız mesajı yok" : (monitor.isConnected ? "CAN sinyali bekleniyor" : "BM+’a bağlan"))))
                .font(.callout).foregroundStyle(fresh ? .green : .secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 125, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
    }

    private func valueTile(title: String, key: String, icon: String) -> some View {
        let value = values[key] ?? "—"
        let updatedAt = monitor.metricUpdatedAt[key]
        let live = updatedAt.map { Date().timeIntervalSince($0) < 3 } ?? false
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(.blue).frame(width: 24)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.callout).foregroundStyle(.secondary)
                Text(value).font(.title3.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
                if value != "—" {
                    Text(live ? "Canlı" : "Son okunan")
                        .font(.caption2).foregroundStyle(live ? .green : .secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
    }

    private var powerBalancePanel: some View {
        let raw = values["Batarya gücü · tüketim işaret adayı"]?
            .replacingOccurrences(of: " kW", with: "")
            .replacingOccurrences(of: "+", with: "")
        let powerKw = raw.flatMap(Double.init)
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Anlık güç / geri kazanım dengesi", systemImage: "arrow.left.arrow.right.circle")
                        .font(.headline)
                    Spacer()
                    if powerKw != nil, Date().timeIntervalSince(monitor.metricUpdatedAt["Batarya gücü · tüketim işaret adayı"] ?? .distantPast) >= 4 {
                        Text("Son okunan").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(powerKw.map { String(format: "%+.2f kW", $0) } ?? "— kW")
                        .font(.system(.title3, design: .rounded).bold().monospacedDigit())
                }
                HStack(spacing: 12) {
                    Text("− Geri kazanım / bataryaya giriş adayı")
                        .font(.caption.bold()).foregroundStyle(.blue)
                        .frame(width: 225, alignment: .trailing)
                    GeometryReader { geometry in
                        let middle = geometry.size.width / 2
                        let width = min(middle - 3, abs(powerKw ?? 0) / 15 * (middle - 3))
                        ZStack {
                            Capsule().fill(.quaternary).frame(height: 7)
                            if let powerKw, width > 0 {
                                Rectangle().fill(powerKw < 0 ? Color.blue : Color.teal)
                                    .frame(width: max(3, width), height: 11)
                                    .position(x: middle + (powerKw < 0 ? -width / 2 : width / 2), y: geometry.size.height / 2)
                            }
                            Rectangle().fill(.secondary).frame(width: 2, height: 20)
                                .position(x: middle, y: geometry.size.height / 2)
                        }
                    }
                    .frame(height: 24)
                    Text("+ Çekiş / tüketim adayı")
                        .font(.caption.bold()).foregroundStyle(.teal)
                        .frame(width: 175, alignment: .leading)
                }
                HStack(spacing: 20) {
                    dataPoint("Enerji çıkışı", values["Enerji çıkışı · oturum tahmini"] ?? "— kWh")
                    dataPoint("Enerji girişi", values["Enerji girişi · oturum tahmini"] ?? "— kWh")
                    dataPoint("Rejenerasyon adayı", values["Rejenerasyon · Wh"] ?? "— Wh")
                    Spacer()
                    Text(values["Enerji akış yorumu"] ?? "Batarya gerilimi × akım bekleniyor")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("BM oturumunda enerji ve mesaj aralıkları Mac’in BLE alım zamanından tahmin edilir.")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("Bu, CAN 0x580 verisinden hesaplanan batarya tarafı gücüdür; motor gücü ölçümü değildir. Eksi/artı yönü adaydır ve şarj ile sürüşte karşılaştırılarak doğrulanmalı.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
        }
    }

    private var liveCANFramePanel: some View {
        let frames = Array(monitor.entries.prefix(40))
        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Alınan ham CAN çerçeveleri")
                        .font(.subheadline.bold())
                    Spacer()
                    Text("Son \(frames.count) · toplam \(monitor.frameCount) çerçeve")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Ana eşleme dışı: \(monitor.unresolvedFrameCount) · Ham çerçeveler oturum boyunca dosyaya kaydediliyor")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Kayıt dosyasını göster") {
                        guard let url = monitor.captureURL else { return }
                        NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
                    }
                    .disabled(monitor.captureURL == nil)
                }
                Text(monitor.captureError ?? monitor.captureURL?.path ?? "Kayıt bekleniyor")
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                Text("En yeni çerçeve üstte. Ek DBC adayları açıklamada görünür ve güç hesabına girmez.")
                    .font(.caption).foregroundStyle(.secondary)
                    if frames.isEmpty {
                        Label("BM+’dan CAN mesajı bekleniyor.", systemImage: "cable.connector")
                            .foregroundStyle(.orange)
                            .padding(.vertical, 12)
                    } else {
                        HStack(spacing: 8) {
                            Text("Zaman").frame(width: 92, alignment: .leading)
                            Text("CAN ID").frame(width: 105, alignment: .leading)
                            Text("DLC").frame(width: 36, alignment: .trailing)
                            Text("DATA · ham baytlar").frame(width: 210, alignment: .leading)
                            Text("Açıklama").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.caption.bold()).foregroundStyle(.secondary)
                        Divider()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(frames) { frame in
                                    HStack(spacing: 8) {
                                        Text(frame.time.formatted(date: .omitted, time: .standard))
                                            .frame(width: 92, alignment: .leading)
                                            .foregroundStyle(.secondary)
                                        Text(frame.idText)
                                            .frame(width: 105, alignment: .leading)
                                        Text("\(frame.dlc)").frame(width: 36, alignment: .trailing)
                                        Text(frame.dataText)
                                            .frame(width: 210, alignment: .leading)
                                            .foregroundStyle(.primary)
                                        Text(frame.summary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .foregroundStyle(.secondary)
                                    }
                                    .font(.system(.caption2, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                        .frame(height: min(CGFloat(frames.count) * 23, 300))
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
        } label: {
            Label("CAN çerçeveleri · canlı akış", systemImage: "list.bullet.rectangle")
                .font(.headline)
        }
    }

    private func dataPoint(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.bold().monospacedDigit())
        }
    }

}
