import SwiftUI

struct CameraArcControlView: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var controller: CameraControl
    let onShowConnection: () -> Void
    let onShowGallery: () -> Void
    let onShowImported: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("control.finder.showsWholeFrame") private var showsWholeFrame = false
    @State private var selectedID: UInt16?
    @State private var collapseTask: Task<Void, Never>?
    @State private var wantsFirstRead = false

    private var canUseCamera: Bool { model.phase == .ready && model.importProgress == nil }
    private var canRefresh: Bool { (model.phase == .detected || canUseCamera) && !controller.isBusy && !controller.isLiveViewOn }
    private var selectedSetting: CameraControlSetting? { controller.settings.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            statusBar

            GeometryReader { geometry in
                let size = geometry.size
                let showsSideControls = size.width >= 540 && size.width > size.height * 1.22

                finder(size: size)
                    .overlay { if controller.isLiveViewOn { finderGuides } }
                    .overlay { if let setting = selectedSetting { dial(for: setting) } }
                    .overlay(alignment: .top) { parameterControls }
                    .overlay(alignment: showsSideControls ? .trailing : .bottom) {
                        CameraCaptureDock(
                            controller: controller,
                            canUseCamera: canUseCamera,
                            onOpenGallery: onShowGallery,
                            onOpenImported: onShowImported,
                            presentation: showsSideControls ? .finderSide : .finderBottom
                        )
                        .padding(showsSideControls ? .trailing : .bottom, showsSideControls ? 16 : 10)
                    }
                    .clipped()
            }

            if let error = controller.errorMessage ?? model.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(ControlPalette.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
            }
        }
        .background(CameraFinderInk.background.ignoresSafeArea())
        .foregroundStyle(CameraFinderInk.primary)
        .tint(CameraFinderInk.accent)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: model.phase) {
            guard wantsFirstRead, canUseCamera else { return }
            wantsFirstRead = false
            await controller.refresh()
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .ready { collapse() }
            if phase == .failed || phase == .disconnected { wantsFirstRead = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pauseActions() }
        }
        .onDisappear(perform: pauseActions)
        .accessibilityIdentifier("arc-camera-control")
    }

    private var statusBar: some View {
        HStack(spacing: 9) {
            Button(action: onShowConnection) {
                Image(systemName: "cable.connector")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 36, height: 42)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("相机连接")

            VStack(alignment: .leading, spacing: 2) {
                Text(model.modelName ?? "影桥")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                if let lens = controller.details.first(where: { $0.id == "lens" })?.value,
                   lens != "相机未返回" {
                    Text(lens)
                        .font(.caption2)
                        .foregroundStyle(CameraFinderInk.secondary)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 4)
            CameraLocationStatusBadge(sync: model.locationSync)
            connectionIndicator

            Menu {
                Picker("取景范围", selection: $showsWholeFrame) {
                    Text("铺满取景区").tag(false)
                    Text("完整画面").tag(true)
                }
                Button("读取相机状态", systemImage: "arrow.clockwise", action: refresh)
                    .disabled(!canRefresh)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 36, height: 42)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("取景菜单")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) {
            Rectangle().fill(.white.opacity(0.09)).frame(height: 1)
        }
    }

    private var connectionIndicator: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(model.phase == .ready ? CameraFinderInk.accent : CameraFinderInk.secondary.opacity(0.65))
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text(connectionTitle)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(CameraFinderInk.secondary)
        .accessibilityElement(children: .combine)
    }

    private var connectionTitle: String {
        if controller.isLiveViewOn { return "取景中" }
        switch model.phase {
        case .ready: return "USB 就绪"
        case .detected: return "已识别"
        case .connecting, .loading: return "连接中"
        case .failed: return "连接失败"
        case .idle, .searching, .disconnected: return "未连接"
        }
    }

    private func finder(size: CGSize) -> some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.08, green: 0.11, blue: 0.13), CameraFinderInk.background, .black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .accessibilityHidden(true)

            if controller.isLiveViewOn, let frame = controller.liveViewFrame {
                Image(uiImage: frame)
                    .resizable()
                    .aspectRatio(contentMode: showsWholeFrame ? .fit : .fill)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .accessibilityLabel("相机实时取景画面")

                LinearGradient(
                    stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.23),
                            .init(color: .clear, location: 0.68), .init(color: .black.opacity(0.52), location: 1)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: collapse)
                .accessibilityHidden(true)

            if controller.liveViewFrame == nil || !controller.isLiveViewOn {
                finderPlaceholder
                    .padding(.horizontal, 18)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private var finderPlaceholder: some View {
        VStack(spacing: 15) {
            Image(systemName: "viewfinder")
                .font(.system(size: 34, weight: .ultraLight))
                .foregroundStyle(CameraFinderInk.secondary)
                .accessibilityHidden(true)

            if controller.isLiveViewOn || controller.phase == .loading || model.phase == .loading || model.phase == .connecting {
                ProgressView(controller.isLiveViewOn ? "正在接收取景画面" : "正在读取相机状态")
                    .font(.footnote)
            } else if canUseCamera, controller.canLiveView {
                Button("开始取景", systemImage: "play", action: startLiveView)
                    .buttonStyle(FinderActionStyle())
                    .disabled(controller.isBusy)
            } else if model.phase == .detected || (canUseCamera && controller.phase != .ready) {
                Button("读取相机状态", systemImage: "arrow.clockwise", action: refresh)
                    .buttonStyle(FinderActionStyle())
                    .disabled(!canRefresh)
            } else if model.phase != .ready {
                Button("连接相机", systemImage: "cable.connector", action: onShowConnection)
                    .buttonStyle(FinderActionStyle())
            } else {
                Text("当前相机未报告实时取景能力")
                    .font(.footnote)
                    .foregroundStyle(CameraFinderInk.secondary)
            }
        }
        .multilineTextAlignment(.center)
    }

    private var finderGuides: some View {
        Canvas { context, size in
            let inset: CGFloat = 10
            let length: CGFloat = 14
            for x in [inset, size.width - inset] {
                for y in [inset, size.height - inset] {
                    let dx = x == inset ? length : -length
                    let dy = y == inset ? length : -length
                    var corner = Path()
                    corner.move(to: CGPoint(x: x + dx, y: y))
                    corner.addLine(to: CGPoint(x: x, y: y))
                    corner.addLine(to: CGPoint(x: x, y: y + dy))
                    context.stroke(corner, with: .color(.white.opacity(0.37)), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var parameterControls: some View {
        if !controller.settings.isEmpty {
            CameraFinderHUD(settings: controller.settings, selectedID: selectedID, onSelect: select)
                .padding(.horizontal, 12)
                .padding(.top, 12)
        }
    }

    private func dial(for setting: CameraControlSetting) -> some View {
        CameraArcDial(
            setting: setting,
            canAdjust: canUseCamera && !controller.isBusy && controller.countdownRemaining == nil && setting.canWrite,
            onInteraction: cancelCollapse,
            onCommit: { commit($0, to: setting) },
            onClose: collapse,
            onInteractionEnded: { scheduleCollapse(after: .seconds(4)) },
            neighbors: neighboringSettings(of: setting),
            onSelectNeighbor: select
        )
        .id(setting.id)
        .transition(.opacity)
    }

    private func neighboringSettings(of setting: CameraControlSetting) -> [CameraControlSetting] {
        let primary = CameraFinderHUD.primaryOrder.compactMap { id in controller.settings.first { $0.id == id } }
        guard let index = primary.firstIndex(where: { $0.id == setting.id }), primary.count > 1 else { return [] }
        let previous = primary[(index + primary.count - 1) % primary.count]
        let next = primary[(index + 1) % primary.count]
        return previous.id == next.id ? [previous] : [previous, next]
    }

    private func select(_ setting: CameraControlSetting) {
        if selectedID == setting.id {
            collapse()
        } else {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.19)) { selectedID = setting.id }
            scheduleCollapse(after: .seconds(5))
        }
    }

    private func commit(_ option: CameraControlOption, to setting: CameraControlSetting) {
        cancelCollapse()
        Task {
            if canUseCamera && !option.isSelected {
                await controller.set(settingID: setting.id, optionID: option.id)
            }
            if selectedID == setting.id { scheduleCollapse(after: .seconds(3)) }
        }
    }

    private func scheduleCollapse(after delay: Duration) {
        cancelCollapse()
        guard !voiceOverEnabled, selectedID != nil else { return }
        collapseTask = Task {
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { collapse() }
        }
    }

    private func cancelCollapse() {
        collapseTask?.cancel()
        collapseTask = nil
    }

    private func collapse() {
        cancelCollapse()
        if selectedID != nil {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.19)) { selectedID = nil }
        }
    }

    private func pauseActions() {
        wantsFirstRead = false
        collapse()
        controller.cancelCountdown()
        Task { await controller.stopLiveView() }
    }

    private func startLiveView() {
        collapse()
        Task { await controller.startLiveView() }
    }

    private func refresh() {
        guard canRefresh else { return }
        if model.phase == .detected {
            wantsFirstRead = true
            model.camera.openSession()
        } else {
            Task { await controller.refresh() }
        }
    }
}

private struct FinderActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(CameraFinderInk.primary)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(.white.opacity(configuration.isPressed ? 0.13 : 0.06), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 1) }
            .opacity(isEnabled ? 1 : 0.48)
    }
}
