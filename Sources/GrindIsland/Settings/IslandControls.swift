import AppKit
import SwiftUI

/// Settings controls drawn in the island's own look (black, translucent white, springy), instead of AppKit's.
enum IslandStyleKit {
    static let accent = Color(red: 0.35, green: 0.8, blue: 1.0)     // the island's cyan (譯, selected states)
    static let on = Color(red: 0.3, green: 0.8, blue: 0.45)         // the island's green (allow, charging)
    static let card = Color.white.opacity(0.06)
    static let cardLine = Color.white.opacity(0.07)
    static let secondary = Color.white.opacity(0.5)
    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.75)
}

extension View {
    /// The name of an icon-only button: its tooltip, and what VoiceOver says.
    func named(_ name: LocalizedStringKey) -> some View { help(name).accessibilityLabel(Text(name)) }
}

/// A pill switch: grey track, green when on, a white knob that springs across.
struct IslandSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
        HStack(spacing: 10) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? IslandStyleKit.on : Color.white.opacity(0.14))
                Circle().fill(Color.white).padding(2.5).shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
            }
            .frame(width: 36, height: 21)
            .animation(IslandStyleKit.spring, value: configuration.isOn)
        }
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The system's own switch style inside, or this style would represent itself for ever.
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

/// Choices in one capsule; the chosen one sits on a white pill that slides to it.
struct IslandSegmented<T: Hashable>: View {
    @Binding var selection: T
    let options: [(value: T, label: String)]
    /// The small version used inside the island (page switches at the bottom of a page).
    var compact = false
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let o = options[i], chosen = o.value == selection
                Button { withAnimation(IslandStyleKit.spring) { selection = o.value } } label: {
                Text(o.label).font(.system(size: compact ? 10.5 : 12, weight: chosen ? .semibold : .medium))
                    .foregroundColor(chosen ? .black : .white.opacity(0.75))
                    .frame(maxWidth: .infinity).padding(.vertical, compact ? 3 : 5)
                    .background {
                        if chosen { Capsule().fill(Color.white.opacity(0.92)).matchedGeometryEffect(id: "pill", in: ns) }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}

/// A thin track with a cyan fill and a white knob; drag or click anywhere on it, or use the arrow keys.
struct IslandSlider: View {
    let name: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0
    /// Values the thumb snaps to when dragged within `snap` (a share of the range) of them, marked on the track.
    var detents: [Double] = []
    var snap: Double = 0.03

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, span = range.upperBound - range.lowerBound
            let f = CGFloat((value - range.lowerBound) / span)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14)).frame(height: 4)
                Capsule().fill(IslandStyleKit.accent).frame(width: max(4, w * f), height: 4)
                ForEach(detents.filter { $0 > range.lowerBound && $0 < range.upperBound }, id: \.self) { d in
                    let x = (w - 14) * CGFloat((d - range.lowerBound) / span) + 7
                    Circle().fill(Color.white.opacity(d <= value ? 0.75 : 0.35)).frame(width: 3, height: 3).offset(x: x - 1.5)
                }
                Circle().fill(Color.white).frame(width: 14, height: 14).shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .offset(x: (w - 14) * f)
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let t = min(max(Double(d.location.x / max(w, 1)), 0), 1)
                var v = range.lowerBound + t * span
                if step > 0 { v = (v / step).rounded() * step }
                // Holding ⌥ turns snapping off for fine values next to a detent.
                let free = NSEvent.modifierFlags.contains(.option)
                let snapped = free ? v : Self.snapped(v, to: detents, within: snap * span)
                if snapped != v, snapped != value {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                value = min(max(snapped, range.lowerBound), range.upperBound)
            })
        }
        .frame(height: 18)
        .focusable(interactions: .activate)   // in the Tab order when the system's keyboard navigation is on
        .onMoveCommand { d in
            if d == .left || d == .right { value = Self.nudged(value, by: d == .right ? 1 : -1, in: range, step: step) }
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { value = Self.nudged($0, by: 0, in: range, step: step) }), in: range) { Text(name) }
        }
    }

    /// One arrow key press: a step, or a twentieth of the range when the slider has none.
    static func nudged(_ v: Double, by n: Double, in range: ClosedRange<Double>, step: Double) -> Double {
        let s = step > 0 ? step : (range.upperBound - range.lowerBound) / 20
        let moved = v + n * s
        return min(max(step > 0 ? (moved / step).rounded() * step : moved, range.lowerBound), range.upperBound)
    }

    /// `v` moved to the nearest detent when it is within `within` of one.
    static func snapped(_ v: Double, to detents: [Double], within: Double) -> Double {
        guard let near = detents.min(by: { abs($0 - v) < abs($1 - v) }), abs(near - v) <= within else { return v }
        return near
    }
}

/// A small capsule button; `.danger` is red for removing things.
struct IslandButton: ButtonStyle {
    var danger = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold))
            .foregroundColor(danger ? Color(red: 1, green: 0.45, blue: 0.45) : .white)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.2 : 0.1)))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A drop-down whose closed state is a capsule with the current choice (the open menu is the system's).
struct IslandMenu<T: Hashable>: View {
    @Binding var selection: T
    let options: [(value: T, label: String)]

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { i in
                Button(options[i].label) { selection = options[i].value }
            }
        } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.value == selection }?.label ?? String(describing: selection))   // e.g. an unplugged display's name
                    .font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}
