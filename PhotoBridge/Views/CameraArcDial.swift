import SwiftUI

struct CameraArcDial: View {
    let setting: CameraControlSetting
    let canAdjust: Bool
    let onInteraction: () -> Void
    let onCommit: (CameraControlOption) -> Void
    let onClose: () -> Void
    var onInteractionEnded: () -> Void = {}
    var neighbors: [CameraControlSetting] = []
    var onSelectNeighbor: (CameraControlSetting) -> Void = { _ in }

    @GestureState private var isDragging = false
    @State private var dragPosition: Double?

    private var currentIndex: Int { setting.options.firstIndex(where: \.isSelected) ?? 0 }
    private var dialPosition: Double { dragPosition ?? Double(currentIndex) }
    private var displayedIndex: Int { Int(dialPosition.rounded()) }
    private var isAdjustable: Bool { canAdjust && setting.options.count > 1 }
    private var displayedValue: String {
        guard dragPosition != nil, setting.options.indices.contains(displayedIndex) else { return setting.value }
        return setting.options[displayedIndex].title
    }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width > 0, geometry.size.height > 0 {
                dialBody(FinderArc(size: geometry.size))
            }
        }
        .sensoryFeedback(.selection, trigger: displayedIndex) { _, _ in isDragging }
        .onChange(of: isDragging) { _, active in
            if !active, dragPosition != nil {
                dragPosition = nil
                onInteractionEnded()
            }
        }
        .onChange(of: setting.options.map(\.id)) { _, _ in
            if dragPosition != nil {
                dragPosition = nil
                onInteractionEnded()
            }
        }
    }

    private func dialBody(_ arc: FinderArc) -> some View {
        ZStack(alignment: .topLeading) {
            rails(arc)
                .shadow(color: .black.opacity(0.85), radius: 2)
                .accessibilityHidden(true)
                .allowsHitTesting(false)

            readout(arc)
                .shadow(color: .black.opacity(0.9), radius: 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(setting.title)
                .accessibilityValue(displayedValue)
                .accessibilityHint(setting.limitation ?? "")
                .accessibilityAction(named: "收起参数", onClose)
                .accessibilityHidden(isAdjustable)
                .allowsHitTesting(false)

            if isAdjustable {
                let hitArea = FinderArcHitShape(arc: arc)
                hitArea
                    .fill(.clear)
                    .contentShape(hitArea)
                    .gesture(sweep(arc))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(setting.title)
                    .accessibilityValue(displayedValue)
                    .accessibilityHint("沿弧线滑动，松手后应用。")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: commit(currentIndex + 1)
                        case .decrement: commit(currentIndex - 1)
                        @unknown default: break
                        }
                    }
                    .accessibilityAction(named: "收起参数", onClose)
            }

            if arc.size.height >= 260 {
                ForEach(Array(neighbors.enumerated()), id: \.element.id) { offset, neighbor in
                    neighborButton(neighbor, at: arc.neighborCenter(isOuter: offset == 0))
                }
            }
        }
        .frame(width: arc.size.width, height: arc.size.height)
    }

    private func neighborButton(_ neighbor: CameraControlSetting, at anchor: CGPoint) -> some View {
        Button { onSelectNeighbor(neighbor) } label: {
            Text(CameraFinderHUD.shortTitle(neighbor))
                .font(.caption2.weight(.medium))
                .foregroundStyle(CameraFinderInk.primary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.black.opacity(0.58), in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 1) }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .position(anchor)
        .accessibilityLabel(neighbor.title)
        .accessibilityValue(neighbor.value)
        .accessibilityHint("切换到这条刻度")
    }

    private func rails(_ arc: FinderArc) -> some View {
        ZStack(alignment: .topLeading) {
            arc.band()
                .fill(.black.opacity(0.16))
            ForEach([-1.0, 1.0, 2.0], id: \.self) { track in
                arc.rail(radialOffset: arc.railGap * track, limit: arc.edgeSweep)
                    .stroke(.white.opacity(track == 2 ? 0.20 : 0.34), lineWidth: 0.75)
            }
            arc.rail(limit: arc.edgeSweep)
                .stroke(CameraFinderInk.accent.opacity(0.83), lineWidth: 1.3)

            ForEach(ticks(on: arc), id: \.self) { index in
                let angle = (Double(index) - dialPosition) * arc.tickAngle
                let isMajor = abs(index - currentIndex).isMultiple(of: 2)
                Path { path in
                    path.move(to: arc.point(angle, radialOffset: -4))
                    path.addLine(to: arc.point(angle, radialOffset: isMajor ? 5 : 2))
                }
                .stroke(.white.opacity(isMajor ? 0.92 : 0.57), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))

                if isMajor, abs(angle) > arc.tickAngle * 0.55 {
                    tickLabel(setting.options[index].title, angle: angle, on: arc)
                }
            }

            Path { path in
                path.move(to: arc.point(0, radialOffset: -8))
                path.addLine(to: arc.point(0, radialOffset: 8))
            }
            .stroke(CameraFinderInk.accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))

            Circle()
                .fill(CameraFinderInk.accent)
                .frame(width: 5, height: 5)
                .position(arc.point(0, radialOffset: -14))
        }
    }

    private func readout(_ arc: FinderArc) -> some View {
        VStack(alignment: arc.isWide ? .trailing : .center, spacing: 3) {
            Text(setting.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.90))
            Text(displayedValue)
                .font(.system(size: arc.isWide ? 33 : 30, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
                .contentTransition(.numericText())
            if let limitation = setting.limitation {
                Text(limitation)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(CameraFinderInk.accent)
                    .multilineTextAlignment(arc.isWide ? .trailing : .center)
                    .lineLimit(2)
            }
        }
        .frame(width: arc.readoutWidth, alignment: arc.isWide ? .trailing : .center)
        .position(arc.readoutCenter)
    }

    private func tickLabel(_ title: String, angle: Double, on arc: FinderArc) -> some View {
        let anchor = arc.point(angle, radialOffset: arc.isWide ? -16 : 16)
        return Text(title)
            .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(width: arc.isWide ? 78 : 57, alignment: arc.isWide ? .leading : .center)
            .position(x: anchor.x + (arc.isWide ? 39 : 0), y: anchor.y)
    }

    private func ticks(on arc: FinderArc) -> [Int] {
        let radius = Int(ceil(arc.tickSweep / arc.tickAngle))
        let low = max(0, displayedIndex - radius)
        let high = min(setting.options.count - 1, displayedIndex + radius)
        guard low <= high else { return [] }
        return (low...high).filter { abs(Double($0) - dialPosition) * arc.tickAngle <= arc.tickSweep }
    }

    private func sweep(_ arc: FinderArc) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .local)
            .updating($isDragging) { _, active, _ in active = true }
            .onChanged { value in
                if dragPosition == nil { onInteraction() }
                dragPosition = position(for: value, on: arc)
            }
            .onEnded { value in
                let index = Int(position(for: value, on: arc).rounded())
                dragPosition = nil
                commit(index)
            }
    }

    private func position(for drag: DragGesture.Value, on arc: FinderArc) -> Double {
        let steps = (arc.angle(at: drag.startLocation) - arc.angle(at: drag.location)) / arc.tickAngle
        return min(max(Double(currentIndex) + steps, 0), Double(setting.options.count - 1))
    }

    private func commit(_ index: Int) {
        guard setting.options.indices.contains(index) else {
            onInteractionEnded()
            return
        }
        onCommit(setting.options[index])
    }
}

private struct FinderArcHitShape: Shape {
    let arc: FinderArc

    func path(in rect: CGRect) -> Path {
        arc.rail(limit: arc.tickSweep).strokedPath(StrokeStyle(lineWidth: 58, lineCap: .round))
    }
}

private struct FinderArc {
    let size: CGSize

    var isWide: Bool { size.width >= 540 && size.width > size.height * 1.22 }
    var railGap: Double { isWide ? min(43, size.width / 17) : min(33, size.height / 11) }
    var edgeSweep: Double { isWide ? .pi / 3 : min(1.24, angle(forCrossAxisDistance: size.width * 0.55)) }
    var tickSweep: Double {
        if isWide {
            return angle(forCrossAxisDistance: max(26, (size.height - 95) / 2))
        }
        return min(0.98, angle(forCrossAxisDistance: size.width * 0.38))
    }
    var tickAngle: Double { tickSweep / (isWide && size.height < 240 ? 3.3 : 4.3) }

    var readoutWidth: Double { isWide ? min(size.width * 0.28, 240) : min(size.width * 0.74, 270) }
    var readoutCenter: CGPoint {
        isWide
            ? CGPoint(x: pin.x - 25 - readoutWidth / 2, y: pin.y)
            : CGPoint(x: pin.x, y: pin.y - 47)
    }

    private var radius: Double { isWide ? size.width * 0.39 : max(size.width * 0.66, 160) }
    private var center: CGPoint {
        isWide
            ? CGPoint(x: pin.x + radius, y: pin.y)
            : CGPoint(x: pin.x, y: pin.y + radius)
    }
    private var pin: CGPoint {
        isWide
            ? CGPoint(x: size.width * 0.54, y: size.height / 2 + 25)
            : CGPoint(x: size.width / 2, y: max(124, min(size.height * 0.58, size.height - 116)))
    }

    func point(_ angle: Double, radialOffset: Double = 0) -> CGPoint {
        let distance = radius + radialOffset
        if isWide {
            return CGPoint(x: center.x - distance * cos(angle), y: center.y + distance * sin(angle))
        }
        return CGPoint(x: center.x + distance * sin(angle), y: center.y - distance * cos(angle))
    }

    func angle(at point: CGPoint) -> Double {
        if isWide {
            return atan2(point.y - center.y, max(1, center.x - point.x))
        }
        return atan2(point.x - center.x, max(1, center.y - point.y))
    }

    func neighborCenter(isOuter: Bool) -> CGPoint {
        let angle = tickSweep * (isOuter ? -0.94 : 0.94)
        let anchor = point(angle, radialOffset: railGap * (isOuter ? 2 : -1))
        return CGPoint(
            x: min(max(anchor.x, 42), size.width - 42),
            y: min(max(anchor.y, 78), size.height - (isWide ? 26 : 92))
        )
    }

    func rail(radialOffset: Double = 0, limit: Double) -> Path {
        Path { path in
            path.addLines(samples(radialOffset: radialOffset, limit: limit))
        }
    }

    func band() -> Path {
        Path { path in
            let outer = samples(radialOffset: railGap * 0.53, limit: edgeSweep)
            let inner = samples(radialOffset: -railGap * 0.53, limit: edgeSweep)
            path.addLines(outer + inner.reversed())
            path.closeSubpath()
        }
    }

    private func samples(radialOffset: Double, limit: Double) -> [CGPoint] {
        (0...48).map { step in point((Double(step) / 24 - 1) * limit, radialOffset: radialOffset) }
    }

    private func angle(forCrossAxisDistance length: Double) -> Double {
        asin(min(0.94, length / radius))
    }
}
