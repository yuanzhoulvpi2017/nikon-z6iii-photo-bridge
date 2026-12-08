import SwiftUI

struct CameraArcControlView: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var controller: CameraControl
    let onShowConnection: () -> Void
    @Binding var shutterDelay: Int

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("control.finder.showsWholeFrame") private var showsWholeFrame = false
    @State private var selectedID: UInt16?
    @State private var collapseTask: Task<Void, Never>?

    private var canUseCamera: Bool {
        model.phase == .ready && model.importProgress == nil && !controller.liveViewState.requiresReconnect
    }

    private var canRefresh: Bool {
        (model.phase == .detected || canUseCamera) && !controller.isBusy && !controller.isLiveViewOn && controller.countdownRemaining == nil
    }
    private var selectedSetting: CameraControlSetting? { controller.settings.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            statusBar

            GeometryReader { geometry in
                let wide = geometry.size.width >= 540 && geometry.size.width > geometry.size.height * 1.22
                let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))

                layout {
                    if !wide && controller.phase == .ready {
                        shootingTools(vertical: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                    finderArea
                    if wide && controller.phase == .ready {
                        shootingTools(vertical: true)
                            .padding(8)
                    }
                }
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
        .onChange(of: model.phase) { _, phase in
            if phase != .ready { collapse() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                pauseActions()
                Task { await controller.stopStillLiveView() }
            }
        }
        .onDisappear(perform: pauseActions)
        .accessibilityIdentifier("arc-camera-control")
    }

    private var finderArea: some View {
        GeometryReader { geometry in
            finder(size: geometry.size)
                .overlay { if controller.liveViewState == .streaming { finderGuides } }
                .overlay { if let setting = selectedSetting { dial(for: setting) } }
                .overlay(alignment: .top) { parameterControls }
                .clipped()
        }
    }

    private func shootingTools(vertical: Bool) -> some View {
        CameraShootingTools(
            controller: controller,
            shutterDelay: $shutterDelay,
            canUseCamera: canUseCamera,
            vertical: vertical
        )
    }

    private var statusBar: some View {
        HStack(spacing: 9) {
            Button(action: onShowConnection) {
                Image(systemName: "cable.connector")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("相机连接")

            VStack(alignment: .leading, spacing: 2) {
                Text(model.modelName ?? "相机")
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)

                if let lens = cameraLens {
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
                    .frame(width: 44, height: 44)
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

    private var cameraLens: String? {
        guard let lens = controller.details.first(where: { $0.id == "lens" })?.value,
               lens != "相机未返回" else { return nil }
        return lens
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
        if controller.liveViewState == .streaming { return "取景中" }
        switch model.phase {
        case .ready where controller.phase == .loading: return "准备中"
        case .ready: return "USB 就绪"
        case .detected: return "已识别"
        case .connecting, .loading: return "准备中"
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

            if controller.liveViewState == .streaming, let frame = controller.liveViewFrame {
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

            if controller.liveViewState != .streaming {
                CameraFinderPrompt(
                    model: model,
                    controller: controller,
                    canPrepare: canRefresh,
                    onPrepare: refresh,
                    onOpenConnection: onShowConnection,
                    onStart: startLiveView
                )
            }
        }
        .frame(width: size.width, height: size.height)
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
        collapse()
        controller.cancelCountdown()
    }

    private func startLiveView() {
        collapse()
        Task { await controller.startLiveView() }
    }

    private func refresh() {
        guard canRefresh else { return }
        model.prepareShooting()
    }
}
