import SwiftUI
import BotsCore

enum Palette {
    static let canvas = Color(hex: "#111111")
    static let surface = Color(hex: "#191919")
    static let outline = Color(hex: "#343438")
    static let primary = Color(hex: "#F3F3F3")
    static let secondary = Color(hex: "#96969B")
    static let link = Color(hex: "#7DB8FF")
    static let sendAction = Color(hex: "#D70F31")
    // The app's white tint would hide a switch's white thumb.
    static let switchOn = Color.green
}

enum BotMotion {
    static func feedback(duration: Double) -> Animation {
        .timingCurve(0.23, 1, 0.32, 1, duration: duration)
    }
}

/// Keep mobile search and chat controls aligned above the home indicator,
/// with additional clearance while their keyboard is visible.
enum InputBarLayout {
    static func bottomPadding(isFocused: Bool) -> CGFloat { isFocused ? 6 : -6 }
}

/// Native press feedback starts on touch-down; no custom gesture competes
/// with scrolling, context menus, or the system's cancel-by-dragging behavior.
struct BotPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : BotMotion.feedback(duration: configuration.isPressed ? 0.16 : 0.10), value: configuration.isPressed)
    }
}

struct ChromeSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        if reduceTransparency || contrast == .increased { Palette.canvas }
        else if #available(iOS 26, macOS 26, *) { Color.clear }
        else { Rectangle().fill(.ultraThinMaterial).overlay(Palette.canvas.opacity(0.72)) }
    }
}

/// Glass belongs to floating controls, not the roster or message content.
/// Keep older systems and accessibility appearances opaque and outlined.
private struct BotControlSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *), !reduceTransparency, contrast != .increased {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(Palette.surface, in: shape)
                .overlay(shape.stroke(Palette.outline, lineWidth: 1))
        }
    }
}

extension View {
    func botWindowChrome() -> some View { modifier(BotWindowChrome()) }
    func botControlSurface<S: Shape>(in shape: S) -> some View {
        modifier(BotControlSurface(shape: shape))
    }

    /// Keep the same native bar throughout an interactive push/pop, including
    /// a cancelled back swipe. Per-screen hidden/automatic bars flicker here.
    @ViewBuilder func botNavigationChrome() -> some View {
        #if os(iOS)
        self.toolbar(.visible, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
        #else
        self
        #endif
    }
}

private struct BotWindowChrome: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        #if os(macOS)
        content.toolbarBackground(Palette.canvas, for: .windowToolbar)
            .toolbarBackground(reduceTransparency || contrast == .increased ? .visible : .hidden, for: .windowToolbar)
        #else
        content
        #endif
    }
}

/// Use native glass interaction without stacking a custom scale animation on
/// top or changing the existing hit target. Reduced Motion uses static feedback.
struct BotChromeButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26, macOS 26, *), !reduceTransparency, contrast != .increased {
            configuration.label
                .opacity(reduceMotion && configuration.isPressed ? 0.65 : 1)
                .glassEffect(.regular.interactive(!reduceMotion), in: Circle())
        } else {
            configuration.label
                .botControlSurface(in: Circle())
                .opacity(configuration.isPressed ? 0.65 : 1)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .animation(reduceMotion ? nil : BotMotion.feedback(duration: configuration.isPressed ? 0.16 : 0.10), value: configuration.isPressed)
        }
    }
}

/// Render neighboring glass controls together without merging separate targets.
struct BotChromeGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        if #available(iOS 26, macOS 26, *) {
            GlassEffectContainer(spacing: 0, content: content)
        } else { content() }
    }
}

extension Color {
    init(hex: String) {
        let text = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt64(text, radix: 16) ?? 0x08B8AC
        self.init(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

struct BotFace: View {
    var color: String
    var shape: Int
    var size: CGFloat = 48
    var body: some View {
        ZStack {
            FaceSilhouette(kind: shape).fill(Color(hex: color))
            HStack(spacing: size * 0.07) {
                Capsule().frame(width: size * 0.08, height: size * 0.19)
                Capsule().frame(width: size * 0.08, height: size * 0.19)
            }
            .foregroundStyle(Color.black.opacity(0.9))
            .rotationEffect(.degrees(-20))
            .offset(x: shape == 8 ? 0 : size * 0.09, y: shape == 8 ? size * 0.08 : -size * 0.08)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Keep identity portraits consistent across platforms, chats, and details.
struct IdentityFace: View {
    let bot: Bot
    var size: CGFloat = 48
    var body: some View {
        BotFace(color: bot.color, shape: bot.shape, size: size)
    }
}

struct BotThinkingIndicator: View {
    let bot: Bot
    /// The desktop transcript pauses the motion while the row is scrolled away.
    var animating = true
    @ScaledMetric(relativeTo: .callout) private var faceSize = 24.0

    var body: some View {
        HStack(spacing: 10) {
            IdentityFace(bot: bot, size: faceSize)
                .thinking(animating)
                .frame(width: faceSize + 6, height: faceSize + 6)
            Text("Thinking…").font(.callout).foregroundStyle(Palette.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(bot.name) is thinking")
        .accessibilityIdentifier("bot-thinking")
    }
}

extension View {
    /// Gently rocks a bot's face while it works, unless Reduce Motion is on.
    func thinking(_ active: Bool) -> some View { modifier(ThinkingRock(active: active)) }
}

private struct ThinkingRock: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false

    func body(content: Content) -> some View {
        Group {
            if !active || reduceMotion || scenePhase != .active || !visible {
                content
            } else {
                content
                    .phaseAnimator([false, true]) { face, raised in
                        face
                            .rotationEffect(.degrees(raised ? 8 : -8))
                            .scaleEffect(raised ? 1.04 : 0.96)
                            .offset(y: raised ? -2 : 1)
                    } animation: { _ in .easeInOut(duration: 0.8) }
            }
        }
        // Keep the portrait's local animation separate from its row's
        // position when the sidebar or conversation width changes.
        .geometryGroup()
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

/// The rail keeps its compact default appearance, but gives large text room
/// without changing the avatar or reducing the user's chosen font size.
struct PinnedBotLabel: View {
    let bot: Bot
    var unread = false
    var working = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var labelWidth = 75.0

    var body: some View {
        VStack(spacing: 9) {
            BotFace(color: bot.color, shape: bot.shape, size: 58)
                .thinking(working)
                .overlay(alignment: .bottomTrailing) {
                    if unread {
                        Circle().fill(.blue).frame(width: 9, height: 9)
                            .overlay(Circle().stroke(Palette.canvas, lineWidth: 2))
                    }
                }
            Text(bot.name).font(.caption).foregroundStyle(Palette.secondary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
        }.frame(width: labelWidth)
    }
}

private struct FaceSilhouette: Shape {
    let kind: Int
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: rect.width * 0.03, dy: rect.height * 0.03)
        switch kind {
        case 1:
            let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: -.pi / 10).translatedBy(x: -rect.midX, y: -rect.midY)
            return RoundedRectangle(cornerRadius: rect.width * 0.12).path(in: rect.insetBy(dx: rect.width * 0.12, dy: rect.height * 0.12)).applying(transform)
        case 2:
            let points = (0..<12).map { i in
                let angle = Double(i) * .pi / 6 - .pi / 2
                let radius = (i.isMultiple(of: 2) ? 0.49 : 0.30) * r.width
                return CGPoint(x: r.midX + cos(angle) * radius, y: r.midY + sin(angle) * radius)
            }
            return roundedPolygon(points, smoothing: 0.25)
        case 3:
            var p = Path()
            // Four rounded lobes, drawn as one outline so the eyes stay quiet.
            p.move(to: CGPoint(x: 0.5, y: 0.13))
            p.addCurve(to: CGPoint(x: 0.87, y: 0.5), control1: CGPoint(x: 0.91, y: -0.13), control2: CGPoint(x: 1.13, y: 0.25))
            p.addCurve(to: CGPoint(x: 0.5, y: 0.87), control1: CGPoint(x: 1.13, y: 0.91), control2: CGPoint(x: 0.75, y: 1.13))
            p.addCurve(to: CGPoint(x: 0.13, y: 0.5), control1: CGPoint(x: 0.09, y: 1.13), control2: CGPoint(x: -0.13, y: 0.75))
            p.addCurve(to: CGPoint(x: 0.5, y: 0.13), control1: CGPoint(x: -0.13, y: 0.09), control2: CGPoint(x: 0.25, y: -0.13))
            p.closeSubpath()
            return p.applying(CGAffineTransform(translationX: r.minX, y: r.minY).scaledBy(x: r.width, y: r.height))
        case 4:
            let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: -.pi / 10).translatedBy(x: -rect.midX, y: -rect.midY)
            return Capsule().path(in: r.insetBy(dx: 0, dy: r.height * 0.15)).applying(transform)
        case 5:
            let points = [CGPoint(x: 0.13, y: 0.86), CGPoint(x: 0.02, y: 0.48), CGPoint(x: 0.31, y: 0.04), CGPoint(x: 0.64, y: 0.06), CGPoint(x: 0.99, y: 0.72), CGPoint(x: 0.84, y: 0.89)]
                .map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) }
            return roundedPolygon(points, smoothing: 0.22)
        case 6:
            return Circle().path(in: r)
        case 7:
            var p = Path()
            p.move(to: CGPoint(x: 0.5, y: 0.94))
            p.addCurve(to: CGPoint(x: 0.04, y: 0.34), control1: CGPoint(x: 0.35, y: 0.80), control2: CGPoint(x: 0.04, y: 0.58))
            p.addCurve(to: CGPoint(x: 0.5, y: 0.18), control1: CGPoint(x: 0.04, y: 0.02), control2: CGPoint(x: 0.34, y: -0.04))
            p.addCurve(to: CGPoint(x: 0.96, y: 0.34), control1: CGPoint(x: 0.66, y: -0.04), control2: CGPoint(x: 0.96, y: 0.02))
            p.addCurve(to: CGPoint(x: 0.5, y: 0.94), control1: CGPoint(x: 0.96, y: 0.58), control2: CGPoint(x: 0.65, y: 0.80))
            p.closeSubpath()
            return p.applying(CGAffineTransform(translationX: r.minX, y: r.minY).scaledBy(x: r.width, y: r.height))
        case 8, 9:
            let vertices = kind == 8 ? 3 : 4
            let points = (0..<vertices).map { i in
                let angle = Double(i) * 2 * .pi / Double(vertices) - .pi / 2
                return CGPoint(x: r.midX + cos(angle) * r.width * 0.5, y: r.midY + sin(angle) * r.height * 0.5)
            }
            return roundedPolygon(points, smoothing: 0.16)
        case 10, 11:
            // A continuous petal outline keeps the eyes on one solid face.
            let lobes = kind == 10 ? 5.0 : 10.0
            let amplitude = kind == 10 ? 0.09 : 0.035
            let points = (0..<240).map { i in
                let angle = Double(i) * 2 * .pi / 240 - .pi / 2
                let radius = 0.45 + amplitude * cos(lobes * (angle + .pi / 2))
                return CGPoint(x: r.midX + cos(angle) * radius * r.width, y: r.midY + sin(angle) * radius * r.height)
            }
            var p = Path(); p.addLines(points); p.closeSubpath(); return p
        default:
            var p = Path()
            p.move(to: CGPoint(x: r.width * 0.25, y: r.minY))
            p.addCurve(to: CGPoint(x: r.maxX, y: r.height * 0.64), control1: CGPoint(x: r.width * 0.75, y: -r.height * 0.06), control2: CGPoint(x: r.maxX, y: r.height * 0.3))
            p.addCurve(to: CGPoint(x: r.minX, y: r.height * 0.7), control1: CGPoint(x: r.maxX, y: r.height * 1.25), control2: CGPoint(x: -r.width * 0.18, y: r.height * 1.05))
            p.addQuadCurve(to: CGPoint(x: r.width * 0.25, y: r.minY), control: CGPoint(x: r.width * 0.08, y: r.height * 0.15))
            return p
        }
    }

    private func roundedPolygon(_ points: [CGPoint], smoothing: CGFloat) -> Path {
        var path = Path()
        func approach(_ corner: CGPoint, from other: CGPoint) -> CGPoint {
            CGPoint(x: corner.x + (other.x - corner.x) * smoothing, y: corner.y + (other.y - corner.y) * smoothing)
        }
        for i in points.indices {
            let previous = points[(i + points.count - 1) % points.count]
            let next = points[(i + 1) % points.count]
            let start = approach(points[i], from: previous)
            if i == 0 { path.move(to: start) } else { path.addLine(to: start) }
            path.addQuadCurve(to: approach(points[i], from: next), control: points[i])
        }
        path.closeSubpath()
        return path
    }
}

struct RoundControl: View {
    let icon: String
    let label: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 22))
                .frame(width: 46, height: 46).contentShape(Circle())
        }
            .buttonStyle(BotChromeButtonStyle()).accessibilityLabel(label)
    }
}

struct BotRow: View {
    var bot: Bot
    var unread: Bool
    var working = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var nameSize = 18.0
    @ScaledMetric(relativeTo: .callout) private var previewSize = 16.0
    @ScaledMetric(relativeTo: .caption) private var dateSize = 13.0
    var body: some View {
        HStack(spacing: 14) {
            BotFace(color: bot.color, shape: bot.shape)
                .thinking(working)
                .overlay(alignment: .bottomTrailing) { if unread { Circle().fill(.blue).frame(width: 9, height: 9).overlay(Circle().stroke(Palette.canvas, lineWidth: 2)) } }
            VStack(alignment: .leading, spacing: 6) {
                if typeSize.isAccessibilitySize {
                    Text(bot.name).font(.system(size: nameSize)).fixedSize(horizontal: false, vertical: true)
                    if bot.lastActive > 0 { Text(timestamp).font(.system(size: dateSize)).foregroundStyle(Palette.secondary) }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(bot.name).font(.system(size: nameSize)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        if bot.lastActive > 0 { Text(timestamp).font(.system(size: dateSize)).foregroundStyle(Palette.secondary).lineLimit(1).layoutPriority(1) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(working ? "Thinking…" : bot.displayPreview).font(.system(size: previewSize)).foregroundStyle(Palette.secondary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 15).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(botListStatus(unread: unread, working: working))
    }
    private var timestamp: String {
        let date = Date(timeIntervalSince1970: bot.lastActive)
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Date().timeIntervalSince(date) < 6 * 86400 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// What VoiceOver says about a bot in the list, after its name and preview.
func botListStatus(unread: Bool, working: Bool) -> String {
    [working ? "Thinking" : nil, unread ? "Unread" : nil].compactMap { $0 }.joined(separator: ", ")
}
