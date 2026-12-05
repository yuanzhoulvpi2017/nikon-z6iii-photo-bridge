import SwiftUI

struct CameraControlView: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var controller: CameraControl
    let onShowConnection: () -> Void
    let onShowGallery: () -> Void
    let onShowImported: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedSetting: ControlSettingSelection?
    @State private var wantsFirstRead = false

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 740 && !dynamicTypeSize.isAccessibilitySize
            let maxWidth: CGFloat = wide ? 1180 : 660
            let horizontalInset: CGFloat = wide ? 24 : 16
            let contentWidth = max(0, min(maxWidth, geometry.size.width) - 2 * horizontalInset)

            VStack(spacing: 0) {
                header
                    .padding(.horizontal, horizontalInset)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                    .frame(maxWidth: maxWidth)
                    .frame(maxWidth: .infinity)

                ScrollViewReader { proxy in
                    ScrollView {
                        dashboard(wide: wide, width: contentWidth, spacious: geometry.size.height >= 650)
                            .padding(.horizontal, horizontalInset)
                            .padding(.top, 4)
                            .padding(.bottom, 12)
                            .frame(maxWidth: maxWidth)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: controller.isLiveViewOn) { _, live in
                        if live { withAnimation { proxy.scrollTo("取景画面", anchor: .top) } }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    CameraCaptureDock(
                        controller: controller,
                        canUseCamera: canSendCommands,
                        onOpenGallery: onShowGallery,
                        onOpenImported: onShowImported
                    )
                }
            }
        }
        .background {
            LinearGradient(
                colors: [ControlPalette.top, ControlPalette.background, ControlPalette.background],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
        .foregroundStyle(ControlPalette.primary)
        .tint(ControlPalette.accent)
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $selectedSetting) { selection in
            ControlSettingSheet(
                controller: controller,
                selection: selection,
                canEdit: canSendCommands
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .preferredColorScheme(.dark)
        }
        .task(id: model.phase) {
            guard wantsFirstRead, canSendCommands else { return }
            wantsFirstRead = false
            await controller.refresh()
        }
        .onDisappear(perform: pauseCameraActions)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pauseCameraActions() }
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .ready { selectedSetting = nil }
            if phase == .failed || phase == .disconnected { wantsFirstRead = false }
        }
    }

    @ViewBuilder
    private func dashboard(wide: Bool, width: CGFloat, spacious: Bool) -> some View {
        if wide {
            let overviewWidth = min(350, max(265, width * 0.34))
            let parameterColumns = width - overviewWidth - 20 >= 610 ? 4 : 3
            HStack(alignment: .top, spacing: 20) {
                overview(singleColumn: true)
                    .frame(width: overviewWidth)

                CameraParameterGrid(controller: controller, preferredColumnCount: parameterColumns, spacious: spacious, onOpenSetting: openSetting)
                    .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 11) {
                overview(singleColumn: false)
                CameraParameterGrid(controller: controller, preferredColumnCount: width < 320 ? 2 : 3, onOpenSetting: openSetting)
            }
        }
    }

    private func overview(singleColumn: Bool) -> some View {
        VStack(spacing: 11) {
            statusStrip
            actionFeedback
            if controller.isLiveViewOn { liveView.id("取景画面") }
            CameraControlOverview(controller: controller, modelName: model.modelName, singleColumn: singleColumn, onOpenSetting: openSetting)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("控制")
                .font(.system(size: 32, weight: .bold))
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 12)

            Button(action: onShowConnection) {
                Image(systemName: "cable.connector")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(ControlPalette.surface, in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("相机连接")

            Button(action: refresh) {
                Group {
                    if controller.phase == .loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 17, weight: .semibold))
                    }
                }
                .frame(width: 44, height: 44)
                .background(ControlPalette.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ControlPalette.accent)
            .disabled(!canRefresh)
            .opacity(canRefresh || controller.phase == .loading ? 1 : 0.5)
            .accessibilityLabel("刷新相机状态")
        }
    }

    private var statusStrip: some View {
        HStack(spacing: 11) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)

            Text(statusTitle)
                .font(.subheadline.weight(.semibold))

            if let battery = controller.details.first(where: { $0.id == "battery" })?.value,
               battery.contains("%") {
                Label(battery, systemImage: batterySymbol(for: battery))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(ControlPalette.accent)
                    .accessibilityLabel("相机电量 \(battery)")
            }

            CameraLocationStatusBadge(sync: model.locationSync)

            Spacer(minLength: 0)

            if isConnectionPresent {
                Label("USB-C", systemImage: "cable.connector")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ControlPalette.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(ControlPalette.surface, in: Capsule())
            }
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var actionFeedback: some View {
        if let error = controller.errorMessage ?? model.errorMessage {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle")
                    .accessibilityHidden(true)
                Text(error).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .font(.footnote)
            .foregroundStyle(ControlPalette.warning)
            .padding(11)
            .background(ControlPalette.warning.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        }

        if model.phase == .loading {
            if let progress = model.catalogProgress {
                ProgressView(value: progress)
                    .tint(ControlPalette.accent)
                    .accessibilityLabel("相机目录读取进度")
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("正在读取相机目录")
            }
        } else if model.phase == .detected || (model.phase == .ready && (controller.phase == .idle || controller.phase == .failed)) {
            Button(action: refresh) {
                Label("读取相机状态", systemImage: "arrow.down.circle")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(ControlPalette.background)
            .disabled(!canRefresh)
        } else if model.phase == .idle || model.phase == .disconnected || model.phase == .failed {
            Button(action: onShowConnection) {
                Label("相机连接", systemImage: "link")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.bordered)
        }
    }

    private var liveView: some View {
        ZStack {
            Color.black
            if let frame = controller.liveViewFrame {
                Image(uiImage: frame)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("相机实时取景画面")
            } else {
                ProgressView("正在接收取景画面")
                    .tint(ControlPalette.accent)
            }
        }
        .aspectRatio(3.0 / 2, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityIdentifier("camera-live-view")
    }

    private var isConnectionPresent: Bool {
        model.phase == .detected || model.phase == .connecting || model.phase == .loading || model.phase == .ready
    }

    private var canSendCommands: Bool { model.phase == .ready && model.importProgress == nil }

    private var canRefresh: Bool {
        (model.phase == .detected || canSendCommands) && !controller.isBusy && !controller.isLiveViewOn && controller.countdownRemaining == nil
    }

    private var statusTitle: String {
        switch model.phase {
        case .idle, .disconnected: "相机未连接"
        case .searching: "正在查找相机"
        case .detected: "已识别相机"
        case .connecting: "正在连接相机"
        case .loading: "正在读取存储卡"
        case .failed: "连接失败"
        case .ready:
            if model.importProgress != nil { "正在导入" }
            else if controller.phase == .loading { "正在读取机身" }
            else if controller.isLiveViewOn { "实时取景" }
            else if controller.phase == .ready { "相机就绪" }
            else { "已连接相机" }
        }
    }

    private var statusColor: Color {
        switch model.phase {
        case .ready: controller.phase == .failed ? ControlPalette.warning : ControlPalette.success
        case .searching, .connecting, .loading, .failed: ControlPalette.warning
        case .idle, .detected, .disconnected: ControlPalette.secondary
        }
    }

    private func batterySymbol(for text: String) -> String {
        let value = Int(text.filter(\.isNumber)) ?? 0
        return switch value {
        case 76...: "battery.100percent"
        case 51...75: "battery.75percent"
        case 26...50: "battery.50percent"
        case 1...25: "battery.25percent"
        default: "battery.0percent"
        }
    }

    private func openSetting(_ setting: CameraControlSetting) {
        selectedSetting = ControlSettingSelection(id: setting.id, title: setting.title)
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

    private func pauseCameraActions() {
        wantsFirstRead = false
        controller.cancelCountdown()
        Task { await controller.stopLiveView() }
    }
}

enum ControlPalette {
    static let top = Color(red: 0.09, green: 0.11, blue: 0.16)
    static let background = Color(red: 0.06, green: 0.07, blue: 0.09)
    static let surface = Color(red: 0.105, green: 0.125, blue: 0.16)
    static let raised = Color(red: 0.15, green: 0.18, blue: 0.23)
    static let line = Color(red: 0.19, green: 0.22, blue: 0.28)
    static let accent = Color(red: 1, green: 0.67, blue: 0.35)
    static let primary = Color(red: 0.965, green: 0.97, blue: 0.98)
    static let secondary = Color(red: 0.64, green: 0.68, blue: 0.74)
    static let success = Color(red: 0.37, green: 0.82, blue: 0.65)
    static let warning = Color(red: 1, green: 0.735, blue: 0.43)
}
