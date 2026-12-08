import Combine
import SwiftUI
import UIKit

struct BridgeRootView: View {
    @ObservedObject var model: BridgeModel
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("control.presentation") private var controlPresentation: CameraControlPresentation = .cards
    @State private var tab: BridgeTab = .control
    @State private var presentedSheet: BridgeSheet?
    @State private var shutterDelay = 0
    @State private var shootingMode: ShootingMode = .capture
    @State private var isCameraBusy = false

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                shootingContent
                    .toolbar(.hidden, for: .tabBar)
                    .toolbar(.hidden, for: .navigationBar)
            }
            .tabItem { Label("拍摄", systemImage: "camera") }
            .tag(BridgeTab.control)

            NavigationStack {
                CameraGalleryView(
                    model: model,
                    onShowConnection: showConnection,
                    onShowImportResults: showImported
                )
                .toolbar(.hidden, for: .tabBar)
            }
            .tabItem { Label("图库", systemImage: "photo.on.rectangle") }
            .tag(BridgeTab.gallery)

            NavigationStack {
                BridgeSettingsView(
                    model: model,
                    locationSync: model.locationSync,
                    controlPresentation: $controlPresentation,
                    onShowConnection: showConnection,
                    onOpenPhotoSettings: openPhotoSettings
                )
                .navigationTitle("我的")
                .toolbar(.hidden, for: .tabBar)
            }
            .tabItem { Label("我的", systemImage: "person.crop.circle") }
            .tag(BridgeTab.settings)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if tab != .control || shootingMode == .capture {
                BridgeBottomBar(
                    model: model,
                    controller: model.control,
                    tab: tab,
                    shutterDelay: shutterDelay,
                    isActive: scenePhase == .active && presentedSheet == nil,
                    onSelect: selectTab
                )
            }
        }
        .tint(tab == .control ? ControlPalette.accent : BridgePalette.accent)
        .preferredColorScheme(tab == .control ? .dark : nil)
        .sheet(item: $presentedSheet, content: sheetContent)
        .task { model.start() }
        .onReceive(model.control.$isBusy.removeDuplicates()) { isCameraBusy = $0 }
        .onChange(of: tab, initial: true) { previous, current in
            if current != .control {
                model.control.cancelCountdown()
                if previous == .control {
                    Task { await model.control.stopStillLiveView() }
                }
            }
            updateGalleryActivity()
        }
        .onChange(of: presentedSheet) { _, _ in updateGalleryActivity() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            updateGalleryActivity()
            model.locationSync.setSceneActive(phase == .active)
            if phase == .active && presentedSheet == .imported {
                model.refreshImportedFiles()
            }
        }
        #if DEBUG
        .task { await observeRequestedCatalogDiagnostics() }
        .task { await observeRequestedLocationDiagnostics() }
        #endif
    }

    @ViewBuilder
    private var shootingContent: some View {
        if shootingMode == .capture {
            Group {
                switch controlPresentation {
                case .cards:
                    CameraControlView(
                        model: model,
                        controller: model.control,
                        onShowConnection: showConnection,
                        shutterDelay: $shutterDelay
                    )
                case .arc:
                    CameraArcControlView(
                        model: model,
                        controller: model.control,
                        onShowConnection: showConnection,
                        shutterDelay: $shutterDelay
                    )
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                ShootingModeBar(
                    selection: .capture,
                    disabledModes: model.importProgress != nil || isCameraBusy ? [.monitor, .fullScreen] : [],
                    onSelect: selectShootingMode
                )
                .frame(maxWidth: 360)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .background(ControlPalette.background)
            }
        } else {
            WiredMovieMonitorView(model: model, controller: model.control, mode: $shootingMode)
        }
    }

    private func openPhotoSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    private func sheetContent(_ sheet: BridgeSheet) -> some View {
        NavigationStack {
            Group {
                switch sheet {
                case .connection:
                    CameraConnectionView(model: model, controller: model.control, onBrowsePhotos: showGallery)
                case .imported:
                    ImportedLibraryView(model: model)
                }
            }
            .navigationTitle(sheet == .connection ? "相机连接" : "已导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { presentedSheet = nil }
                }
            }
        }
        .tint(BridgePalette.accent)
    }

    private func showConnection() {
        model.control.cancelCountdown()
        presentedSheet = .connection
    }

    private func selectShootingMode(_ mode: ShootingMode) {
        guard mode != .capture, model.importProgress == nil, !model.control.isBusy else { return }
        model.control.cancelCountdown()
        shootingMode = mode
    }

    private func showGallery() {
        presentedSheet = nil
        selectTab(.gallery)
    }

    private func showImported() {
        model.refreshImportedFiles()
        presentedSheet = .imported
    }

    private func updateGalleryActivity() {
        let isActive = scenePhase == .active
        let showsGallery = isActive && tab == .gallery && presentedSheet == nil
        model.setGalleryActive(showsGallery)
        model.camera.setCatalogProgressVisible(showsGallery || (isActive && presentedSheet == .connection))
    }

    private func selectTab(_ destination: BridgeTab) {
        if destination != .control { model.control.cancelCountdown() }
        tab = destination
    }

    #if DEBUG
    private func observeRequestedCatalogDiagnostics() async {
        guard ProcessInfo.processInfo.environment["PHOTO_BRIDGE_LOG_CATALOG"] == "1" else { return }
        let control = model.control
        for await phase in control.$phase.values {
            guard phase == .ready || phase == .failed else { continue }
            let readable = control.settings.filter { $0.value != "—" }.map(\.title)
            let writable = control.settings.filter(\.canWrite).map(\.title)
            let result = "PhotoBridge control: state=\(phase), cards=\(control.storage.count), readable=\(readable), writable=\(writable), shutter=\(control.canCapture), autofocus=\(control.canAutofocus), liveView=\(control.canLiveView), error=\(control.errorMessage ?? "none")\n"
            FileHandle.standardError.write(Data(result.utf8))
            return
        }
    }

    private func observeRequestedLocationDiagnostics() async {
        guard ProcessInfo.processInfo.environment["PHOTO_BRIDGE_LOG_LOCATION"] == "1" else { return }
        let locations = model.locationSync
        for await (link, status) in locations.$linkState.combineLatest(locations.$status).values {
            let result = "PhotoBridge location: bluetooth=\(link), location=\(status), usb=\(model.phase)\n"
            FileHandle.standardError.write(Data(result.utf8))
        }
    }
    #endif
}

enum ShootingMode: String, CaseIterable {
    case capture, monitor, fullScreen

    var title: String {
        switch self {
        case .capture: "拍摄"
        case .monitor: "监视器"
        case .fullScreen: "全屏取景"
        }
    }
}

struct ShootingModeBar: View {
    let selection: ShootingMode
    var disabledModes: Set<ShootingMode> = []
    let onSelect: (ShootingMode) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(ShootingMode.allCases, id: \.self) { mode in
                let selected = selection == mode
                let disabled = disabledModes.contains(mode)
                Button {
                    onSelect(mode)
                } label: {
                    Text(mode.title)
                        .font(.subheadline.weight(selected ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(.white.opacity(disabled ? 0.45 : 1))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected ? Color.white.opacity(0.17) : .clear, in: .rect(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("shooting-mode-\(mode.rawValue)")
            }
        }
        .padding(3)
        .background(.black.opacity(0.84), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shooting-mode-selector")
    }
}

private struct BridgeBottomBar: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var controller: CameraControl
    let tab: BridgeTab
    let shutterDelay: Int
    let isActive: Bool
    let onSelect: (BridgeTab) -> Void
    @State private var captureConfirmation: UUID?

    private var countdownRemaining: Int? { controller.countdownRemaining }
    private var canUseShutter: Bool {
        guard tab == .control, isActive, model.phase == .ready, model.importProgress == nil,
              !controller.liveViewState.requiresReconnect, controller.liveViewState != .stopping else { return false }
        return countdownRemaining != nil || (controller.phase == .ready && controller.canCapture && !controller.isBusy)
    }

    var body: some View {
        HStack(spacing: 0) {
            item(.control, title: "拍摄", symbol: "camera")
            shutter
                .frame(maxWidth: .infinity)
            item(.gallery, title: "图库", symbol: "photo.on.rectangle")
            item(.settings, title: "我的", symbol: "person.crop.circle")
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            if tab == .control {
                ControlPalette.background.ignoresSafeArea(edges: .bottom)
            } else {
                Rectangle().fill(.bar).ignoresSafeArea(edges: .bottom)
            }
        }
        .overlay(alignment: .top) {
            Divider().accessibilityHidden(true)
        }
        .overlay(alignment: .top) {
            if tab == .control, captureConfirmation != nil {
                Label("快门已触发", systemImage: "checkmark")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .offset(y: -36)
                    .allowsHitTesting(false)
            }
        }
        .sensoryFeedback(.success, trigger: captureConfirmation) { _, confirmation in confirmation != nil }
        .task(id: captureConfirmation) {
            guard captureConfirmation != nil else { return }
            do {
                try await Task.sleep(for: .seconds(2))
                captureConfirmation = nil
            } catch {}
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("底部导航")
    }

    private var shutter: some View {
        Button {
            if countdownRemaining != nil {
                controller.cancelCountdown()
            } else {
                Task {
                    if await controller.capture(after: shutterDelay) {
                        captureConfirmation = UUID()
                        UIAccessibility.post(notification: .announcement, argument: "快门已触发")
                    }
                }
            }
        } label: {
            VStack(spacing: 3) {
                ZStack {
                    Circle().fill(canUseShutter ? ControlPalette.accent : Color.secondary.opacity(0.16))
                    if let seconds = countdownRemaining, tab == .control {
                        Text(seconds, format: .number)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    } else {
                        Image(systemName: "camera.aperture")
                    }
                }
                .font(.title3.weight(.semibold))
                .foregroundStyle(canUseShutter ? ControlPalette.background : Color.secondary)
                .frame(width: 42, height: 42)

                Text("快门")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canUseShutter)
        .accessibilityLabel(countdownRemaining == nil ? "释放快门" : "取消拍摄倒计时")
        .accessibilityValue(shutterAccessibilityValue)
    }

    private var shutterAccessibilityValue: String {
        if let seconds = countdownRemaining { return "\(seconds) 秒后拍摄" }
        if canUseShutter && shutterDelay > 0 { return "定时 \(shutterDelay) 秒" }
        return ""
    }

    private func item(_ destination: BridgeTab, title: String, symbol: String) -> some View {
        let selected = tab == destination
        return Button {
            onSelect(destination)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.title3.weight(selected ? .semibold : .regular))
                Text(title)
                    .font(.caption2.weight(selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? (tab == .control ? ControlPalette.accent : BridgePalette.accent) : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct BridgeSettingsView: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var locationSync: CameraLocationSync
    @Binding var controlPresentation: CameraControlPresentation
    let onShowConnection: () -> Void
    let onOpenPhotoSettings: () -> Void

    var body: some View {
        List {
            Section("相机") {
                Button(action: onShowConnection) {
                    LabeledContent {
                        Text(connectionTitle)
                    } label: {
                        Label("相机连接", systemImage: "cable.connector")
                    }
                }
                NavigationLink {
                    CameraLocationSettingsView(sync: locationSync)
                } label: {
                    LabeledContent {
                        Text(locationTitle)
                    } label: {
                        Label("拍摄位置同步", systemImage: "location")
                    }
                }
            }
            Section("偏好") {
                Picker(selection: $controlPresentation) {
                    Text("卡片").tag(CameraControlPresentation.cards)
                    Text("弧形取景").tag(CameraControlPresentation.arc)
                } label: {
                    Label("拍摄布局", systemImage: "rectangle.split.2x1")
                }
                Button(action: onOpenPhotoSettings) {
                    Label("系统照片权限", systemImage: "photo")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var connectionTitle: String {
        switch model.phase {
        case .ready, .loading: "已连接"
        case .detected: "已识别"
        case .connecting, .searching: "正在连接"
        case .failed: "连接失败"
        case .idle, .disconnected: "未连接"
        }
    }

    private var locationTitle: String {
        if !locationSync.isEnabled { return "关闭" }
        if locationSync.hasRecentDelivery { return "已发送" }
        return switch locationSync.status {
        case .locationPermissionRequired: "需要授权"
        case .waitingForCamera: "等待蓝牙"
        case .paused: "已暂停"
        default: "等待更新"
        }
    }
}

private enum BridgeTab {
    case control
    case gallery
    case settings
}

private enum CameraControlPresentation: String, Hashable {
    case cards
    case arc
}

private enum BridgeSheet: String, Identifiable {
    case connection
    case imported

    var id: Self { self }
}

enum BridgePalette {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.67, blue: 0.43, alpha: 1)
            : UIColor(red: 0.64, green: 0.27, blue: 0.10, alpha: 1)
    })
    static let alert = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .systemOrange
            : UIColor(red: 0.59, green: 0.31, blue: 0.02, alpha: 1)
    })
    static let success = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .systemGreen
            : UIColor(red: 0.08, green: 0.43, blue: 0.23, alpha: 1)
    })
    static let page = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
}
