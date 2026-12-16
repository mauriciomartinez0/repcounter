import SwiftUI

/// Sensor connection: "Sin conectar", "Buscando sensor", "Elige tu sensor"
/// (several in range), "Sensor no encontrado".
///
/// Opened right after signing in it continues to the home screen once
/// connected. Opened from a sensor badge or before a workout (`popOnConnect`)
/// it closes instead, and opens the workout `then` when there is one. Opened
/// while already connected (from Ajustes) it shows which sensor it is and
/// offers "Cambiar de sensor".
struct ConnectionScreen: View {
    let popOnConnect: Bool
    let then: WorkoutSpec?

    @Environment(SensorService.self) private var sensor
    @Environment(WorkoutCenter.self) private var workouts
    @Environment(\.colors) private var c
    @State private var left = false
    /// Opened while connected: stay to show the sensor until it changes.
    @State private var managing = false

    private func onSensor() {
        guard !left, !managing, sensor.connected else { return }
        left = true
        tick()
        continueFlow(connected: true)
    }

    private func continueFlow(connected: Bool) {
        let router = Router.shared
        if popOnConnect {
            if connected, let then {
                // The workout starts now, with the sensor there to calibrate.
                // The person's workout in progress, if one appeared meanwhile.
                let started = workouts.start(then)
                router.replaceTop(with: .workout(started?.spec ?? then))
            } else {
                router.pop()
            }
        } else {
            router.reset(to: .home)
        }
    }

    var body: some View {
        let status = sensor.status
        let showsConnected = managing && status == .ready
        let choosing = status == .scanning && sensor.choosing
        let searching = sensor.busy || (status == .ready && !showsConnected)
        let failed = status == .failed
        let (title, message) = texts(searching: searching, failed: failed, choosing: choosing,
                                     connected: showsConnected)

        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    Text("Sensor")
                        .font(.text(15, .semibold))
                        .foregroundStyle(c.ink2)
                        .frame(height: 44)
                    if choosing {
                        Spacer().frame(height: 16)
                    } else {
                        Spacer(minLength: 0)
                        SensorEmblem(searching: searching && !showsConnected, failed: failed)
                        Spacer().frame(height: 20)
                    }
                    Text(title)
                        .font(.text(28, .bold))
                        .foregroundStyle(c.ink)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Spacer().frame(height: 12)
                    Text(message)
                        .font(.text(17))
                        .foregroundStyle(c.ink2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 310)
                    if showsConnected, let details = deviceDetails {
                        Spacer().frame(height: 8)
                        Text(details)
                            .font(.text(13))
                            .foregroundStyle(c.ink3)
                            .multilineTextAlignment(.center)
                    }
                    if failed && !sensor.detail.isEmpty && sensor.failure == .error {
                        Spacer().frame(height: 20)
                        NoteBox(sensor.detail, kind: .error)
                    }
                    if choosing {
                        Spacer().frame(height: 24)
                        SensorPickerList()
                        Spacer(minLength: 0)
                    } else {
                        Spacer(minLength: 0)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, kGutter)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if showsConnected {
                    PrimaryButton("Listo", height: 64, fontSize: 17) {
                        left = true
                        continueFlow(connected: true)
                    }
                    TextAction(label: "Cambiar de sensor", weight: .semibold, size: 15) {
                        // The next connection is the new sensor: close then.
                        managing = false
                        sensor.switchSensor()
                    }
                } else {
                    if searching {
                        SecondaryButton("Cancelar", height: 64, fontSize: 17) { sensor.cancel() }
                    } else {
                        PrimaryButton(failed ? "Reintentar" : "Conectar", height: 64, fontSize: 17) { sensor.connect() }
                    }
                    // Lets someone check their history or edit routines without
                    // the sensor at hand.
                    TextAction(label: popOnConnect ? "Volver" : "Seguir sin sensor", weight: .semibold, size: 15) {
                        left = true
                        stopSearching()
                        continueFlow(connected: false)
                    }
                }
            }
            .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 12, trailing: kGutter))
            .background(c.bg.ignoresSafeArea())
        }
        .onAppear {
            // From Ajustes while connected: show the sensor instead of closing.
            if popOnConnect && then == nil && sensor.connected && !left {
                managing = true
            } else {
                onSensor()
            }
        }
        .onChange(of: sensor.connected) { _, _ in onSensor() }
        // Back swipe too: nobody is left to pick from the list.
        .onDisappear { stopSearching() }
        .onChange(of: sensor.status) { _, status in
            // Connected elsewhere, then dropped: leave the screen's normal flow.
            if managing && status != .ready { managing = false }
        }
    }

    /// The search belongs to this screen: leaving it stops scanning. A
    /// connection already under way goes on.
    private func stopSearching() {
        if sensor.status == .scanning { sensor.cancel() }
    }

    /// "Firmware 1.1.0 · Serie 0123456789ABCDEF", when the sensor says.
    private var deviceDetails: String? {
        let info = sensor.deviceInfo
        let parts = [info.firmware.map { "Firmware \($0)" }, info.serial.map { "Serie \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func texts(searching: Bool, failed: Bool, choosing: Bool, connected: Bool) -> (String, String) {
        if connected {
            return ("Conectado", sensor.connectedSensor?.displayName ?? "RepCounter")
        }
        if choosing, let missing = sensor.missingSensorName {
            return ("No encontramos tu sensor",
                    "\(missing) no aparece. Revisa que esté encendido; se conecta solo en cuanto aparezca. "
                        + "O elige otro de la lista.")
        }
        if choosing {
            return ("Elige tu sensor",
                    "Hay más de uno cerca. Busca el número de tu sensor; el más cercano suele tener más señal.")
        }
        if sensor.status == .connecting, let target = sensor.currentSensor {
            return ("Conectando", target.displayName)
        }
        if searching {
            return ("Buscando sensor", "Mantenlo encendido y cerca del teléfono.")
        }
        if failed {
            switch sensor.failure {
            case .lost:
                return ("Se perdió la conexión", "Acerca el sensor al teléfono y vuelve a conectarlo.")
            case .unsupported:
                return ("Bluetooth no disponible", sensor.detail)
            case .error:
                return ("No se pudo conectar",
                        "Revisa que esté encendido y que el Bluetooth del teléfono esté activo.")
            default:
                return ("Sensor no encontrado",
                        "Revisa que esté encendido y que el Bluetooth del teléfono esté activo.")
            }
        }
        return ("Sin conectar", "Enciende el sensor y acércalo al teléfono.")
    }
}

/// The sensors in range, best signal first. Tapping one connects to it.
private struct SensorPickerList: View {
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c

    var body: some View {
        let sensors = sensor.discovered
        ListCard {
            ForEach(Array(sensors.enumerated()), id: \.element.id) { index, item in
                if index > 0 { RowDivider() }
                row(item)
            }
        }
        // The service keeps the order fixed while the list is up; only new
        // sensors appear, at the end.
        .animation(.default, value: sensors.map(\.id))
    }

    private func row(_ item: DiscoveredSensor) -> some View {
        let lastUsed = sensor.isLastUsed(item)
        return Pressable(action: {
            tick()
            sensor.choose(item)
        }) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    // The number is what tells two sensors apart: it leads.
                    if let shortId = item.shortId {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(shortId)
                                .font(.system(size: 24, weight: .bold, design: .monospaced))
                                .foregroundStyle(c.ink)
                            Text(SensorIdentity.namePrefix)
                                .font(.text(13, .medium))
                                .foregroundStyle(c.ink2)
                        }
                    } else {
                        Text(item.displayName)
                            .font(.text(17, .semibold))
                            .foregroundStyle(c.ink)
                    }
                    if lastUsed {
                        Text("Último usado")
                            .font(.text(12, .semibold))
                            .foregroundStyle(c.ink)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(c.sensorTint, in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SignalBars(bars: item.bars)
                AppIcon(.forward, size: 16, color: c.ink3, strokeWidth: 3)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: lastUsed ? 72 : 60)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.displayName + (lastUsed ? ", último usado" : ""))
        .accessibilityValue("Señal \(signalWord(item.bars))")
        .accessibilityHint("Conecta con este sensor")
        .accessibilityAddTraits(.isButton)
    }

    private func signalWord(_ bars: Int) -> String {
        switch bars {
        case 3: "fuerte"
        case 2: "media"
        case 1: "débil"
        default: "muy débil"
        }
    }
}

/// Three rising bars; the ones beyond the signal stay hollow.
private struct SignalBars: View {
    let bars: Int
    @Environment(\.colors) private var c

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i < bars ? c.sensor : c.line)
                    .frame(width: 5, height: CGFloat(8 + 5 * i))
            }
        }
        .frame(height: 20)
    }
}

/// Sensor in a circle; two outer rings breathe while searching. The outer
/// space is always reserved so the title does not jump between states.
private struct SensorEmblem: View {
    let searching: Bool
    let failed: Bool
    @Environment(\.colors) private var c
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if searching {
                if reduceMotion {
                    rings(inner: 0.45, outer: 0.2)
                } else {
                    TimelineView(.animation) { timeline in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 1.8) / 1.8
                        let wave = (sin(t * 2 * .pi) + 1) / 2
                        rings(inner: 0.3 + 0.3 * (1 - wave), outer: 0.12 + 0.16 * wave)
                    }
                }
            }
            Circle()
                .fill(failed ? c.redTint : c.raised)
                .overlay(Circle().strokeBorder(searching ? c.sensor : .clear, lineWidth: 2))
                .frame(width: 120, height: 120)
            if failed {
                crossedCircle
            } else {
                AppIcon(.sensor, size: 56, color: c.ink, strokeWidth: 0.75)
            }
        }
        .frame(width: 260, height: 260)
        .accessibilityHidden(true)
    }

    private func rings(inner: Double, outer: Double) -> some View {
        ZStack {
            Circle().strokeBorder(c.sensor.opacity(outer), lineWidth: 1.5)
            Circle().strokeBorder(c.sensor.opacity(inner), lineWidth: 1.5).padding(35)
        }
    }

    private var crossedCircle: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let r: CGFloat = 20
            var path = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
            let d = r * cos(.pi / 4)
            path.move(to: CGPoint(x: center.x + d, y: center.y - d))
            path.addLine(to: CGPoint(x: center.x - d, y: center.y + d))
            ctx.stroke(path, with: .color(c.red), lineWidth: 2)
        }
        .frame(width: 56, height: 56)
    }
}
