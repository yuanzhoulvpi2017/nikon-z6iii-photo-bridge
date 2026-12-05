import SwiftUI

struct CameraCaptureDock: View {
    enum Presentation {
        case dashboard, finderBottom, finderSide
    }

    @ObservedObject var controller: CameraControl
    let canUseCamera: Bool
    let onOpenGallery: () -> Void
    let onOpenImported: () -> Void
    var presentation: Presentation = .dashboard

    @State private var shutterDelay = 0

    private let shutterDelays = [0, 2, 5, 10]

    private var isFinder: Bool { presentation != .dashboard }

    var body: some View {
        Group {
            switch presentation {
            case .dashboard: dashboardDock
            case .finderBottom: finderBottom
            case .finderSide: finderSide
            }
        }
        .buttonStyle(.plain)
    }

    private var dashboardDock: some View {
        HStack(spacing: 4) {
            galleryButton
                .frame(maxWidth: .infinity)

            autofocusButton
                .frame(maxWidth: .infinity)

            shutterButton

            timerMenu
                .frame(maxWidth: .infinity)

            liveViewButton
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .frame(height: 78)
        .background {
            ControlPalette.background
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(ControlPalette.line)
                        .frame(height: 1)
                }
        }
    }

    private var finderBottom: some View {
        HStack(spacing: 2) {
            galleryButton.frame(maxWidth: .infinity)
            autofocusButton.frame(maxWidth: .infinity)
            shutterButton
            timerMenu.frame(maxWidth: .infinity)
            liveViewButton.frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: 380)
    }

    private var finderSide: some View {
        VStack(spacing: 4) {
            autofocusButton
            shutterButton
            timerMenu
            liveViewButton
        }
    }

    private var cameraActionsAvailable: Bool {
        canUseCamera && !controller.isBusy && controller.countdownRemaining == nil
    }

    private var galleryButton: some View {
        Menu {
            Button("相机图库", systemImage: "photo.on.rectangle", action: onOpenGallery)
            Button("已导入", systemImage: "tray.and.arrow.down", action: onOpenImported)
        } label: {
            actionLabel(title: "图库", symbol: "photo.on.rectangle")
        } primaryAction: {
            onOpenGallery()
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("相机图库")
        .accessibilityHint("长按可打开已导入")
        .accessibilityAction(named: Text("查看已导入"), onOpenImported)
    }

    private var autofocusButton: some View {
        Button {
            Task { await controller.autofocus() }
        } label: {
            actionLabel(title: "AF-ON", symbol: "scope", finderMark: "AF")
        }
        .disabled(!cameraActionsAvailable || !controller.canAutofocus)
        .accessibilityLabel("自动对焦 AF-ON")
    }

    private var shutterButton: some View {
        let remaining = controller.countdownRemaining
        let isEnabled = cameraActionsAvailable && controller.canCapture
        let isCountingDown = remaining != nil

        return Button {
            if isCountingDown {
                controller.cancelCountdown()
            } else {
                let delay = shutterDelay
                Task { await controller.capture(after: delay) }
            }
        } label: {
            if isFinder {
                finderShutter(isEnabled: isEnabled, remaining: remaining)
            } else {
                dashboardShutter(isEnabled: isEnabled, remaining: remaining)
            }
        }
        .disabled(!isEnabled && !isCountingDown)
        .accessibilityLabel(isCountingDown ? "取消拍摄倒计时" : "释放快门")
        .accessibilityValue(shutterAccessibilityValue)
    }

    private func dashboardShutter(isEnabled: Bool, remaining: Int?) -> some View {
        let available = isEnabled || remaining != nil
        return ZStack {
            Circle()
                .strokeBorder(available ? ControlPalette.accent : ControlPalette.line, lineWidth: 1.5)
                .frame(width: 63, height: 63)

            Circle()
                .fill(available ? ControlPalette.accent : ControlPalette.raised)
                .frame(width: 53, height: 53)

            if let remaining {
                Text(remaining.formatted())
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .contentTransition(.numericText())
            } else {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 23, weight: .medium))
            }
        }
        .foregroundStyle(available ? ControlPalette.background : ControlPalette.secondary)
        .frame(width: 70, height: 66)
        .contentShape(Rectangle())
    }

    private func finderShutter(isEnabled: Bool, remaining: Int?) -> some View {
        let available = isEnabled || remaining != nil
        return ZStack {
            Circle()
                .fill(.black.opacity(0.56))
            Circle()
                .strokeBorder(CameraFinderInk.primary.opacity(available ? 0.9 : 0.30), lineWidth: 1.5)
            Circle()
                .fill(CameraFinderInk.primary.opacity(available ? 0.98 : 0.31))
                .padding(5)
            if let remaining {
                Text(remaining.formatted())
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(CameraFinderInk.background)
                    .contentTransition(.numericText())
            }
        }
        .frame(width: 60, height: 60)
        .contentShape(Circle())
    }

    private var shutterAccessibilityValue: String {
        if let remaining = controller.countdownRemaining {
            return "\(remaining) 秒后拍摄"
        }
        return shutterDelay == 0 ? "" : "定时 \(shutterDelay) 秒"
    }

    private var timerMenu: some View {
        Menu {
            Picker("拍摄倒计时", selection: $shutterDelay) {
                ForEach(shutterDelays, id: \.self) { seconds in
                    Text(seconds == 0 ? "关闭" : "\(seconds) 秒").tag(seconds)
                }
            }
        } label: {
            actionLabel(
                title: shutterDelay == 0 ? "定时" : "\(shutterDelay) 秒",
                symbol: "timer",
                selected: shutterDelay != 0,
                finderMark: shutterDelay == 0 ? nil : "\(shutterDelay)s"
            )
        }
        .menuIndicator(.hidden)
        .disabled(!cameraActionsAvailable || !controller.canCapture)
        .accessibilityLabel("拍摄倒计时")
        .accessibilityValue(shutterDelay == 0 ? "关闭" : "\(shutterDelay) 秒")
    }

    private var liveViewButton: some View {
        Button {
            Task {
                if controller.isLiveViewOn {
                    await controller.stopLiveView()
                } else {
                    await controller.startLiveView()
                }
            }
        } label: {
            actionLabel(
                title: controller.isLiveViewOn ? "结束" : "取景",
                symbol: controller.isLiveViewOn ? "stop.fill" : "viewfinder",
                selected: controller.isLiveViewOn
            )
        }
        .disabled(!cameraActionsAvailable || !controller.canLiveView)
        .accessibilityLabel(controller.isLiveViewOn ? "结束实时取景" : "开始实时取景")
    }

    @ViewBuilder
    private func actionLabel(title: String, symbol: String, selected: Bool = false, finderMark: String? = nil) -> some View {
        if isFinder {
            FinderCaptureLabel(symbol: symbol, mark: finderMark, selected: selected)
                .accessibilityLabel(title)
        } else {
            CaptureDockLabel(title: title, symbol: symbol, selected: selected)
        }
    }
}

private struct FinderCaptureLabel: View {
    let symbol: String
    let mark: String?
    let selected: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Group {
            if let mark {
                Text(mark).font(.caption.weight(.semibold).monospacedDigit())
            } else {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
            }
        }
        .foregroundStyle((selected ? CameraFinderInk.accent : CameraFinderInk.primary).opacity(isEnabled ? 1 : 0.42))
        .frame(width: 38, height: 38)
        .background(.black.opacity(0.58), in: Circle())
        .overlay { Circle().strokeBorder(.white.opacity(0.21), lineWidth: 1) }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
}

private struct CaptureDockLabel: View {
    let title: String
    let symbol: String
    var selected = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 35, height: 33)
                .background(
                    selected && isEnabled ? ControlPalette.accent.opacity(0.15) : ControlPalette.surface,
                    in: RoundedRectangle(cornerRadius: 10)
                )
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(foreground)
        .frame(maxWidth: .infinity, minHeight: 58)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private var foreground: Color {
        guard isEnabled else { return ControlPalette.secondary.opacity(0.5) }
        return selected ? ControlPalette.accent : ControlPalette.primary
    }
}
