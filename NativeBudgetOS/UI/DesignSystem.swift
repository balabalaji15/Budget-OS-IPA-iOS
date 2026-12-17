import SwiftUI
import UIKit
import UniformTypeIdentifiers
#if canImport(CoreMotion)
import CoreMotion
#endif

// MARK: - Smooth CoreMotion gyroscope tilt manager (used by Solar Ember liquid lava)

@MainActor
final class BoraGyroMotionManager: ObservableObject {
    static let shared = BoraGyroMotionManager()

    @Published private(set) var roll: Double = 0
    @Published private(set) var pitch: Double = 0

    #if canImport(CoreMotion)
    private let motionManager = CMMotionManager()
    #endif
    private var activeConsumers = 0

    private init() {}

    func beginUpdates() {
        activeConsumers += 1
        guard activeConsumers == 1 else { return }
        #if canImport(CoreMotion)
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let targetRoll = max(-1.0, min(1.0, motion.gravity.x))
            let targetPitch = max(-1.0, min(1.0, motion.gravity.y + 0.5))
            // Low-pass filter for buttery smooth liquid floating
            self.roll = self.roll * 0.80 + targetRoll * 0.20
            self.pitch = self.pitch * 0.80 + targetPitch * 0.20
        }
        #endif
    }

    func endUpdates() {
        activeConsumers = max(0, activeConsumers - 1)
        guard activeConsumers == 0 else { return }
        #if canImport(CoreMotion)
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        #endif
        roll = 0
        pitch = 0
    }
}

// MARK: - Motion curves & shared notification names

enum AppMotion {
    static var isReduced: Bool {
        UIAccessibility.isReduceMotionEnabled
    }

    static let quick: Animation = .spring(response: 0.24, dampingFraction: 0.86)
    static let snappy: Animation = .spring(response: 0.32, dampingFraction: 0.82)
    static let smooth: Animation = .spring(response: 0.44, dampingFraction: 0.86)
    static let gentle: Animation = .easeOut(duration: 0.36)

    static func curve(_ animation: Animation, enabled: Bool = true) -> Animation? {
        guard enabled && !isReduced else { return nil }
        return animation
    }
}

extension Notification.Name {
    static let budgetOSRequestEditEntry = Notification.Name("budgetOSRequestEditEntry")
    static let budgetOSRequestEditLoan = Notification.Name("budgetOSRequestEditLoan")
    static let budgetOSNetworkAvailable = Notification.Name("budgetOSNetworkAvailable")
}

struct LiquidWaveShape: Shape {
    var phase: Double
    var amplitude: CGFloat
    var fillLevel: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(phase, fillLevel) }
        set {
            phase = newValue.first
            fillLevel = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let clampedFill = min(max(fillLevel, 0.04), 0.96)
        let baseY = rect.height * (1.0 - clampedFill)
        let width = max(1, rect.width)
        let steps = max(24, Int(width / 8))

        path.move(to: CGPoint(x: 0, y: rect.height))
        path.addLine(to: CGPoint(x: 0, y: baseY))
        for step in 0...steps {
            let progress = Double(step) / Double(steps)
            let x = width * progress
            let primaryWave = sin(progress * .pi * 2.4 + phase) * Double(amplitude)
            let secondaryWave = cos(progress * .pi * 3.8 - phase * 0.7) * Double(amplitude * 0.35)
            let y = baseY + CGFloat(primaryWave + secondaryWave)
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: width, y: rect.height))
        path.closeSubpath()
        return path
    }
}

struct LiquidWaterFillView: View {
    var fillRatio: Double
    var primaryColor: Color = AppPalette.purple
    var secondaryColor: Color = AppPalette.accentSecondary
    var amplitude: CGFloat = 6
    var enabled: Bool = true
    var useGyro: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var gyro = BoraGyroMotionManager.shared

    var body: some View {
        let shouldAnimate = enabled && !reduceMotion
        let activeGyro = useGyro && shouldAnimate
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldAnimate)) { timeline in
            let t = shouldAnimate ? timeline.date.timeIntervalSinceReferenceDate : 0.4
            let tiltOffset = activeGyro ? (gyro.pitch * 0.14) : 0.0
            let level = min(max(fillRatio + tiltOffset, 0.14), 0.88)
            let phaseBoost = activeGyro ? gyro.roll * 1.9 : 0.0
            let tiltAngle = activeGyro ? Angle.degrees(gyro.roll * 12.0) : .zero
            ZStack {
                LiquidWaveShape(phase: -t * 1.15 + 1.4 - phaseBoost, amplitude: amplitude * 0.85, fillLevel: level + 0.03)
                    .fill(
                        LinearGradient(
                            colors: [secondaryColor.opacity(0.28), primaryColor.opacity(0.12)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                LiquidWaveShape(phase: t * 1.55 + phaseBoost, amplitude: amplitude, fillLevel: level)
                    .fill(
                        LinearGradient(
                            colors: [primaryColor.opacity(0.36), secondaryColor.opacity(0.18)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
            .scaleEffect(activeGyro ? 1.18 : 1.0)
            .rotationEffect(tiltAngle)
            .animation(reduceMotion ? nil : AppMotion.smooth, value: fillRatio)
        }
        .drawingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            if useGyro { gyro.beginUpdates() }
        }
        .onDisappear {
            if useGyro { gyro.endUpdates() }
        }
    }
}

struct BoraSpringButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(AppMotion.quick, value: configuration.isPressed)
    }
}

// MARK: - Hey Bora Voice Overlay State & 3D Particle Harmonic Orb

enum BoraOrbMode: String, Equatable {
    case idle
    case listening
    case thinking
    case speaking
}

@MainActor
final class HeyBoraVoiceOverlayState: ObservableObject {
    static let shared = HeyBoraVoiceOverlayState()

    @Published var isPresented = false
    @Published var mode: BoraOrbMode = .idle
    @Published var audioLevel: Double = 0
    @Published var liveTranscript: String = ""
    @Published var replyText: String = ""
    @Published var isViewingRootTabs = true
    var dismissHandler: (() -> Void)?

    private init() {}

    func dismiss() {
        dismissHandler?()
        isPresented = false
        mode = .idle
        audioLevel = 0
        liveTranscript = ""
    }
}

/// 3D volumetric particle wave cloud with cyan, electric blue, neon magenta, and white-hot crests.
struct Bora3DParticleOrb: View {
    let mode: BoraOrbMode
    var voiceLevel: Double = 0
    var size: CGFloat = 205

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct SphereSample {
        let nx: Double
        let ny: Double
        let nz: Double
        let theta: Double
        let phi: Double
    }

    private static let shellSamples: [[SphereSample]] = {
        let counts = [420, 360, 280]
        let goldenAngle = Double.pi * (3.0 - sqrt(5.0))
        return counts.map { total in
            (0..<total).map { index in
                let t = (Double(index) + 0.5) / Double(total)
                let ny = 1.0 - 2.0 * t
                let radiusAtY = sqrt(max(0.0, 1.0 - ny * ny))
                let theta = goldenAngle * Double(index)
                let nx = cos(theta) * radiusAtY
                let nz = sin(theta) * radiusAtY
                let phi = acos(max(-1.0, min(1.0, ny)))
                return SphereSample(nx: nx, ny: ny, nz: nz, theta: theta, phi: phi)
            }
        }
    }()

    private var isActive: Bool { mode != .idle }

    var body: some View {
        let level = min(max(voiceLevel, 0), 1)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0.65 : timeline.date.timeIntervalSinceReferenceDate
            let pace: Double = switch mode {
            case .speaking: 2.15 + level * 1.4
            case .listening: 1.35 + level * 1.6
            case .thinking: 1.75
            case .idle: 0.65
            }

            ZStack {
                // Soft ambient aurora core glow behind the 3D particle shells
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(hex: 0xFF4BE4).opacity(isActive ? 0.42 + level * 0.25 : 0.22),
                                Color(hex: 0x6250FF).opacity(isActive ? 0.28 : 0.16),
                                Color(hex: 0x30D3FF).opacity(isActive ? 0.18 : 0.08),
                                .clear
                            ],
                            center: .center,
                            startRadius: size * 0.06,
                            endRadius: size * 0.52
                        )
                    )
                    .frame(width: size, height: size)
                    .blur(radius: size * 0.08)

                Canvas { context, canvasSize in
                    let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                    let baseScale = min(canvasSize.width, canvasSize.height) * 0.30
                    let fov = 3.2
                    let shellScales = [0.76, 0.94, 1.12]
                    let shellRotSpeeds = [0.55, -0.38, 0.26]

                    for shellIdx in (0..<Self.shellSamples.count).reversed() {
                        let samples = Self.shellSamples[shellIdx]
                        let shellRadius = shellScales[shellIdx] * (1.0 + level * (shellIdx == 0 ? 0.12 : 0.16))
                        let yaw = t * pace * shellRotSpeeds[shellIdx] + Double(shellIdx) * 0.9
                        let pitch = sin(t * 0.45 + Double(shellIdx)) * 0.38
                        let cy = cos(yaw), sy = sin(yaw)
                        let cp = cos(pitch), sp = sin(pitch)

                        let rippleAmp = (isActive ? 0.20 + level * 0.14 : 0.15) * (shellIdx == 2 ? 1.15 : 1.0)
                        let phaseShift = t * pace * (shellIdx == 1 ? -1.1 : 1.0) + Double(shellIdx) * 1.3

                        for sample in samples {
                            let h1 = sin(4.0 * sample.theta + phaseShift) * cos(3.0 * sample.phi - phaseShift * 0.72)
                            let h2 = cos(5.0 * sample.phi - 2.0 * sample.theta + phaseShift * 1.15)
                            let harmonic = 0.58 * h1 + 0.42 * h2
                            let r = shellRadius * (1.0 + rippleAmp * harmonic)

                            let x0 = sample.nx * r
                            let y0 = sample.ny * r
                            let z0 = sample.nz * r

                            // Rotate around Y (yaw) and X (pitch)
                            let x1 = x0 * cy - z0 * sy
                            let z1 = x0 * sy + z0 * cy
                            let y2 = y0 * cp - z1 * sp
                            let z2 = y0 * sp + z1 * cp

                            let perspective = fov / max(0.8, fov - z2)
                            let px = center.x + CGFloat(x1 * baseScale * perspective)
                            let py = center.y + CGFloat(y2 * baseScale * perspective)

                            let crestBoost = max(0.0, min(1.0, (harmonic + 0.35) * 0.85))
                            let depthAlpha = max(0.14, min(1.0, (z2 + 1.2) / 2.2))
                            let dotRadius = CGFloat((shellIdx == 0 ? 1.15 : (shellIdx == 1 ? 0.95 : 0.82)) * perspective * (size / 205.0))

                            let color: Color
                            let alpha: Double
                            if shellIdx == 0 {
                                // Inner shell: vivid magenta-pink fading to white-hot rim crests
                                if crestBoost > 0.78 && z2 > -0.15 {
                                    color = .white
                                    alpha = 0.86 * depthAlpha
                                } else {
                                    color = Color(hex: 0xF854EB)
                                    alpha = (0.34 + 0.42 * crestBoost) * depthAlpha
                                }
                            } else if shellIdx == 1 {
                                // Mid shell: luminous cyan-blue to neon violet
                                let isCyanSide = x1 > 0.08
                                if crestBoost > 0.82 && z2 > 0.05 {
                                    color = Color(hex: 0xD8F3FF)
                                    alpha = 0.78 * depthAlpha
                                } else {
                                    color = isCyanSide ? Color(hex: 0x35D8FF) : Color(hex: 0x8F4EFF)
                                    alpha = (0.28 + 0.38 * crestBoost) * depthAlpha
                                }
                            } else {
                                // Outer billowing lobes: soft electric blue & royal violet
                                let isBlue = x1 < 0.0
                                color = isBlue ? Color(hex: 0x3C92FF) : Color(hex: 0xA83DFF)
                                alpha = (0.18 + 0.28 * crestBoost) * depthAlpha
                            }

                            let rect = CGRect(x: px - dotRadius, y: py - dotRadius, width: dotRadius * 2.0, height: dotRadius * 2.0)
                            context.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha)))
                        }
                    }
                }
                .frame(width: size, height: size)
            }
            .drawingGroup()
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Reusable native components

struct BottomDockBlur: UIViewRepresentable {
    let style: UIBlurEffect.Style

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        if view.effect == nil {
            view.effect = UIBlurEffect(style: style)
        }
        view.backgroundColor = .clear
    }
}

struct BrandMark: View {
    var body: some View {
        HStack(spacing: 8) {
            Image("logo").resizable().scaledToFit().frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("BORA").font(.system(size: 12, weight: .heavy, design: .rounded)).tracking(1.1)
                Text("PLAN · TRACK · GROW").font(.system(size: 7, weight: .medium)).tracking(0.8).foregroundStyle(AppPalette.muted)
            }
        }
        .foregroundStyle(AppPalette.text)
    }
}

struct ShiftTabBar: View {
    let titles: [String]
    let values: [String]
    @Binding var selection: String
    var compact: Bool = false
    var showsIcons: Bool = true
    @Namespace private var liquidTabNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func symbol(for title: String) -> String {
        switch title.lowercased() {
        case "by category", "all", "expenses": "square.stack.3d.up"
        case "by type", "transactions": "arrow.left.arrow.right"
        case "insights": "chart.bar.xaxis"
        case "overview": "list.bullet"
        case "trends": "chart.bar"
        case "savings": "leaf"
        default: "circle.grid.2x2"
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(values.indices, id: \.self) { index in
                Button {
                    withAnimation(reduceMotion ? nil : AppMotion.snappy) {
                        selection = values[index]
                    }
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    HStack(spacing: 6) {
                        if showsIcons && titles.indices.contains(index) {
                            Image(systemName: symbol(for: titles[index]))
                                .font(.system(size: compact ? 10 : 13, weight: .semibold))
                        }
                        Text(titles.indices.contains(index) ? titles[index] : values[index])
                            .font(.system(size: compact ? 9 : 11, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.78)
                    }
                    .foregroundStyle(selection == values[index] ? .white : AppPalette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, compact ? 6 : 11)
                    .background {
                        if selection == values[index] {
                            Capsule()
                                .fill(LinearGradient(colors: [AppPalette.purple, AppPalette.accentSecondary],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                                .matchedGeometryEffect(id: "spending.liquid.tab.indicator", in: liquidTabNamespace)
                                .boraGlass(tint: AppPalette.purple.opacity(0.22), interactive: true, in: Capsule())
                                .shadow(color: AppPalette.purple.opacity(0.28), radius: 8, y: 3)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(compact ? 3 : 4)
        .background(AppPalette.card.opacity(AppPalette.isLightTheme ? 0.96 : 0.78), in: Capsule())
        .overlay(Capsule().stroke(AppPalette.stroke.opacity(0.85), lineWidth: 1))
        .shadow(color: AppPalette.isLightTheme ? Color.black.opacity(0.05) : .clear, radius: 6, y: 2)
        .boraGlass(tint: AppPalette.purple.opacity(0.08), in: Capsule())
        .simultaneousGesture(
            DragGesture(minimumDistance: 18)
                .onEnded { gesture in
                    guard abs(gesture.translation.width) > 35, !values.isEmpty,
                          let current = values.firstIndex(of: selection) else { return }
                    let next = gesture.translation.width < 0 ? min(current + 1, values.count - 1)
                                                             : max(current - 1, 0)
                    guard next != current else { return }
                    withAnimation(reduceMotion ? nil : AppMotion.snappy) {
                        selection = values[next]
                    }
                    UISelectionFeedbackGenerator().selectionChanged()
                }
        )
    }
}

struct ScreenTitle: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 27, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text)
            Text(subtitle).font(.system(size: 12)).foregroundStyle(AppPalette.muted)
        }
    }
}

struct MetricCard: View {
    let title: String; let amount: String; let symbol: String; let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
            Text(amount).font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(amount.trimmingCharacters(in: .whitespaces).hasPrefix("-") ? AppPalette.pink : AppPalette.text)
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : AppMotion.snappy, value: amount)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).nativeCard()
    }
}

struct AnimatedMoneyText: View {
    let amount: Double
    let hidden: Bool
    let fontSize: CGFloat
    let color: Color
    @State private var animatedAmount: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if hidden {
                Text("••••••")
            } else {
                Text(money(animatedAmount ?? amount))
                    .foregroundStyle((animatedAmount ?? amount) < 0 ? AppPalette.pink : color)
                    .contentTransition(.numericText())
            }
        }
        .font(.system(size: fontSize, weight: .bold, design: .rounded))
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .onAppear {
            if animatedAmount == nil {
                if reduceMotion {
                    animatedAmount = amount
                } else {
                    animatedAmount = 0
                    withAnimation(AppMotion.gentle.delay(0.03)) {
                        animatedAmount = amount
                    }
                }
            }
        }
        .onChange(of: amount) { _, newValue in
            guard abs(newValue - (animatedAmount ?? newValue)) > 0.005 else { return }
            withAnimation(reduceMotion ? nil : AppMotion.gentle) {
                animatedAmount = newValue
            }
        }
        .onChange(of: hidden) { _, isHidden in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            guard !isHidden else { return }
            if reduceMotion {
                animatedAmount = amount
            } else {
                animatedAmount = 0
                withAnimation(.easeOut(duration: 0.56).delay(0.04)) {
                    animatedAmount = amount
                }
            }
        }
    }
}

struct ProgressCard: View {
    let title: String; let amount: Double; let target: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var ratio: Double { target > 0 ? min(max(amount / target, 0), 1) : 0 }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title).font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                Spacer()
                Text(target > 0 ? "\(Int(ratio * 100))%" : "—")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.lavender)
                    .contentTransition(.numericText())
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(AppPalette.track)
                    Capsule()
                        .fill(LinearGradient(colors: [AppPalette.purple, AppPalette.accentSecondary], startPoint: .leading, endPoint: .trailing))
                        .frame(width: proxy.size.width * ratio)
                        .animation(reduceMotion ? nil : AppMotion.smooth, value: ratio)
                }
            }.frame(height: 7)
        }
        .padding(12)
        .background(AppPalette.card.opacity(AppPalette.isLightTheme ? 0.92 : 0.75), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(AppPalette.stroke.opacity(AppPalette.isLightTheme ? 0.65 : 0.2), lineWidth: 1))
    }
}

struct CategoryRow: View {
    let category: [String: Any]
    var body: some View {
        HStack {
            Text((category["icon"] as? String) ?? "•")
            Text((category["name"] as? String) ?? "Category").font(.system(size: 13, weight: .medium))
            Spacer()
            Text(money(number(category["budget"]))).font(.system(size: 13, weight: .semibold)).foregroundStyle(number(category["budget"]) < 0 ? AppPalette.pink : AppPalette.text)
        }.padding(12).nativeCard()
    }
}

struct AssetRow: View {
    let item: [String: Any]; var amountKey = "amount"
    var body: some View {
        HStack {
            Text((item["name"] as? String) ?? "Item")
            Spacer()
            Text(money(number(item[amountKey])))
                .fontWeight(.semibold)
                .foregroundStyle(number(item[amountKey]) < 0 ? AppPalette.pink : AppPalette.text)
        }.font(.system(size: 13)).padding(12).nativeCard()
    }
}

struct QuickLink: View {
    let title: String; let symbol: String; let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .nativeCard()
        }.buttonStyle(.plain)
    }
}

struct EmptyCard: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AppPalette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
            .nativeCard()
    }
}

struct NativeCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        let isLight = AppPalette.isLightTheme
        let isPureBlack = AppPalette.isPureBlackTheme
        let isEmber = AppPalette.isEmberTheme
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        if isEmber {
            // Solar Ember ONLY: molten lava + liquid glass interior cards with thin neutral outline
            content
                .background {
                    shape
                        .fill(isLight ? Color(hex: 0xFFF4EE).opacity(0.84) : Color(hex: 0x1A0C12).opacity(0.82))
                        .overlay {
                            shape
                                .fill(LinearGradient(colors: AppPalette.cardGradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                                .opacity(isLight ? 0.72 : 0.92)
                        }
                }
                .boraGlass(tint: Color(hex: 0xFF4B14).opacity(isLight ? 0.10 : 0.16), interactive: false, in: shape)
                .overlay {
                    shape.stroke(
                        isLight ? Color.black.opacity(0.08) : Color.white.opacity(0.10),
                        lineWidth: 0.8
                    )
                }
                .shadow(color: Color(hex: 0xFF4514).opacity(isLight ? 0.08 : 0.14), radius: 10, y: 4)
        } else {
            // All other themes: clean flat interior cards (NO gradients, thin neutral outline)
            content
                .background(
                    isLight
                        ? Color.white.opacity(0.95)
                        : (isPureBlack ? Color(hex: 0x08090D) : Color(hex: 0x15141C)),
                    in: shape
                )
                .overlay {
                    shape.stroke(
                        isLight
                            ? Color.black.opacity(0.07)
                            : Color.white.opacity(isPureBlack ? 0.07 : 0.09),
                        lineWidth: 0.8
                    )
                }
                .shadow(color: isLight ? Color.black.opacity(0.05) : .clear, radius: 8, y: 3)
        }
    }
}

struct BoraGlassModifier<S: Shape>: ViewModifier {
    let tint: Color
    let interactive: Bool
    let shape: S

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if interactive {
                content.glassEffect(.regular.tint(tint).interactive(), in: shape)
            } else {
                content.glassEffect(.regular.tint(tint), in: shape)
            }
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
        #else
        content.background(.ultraThinMaterial, in: shape)
        #endif
    }
}

struct BoraGlassEffectContainer<Content: View>: View {
    let spacing: CGFloat
    let content: () -> Content

    init(spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

extension View {
    func nativeCard() -> some View { modifier(NativeCardModifier()) }

    func boraGlass<S: Shape>(tint: Color, interactive: Bool = false, in shape: S) -> some View {
        modifier(BoraGlassModifier(tint: tint, interactive: interactive, shape: shape))
    }
}

extension Calendar {
    var startOfMonth: Date { date(from: dateComponents([.year, .month], from: Date())) ?? Date() }
}

extension Dictionary where Key == String, Value == Any {
    var idString: String { self["id"] as? String ?? UUID().uuidString }
}

extension UIApplication {
    var topViewController: UIViewController? {
        let root = connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController
        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}

// Read Files app / iCloud Drive documents while their security-scoped access is active.
func readImportedBackup(from url: URL) throws -> Data {
    let didStartAccessing = url.startAccessingSecurityScopedResource()
    defer {
        if didStartAccessing { url.stopAccessingSecurityScopedResource() }
    }

    var coordinationError: NSError?
    var readError: Error?
    var fileData: Data?
    let coordinator = NSFileCoordinator()
    coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
        do {
            fileData = try Data(contentsOf: coordinatedURL, options: .mappedIfSafe)
        } catch {
            readError = error
        }
    }

    if let coordinationError { throw coordinationError }
    if let readError { throw readError }
    guard let fileData, !fileData.isEmpty else {
        throw NSError(domain: "BudgetOS", code: 3, userInfo: [NSLocalizedDescriptionKey: "The selected file is empty or could not be accessed."])
    }
    return fileData
}

struct BudgetBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

enum AppPalette {
    static var appearanceMode: String {
        UserDefaults.standard.string(forKey: "budgetos.appearance.mode") ?? "dark"
    }
    static var isLightTheme: Bool {
        let mode = appearanceMode
        return mode == "light" || (mode == "system" && UserDefaults.standard.bool(forKey: "budgetos.systemIsLight"))
    }
    static var visualTheme: String { UserDefaults.standard.string(forKey: "budgetos.visualTheme") ?? "purple" }
    static var isPureBlackTheme: Bool { appearanceMode == "black" }
    static var isEmberTheme: Bool { visualTheme == "ember" }

    static var background: Color {
        if isLightTheme {
            switch visualTheme {
            case "blue": return Color(hex: 0xF1F6FD)
            case "pink": return Color(hex: 0xFDF2F8)
            case "green": return Color(hex: 0xF0FBF6)
            case "orange": return Color(hex: 0xFDF7F0)
            case "black": return Color(hex: 0xF4F5F7)
            case "ember": return Color(hex: 0xF1EFF3)
            default: return Color(hex: 0xF7F2FC)
            }
        }
        return Color.black
    }

    static var card: Color {
        if isLightTheme {
            return Color(hex: 0xFFFFFF)
        }
        if isEmberTheme && !isPureBlackTheme {
            return Color(hex: 0x221B24)
        }
        return isPureBlackTheme ? Color(hex: 0x09090D) : Color(hex: 0x14151C)
    }

    static var cardGradient: [Color] {
        if isPureBlackTheme { return [Color(hex: 0x08080C), Color(hex: 0x111118), Color(hex: 0x08080C)] }
        if isLightTheme {
            switch visualTheme {
            case "ember":
                return [Color(hex: 0xFFF5F0), Color(hex: 0xFF5A1F).opacity(0.11), Color(hex: 0xFFBA2E).opacity(0.12)]
            case "blue":
                return [Color.white, Color(hex: 0x1558C9).opacity(0.09), Color(hex: 0x29A9F2).opacity(0.09)]
            case "pink":
                return [Color.white, Color(hex: 0xD94BCB).opacity(0.09), Color(hex: 0xFF7597).opacity(0.09)]
            case "green":
                return [Color.white, Color(hex: 0x149B6E).opacity(0.09), Color(hex: 0x45D4B8).opacity(0.09)]
            case "orange":
                return [Color.white, Color(hex: 0xE07A22).opacity(0.10), Color(hex: 0xF5B841).opacity(0.10)]
            case "black":
                return [Color.white, Color(hex: 0x454754).opacity(0.08), Color(hex: 0xF4F5F7)]
            default:
                return [Color.white, Color(hex: 0x1E6BB8).opacity(0.07), Color(hex: 0xD448C7).opacity(0.08)]
            }
        }
        switch visualTheme {
        case "ember":
            return [Color(hex: 0x210E14), Color(hex: 0xC22F28).opacity(0.22), Color(hex: 0xFF9D2E).opacity(0.14)]
        case "blue":
            return [Color(hex: 0x0E1A2E), Color(hex: 0x1665D8).opacity(0.20), Color(hex: 0x26C6F0).opacity(0.13)]
        case "pink":
            return [Color(hex: 0x1F1022), Color(hex: 0xC935B8).opacity(0.20), Color(hex: 0xFF7597).opacity(0.13)]
        case "green":
            return [Color(hex: 0x0E1E19), Color(hex: 0x129E6E).opacity(0.20), Color(hex: 0x45D4B8).opacity(0.13)]
        case "orange":
            return [Color(hex: 0x20150F), Color(hex: 0xD9691E).opacity(0.20), Color(hex: 0xF5B841).opacity(0.13)]
        case "black":
            return [Color(hex: 0x121318), Color(hex: 0x262832).opacity(0.55), Color(hex: 0x16181F)]
        default:
            return [Color(hex: 0x12192E), Color(hex: 0x5E2EC9).opacity(0.19), Color(hex: 0xD442BA).opacity(0.13)]
        }
    }

    static var stroke: Color {
        if isLightTheme {
            switch visualTheme {
            case "blue": return Color(hex: 0xD4E2F5)
            case "pink": return Color(hex: 0xF2D4EA)
            case "green": return Color(hex: 0xCCEBE0)
            case "orange": return Color(hex: 0xF3DEC8)
            case "black": return Color(hex: 0xDCDEE4)
            case "ember": return Color(hex: 0xDFDAE6)
            default: return Color(hex: 0xE2D5F0)
            }
        }
        if isEmberTheme && !isPureBlackTheme { return Color(hex: 0x2A2535) }
        return isPureBlackTheme ? Color(hex: 0x1E1F26) : Color(hex: 0x272832)
    }

    static var purple: Color {
        switch visualTheme {
        case "blue": Color(hex: 0x1558C9)
        case "pink": Color(hex: 0xD94BCB)
        case "green": Color(hex: 0x149B6E)
        case "orange": Color(hex: 0xE07A22)
        case "black": isLightTheme ? Color(hex: 0x1C1D24) : Color(hex: 0x858590)
        case "ember": Color(hex: 0xFF5A1F)
        default: Color(hex: 0x823CFF)
        }
    }

    static var accentSecondary: Color {
        switch visualTheme {
        case "blue": Color(hex: 0x29A9F2)
        case "pink": Color(hex: 0xF056B0)
        case "green": Color(hex: 0x1AC88E)
        case "orange": Color(hex: 0xF3A648)
        case "black": isLightTheme ? Color(hex: 0x454754) : Color(hex: 0x545663)
        case "ember": Color(hex: 0xFFBA2E)
        default: Color(hex: 0xB846FF)
        }
    }

    static var heroGradient: [Color] {
        switch visualTheme {
        case "blue":
            return [Color(hex: 0x0B347A), Color(hex: 0x1558C9), Color(hex: 0x28BDEB)]
        case "pink":
            return [Color(hex: 0x641664), Color(hex: 0xC935B8), Color(hex: 0xFF7597)]
        case "green":
            return [Color(hex: 0x094735), Color(hex: 0x129E6E), Color(hex: 0x45D4B8)]
        case "orange":
            return [Color(hex: 0x6E2E0B), Color(hex: 0xD9691E), Color(hex: 0xF5B841)]
        case "black":
            return isPureBlackTheme
                ? [Color(hex: 0x0D0E12), Color(hex: 0x1A1C24), Color(hex: 0x2A2D38)]
                : [Color(hex: 0x14161D), Color(hex: 0x252834), Color(hex: 0x3D4152)]
        case "ember":
            return [Color(hex: 0x1E0812), Color(hex: 0xC22430), Color(hex: 0xFF5A1F), Color(hex: 0xFFBA2E)]
        default:
            return [Color(hex: 0x1E6BB8), Color(hex: 0x6E35D9), Color(hex: 0xD448C7)]
        }
    }

    static var lavender: Color {
        switch visualTheme {
        case "blue": isLightTheme ? Color(hex: 0x0E5EC8) : Color(hex: 0x38C8F4)
        case "pink": isLightTheme ? Color(hex: 0xB8259E) : Color(hex: 0xF4A3E8)
        case "green": isLightTheme ? Color(hex: 0x0A8159) : Color(hex: 0x97F1C7)
        case "orange": isLightTheme ? Color(hex: 0xC45912) : Color(hex: 0xFFD09C)
        case "black": isLightTheme ? Color(hex: 0x24262E) : Color(hex: 0xE0E0E8)
        case "ember": isLightTheme ? Color(hex: 0xD24813) : Color(hex: 0xFFAD46)
        default: isLightTheme ? Color(hex: 0x6E27CE) : Color(hex: 0xD7B9FF)
        }
    }
    static var pink: Color { isLightTheme ? Color(hex: 0xB8249E) : Color(hex: 0xEF55C6) }
    static var green: Color { isLightTheme ? Color(hex: 0x07885F) : Color(hex: 0x10C878) }
    static var muted: Color { isLightTheme ? Color(hex: 0x5E566E) : Color(hex: 0x9B91AE) }
    static var text: Color { isLightTheme ? Color(hex: 0x15111E) : Color(hex: 0xF7F2FF) }
    static var track: Color { isLightTheme ? Color(hex: 0xE2DCEC) : Color(hex: 0x343540) }
}

extension Color {
    init(hex: UInt) { self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255) }
}

private let boraCurrencyFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = "INR"
    formatter.locale = Locale(identifier: "en_IN")
    formatter.maximumFractionDigits = 0
    return formatter
}()

func money(_ value: Double) -> String {
    guard value.isFinite else { return "₹0" }
    return boraCurrencyFormatter.string(from: NSNumber(value: value)) ?? "₹0"
}
