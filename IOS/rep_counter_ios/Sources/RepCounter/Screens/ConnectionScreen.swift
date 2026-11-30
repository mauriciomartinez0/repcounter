import SwiftUI

/// Sensor connection: "Sin conectar", "Buscando sensor", "Sensor no
/// encontrado".
///
/// Opened right after signing in it continues to the home screen once
/// connected. Opened from a sensor badge or before a workout (`popOnConnect`)
/// it closes instead, and opens the workout `then` when there is one.
struct ConnectionScreen: View {
    let popOnConnect: Bool
    let then: WorkoutSpec?

    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c
    @State private var left = false

    private func onSensor() {
        guard !left, sensor.connected else { return }
        left = true
        tick()
        continueFlow(connected: true)
    }

    private func continueFlow(connected: Bool) {
        let router = Router.shared
        if popOnConnect {
            if connected, let then {
                router.replaceTop(with: .workout(then))
            } else {
                router.pop()
            }
        } else {
            router.reset(to: .home)
        }
    }

    var body: some View {
        let status = sensor.status
        let searching = sensor.busy || status == .ready
        let failed = status == .failed
        let (title, message) = texts(searching: searching, failed: failed)

        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    Text("Sensor")
                        .font(.text(15, .semibold))
                        .foregroundStyle(c.ink2)
                        .frame(height: 44)
                    Spacer(minLength: 0)
                    SensorEmblem(searching: searching, failed: failed)
                    Spacer().frame(height: 20)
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
                    if failed && !sensor.detail.isEmpty && sensor.failure == .error {
                        Spacer().frame(height: 20)
                        NoteBox(sensor.detail, kind: .error)
                    }
                    Spacer(minLength: 0)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, kGutter)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if searching {
                    SecondaryButton("Cancelar", height: 64, fontSize: 17) { sensor.cancel() }
                } else {
                    PrimaryButton(failed ? "Reintentar" : "Conectar", height: 64, fontSize: 17) { sensor.connect() }
                }
                // Lets someone check their history or edit routines without
                // the sensor at hand.
                TextAction(label: popOnConnect ? "Volver" : "Seguir sin sensor", weight: .semibold, size: 15) {
                    left = true
                    continueFlow(connected: false)
                }
            }
            .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 12, trailing: kGutter))
            .background(c.bg.ignoresSafeArea())
        }
        .onAppear { onSensor() }
        .onChange(of: sensor.connected) { _, _ in onSensor() }
    }

    private func texts(searching: Bool, failed: Bool) -> (String, String) {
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
                .fill(failed ? c.redTint : c.surface)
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
