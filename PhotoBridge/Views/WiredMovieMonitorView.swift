import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct WiredMovieMonitorView: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var controller: CameraControl
    @Binding var mode: ShootingMode

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var analyzer = MonitorAnalyzer()
    @StateObject private var lutLibrary = MonitorLUTLibrary()
    @AppStorage("monitor.grid") private var showsGrid = false
    @AppStorage("monitor.scope") private var scope: MonitorScope = .waveform
    @AppStorage("monitor.zebras") private var showsZebras = false
    @AppStorage("monitor.zebraThreshold") private var zebraThreshold = 95
    @AppStorage("monitor.focusPeaking") private var showsPeaking = false
    @AppStorage("monitor.falseColor") private var showsFalseColor = false
    @AppStorage("monitor.frameGuide") private var frameGuide: MonitorFrameGuide = .off
    @AppStorage("monitor.measureAfterLUT") private var measuresAfterLUT = false
    @State private var showsModeSelector = false
    @State private var magnified = false
    @State private var isPreparing = true
    @State private var isClosing = false
    @State private var confirmsBodyStop = false
    @State private var showsLUTChooser = false
    @State private var showsLUTImporter = false
    @State private var lutError: String?
    @State private var recordingStartedAt: ContinuousClock.Instant?

    private let nikonLUTs = URL(string: "https://downloadcenter.nikonimglib.com/zh-cn/download/sw/258.html")!

    private var showsControls: Bool { mode == .monitor }
    private var showsSelector: Bool { showsControls || showsModeSelector || !canEnterFullScreen }
    private var canDisplayPreview: Bool {
        (mode == .fullScreen || controller.isMovieMonitorActive) && controller.liveViewState == .streaming
    }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            ZStack(alignment: landscape ? .bottomTrailing : .bottom) {
                if landscape {
                    landscapeMonitor(wide: geometry.size.width >= 620 && !dynamicTypeSize.isAccessibilitySize)
                } else {
                    portraitMonitor
                }
                if showsLUTChooser {
                    lutChooser
                        .frame(
                            width: min(342, max(0, geometry.size.width - (landscape ? 72 : 16))),
                            height: min(360, max(0, geometry.size.height - (landscape ? 108 : 96)))
                        )
                        .padding(.bottom, landscape ? 56 : 70)
                        .padding(.trailing, landscape ? 60 : 0)
                }
            }
        }
        .background(alignment: .center) { Color.black.ignoresSafeArea() }
        .background(alignment: .center) {
            MovieMonitorLandscapeRequest()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await prepare() }
        .task { await lutLibrary.load() }
        .onReceive(controller.$liveViewFrame) { updateAnalysis(for: $0) }
        .onChange(of: controller.liveViewState) { _, _ in updateAnalysis(for: controller.liveViewFrame) }
        .onChange(of: controller.isMovieMonitorActive) { _, _ in updateAnalysis(for: controller.liveViewFrame) }
        .onChange(of: mode) { _, _ in updateAnalysis(for: controller.liveViewFrame) }
        .onChange(of: analysisOptions) { _, _ in updateAnalysis(for: controller.liveViewFrame) }
        .onChange(of: lutLibrary.activeLUT?.id) { _, _ in updateAnalysis(for: controller.liveViewFrame) }
        .onChange(of: controller.movieRecordingState, initial: true) { _, state in
            if state == .recording, recordingStartedAt == nil {
                recordingStartedAt = ContinuousClock().now
            } else if state == .idle {
                recordingStartedAt = nil
            }
        }
        .onDisappear { analyzer.reset() }
        .fileImporter(
            isPresented: $showsLUTImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true,
            onCompletion: importLUTs
        )
        .alert("无法使用 LUT", isPresented: Binding(
            get: { lutError != nil },
            set: { if !$0 { lutError = nil } }
        )) {
            Button("好") { lutError = nil }
        } message: {
            Text(lutError ?? "")
        }
        .confirmationDialog("已在机身停止录像？", isPresented: $confirmsBodyStop, titleVisibility: .visible) {
            Button("确认已停止") { controller.confirmMovieStoppedOnCamera() }
        } message: {
            Text("请先在相机上确认 REC 指示消失。")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("wired-movie-monitor")
    }

    private func landscapeMonitor(wide: Bool) -> some View {
        ZStack {
            picture.ignoresSafeArea(.container, edges: showsControls ? .horizontal : .all)

            if showsControls {
                HStack {
                    Spacer(minLength: 0)
                    recordButton
                }
                .padding(.trailing, 4)
            }

            VStack(spacing: 0) {
                header(wide: wide)
                Spacer(minLength: 0)
                bottomControls
            }
            .padding(.horizontal, 6)
        }
    }

    @ViewBuilder
    private var portraitMonitor: some View {
        if showsControls {
            VStack(spacing: 6) {
                header(wide: false)
                picture
                bottomControls
                recordButton.padding(.bottom, 8)
            }
            .padding(.horizontal, 8)
        } else {
            ZStack {
                picture.ignoresSafeArea(.container)
                VStack(spacing: 0) {
                    header(wide: false)
                    Spacer(minLength: 0)
                    footer
                }
                .padding(.horizontal, 8)
            }
        }
    }

    @ViewBuilder
    private func header(wide: Bool) -> some View {
        if showsSelector {
            if wide {
                ZStack {
                    headerStatusRow
                    modeSelector
                }
            } else {
                VStack(spacing: 4) {
                    modeSelector
                    if showsControls || controller.movieRecordingState.blocksClose { headerStatusRow }
                }
            }
        } else if controller.movieRecordingState.blocksClose {
            recordingTally.frame(maxWidth: .infinity)
        }
    }

    private var modeSelector: some View {
        ShootingModeBar(selection: mode, disabledModes: disabledModes, onSelect: selectMode)
            .frame(maxWidth: 360)
    }

    private var headerStatusRow: some View {
        HStack {
            if showsControls { inputStatus }
            Spacer(minLength: 0)
            if controller.movieRecordingState.blocksClose || (showsControls && canEnterFullScreen) {
                recordingTally
            }
        }
    }

    private var recordingTally: some View {
        recordingStatus
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.84), in: .rect(cornerRadius: 5))
    }

    private var inputStatus: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(model.modelName ?? "USB 相机", systemImage: "cable.connector")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: 112, alignment: .leading)
            if controller.isMovieMonitorActive, controller.liveViewState == .streaming,
               let frame = controller.liveViewFrame?.cgImage {
                Text(verbatim: "JPEG \(frame.width)×\(frame.height)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("取景 JPEG，\(frame.width) 乘 \(frame.height) 像素")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.86), in: .rect(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var recordingStatus: some View {
        switch controller.movieRecordingState {
        case .idle:
            Label("待机", systemImage: "circle")
                .font(.caption.weight(.semibold))
        case .starting:
            ProgressView("正在开始").font(.caption)
        case .recording:
            HStack(spacing: 8) {
                Label("REC", systemImage: "circle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.red)
                    .accessibilityLabel("录制中")
                if let recordingStartedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(elapsedTime(since: recordingStartedAt))
                            .font(.callout.monospacedDigit().weight(.semibold))
                    }
                    .accessibilityHidden(true)
                }
            }
        case .stopping:
            ProgressView("正在停止").font(.caption)
        case .uncertain:
            Label("录像待确认", systemImage: "exclamationmark.triangle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.yellow)
        }
    }

    private func elapsedTime(since start: ContinuousClock.Instant) -> String {
        let seconds = max(0, Int(start.duration(to: ContinuousClock().now).components.seconds))
        let hours = seconds / 3600
        let minutes = seconds / 60 % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds % 60)
        }
        return String(format: "%02d:%02d", minutes, seconds % 60)
    }

    private var picture: some View {
        GeometryReader { geometry in
            if canDisplayPreview, let frame = controller.liveViewFrame {
                let size = fittedSize(frame.size, in: geometry.size)
                frameSurface(frame, size: size, landscape: geometry.size.width > geometry.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: handlePictureTap)
                    .accessibilityAction(named: Text(pictureActionTitle)) {
                        handlePictureTap()
                    }
            } else {
                pictureStatus
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func fittedSize(_ image: CGSize, in available: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return .zero }
        let scale = min(available.width / image.width, available.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    private func frameSurface(_ image: UIImage, size: CGSize, landscape: Bool) -> some View {
        let usesSynchronizedFrame = showsControls && (
            lutLibrary.activeLUT != nil || analysisOptions.zebras ||
            analysisOptions.focusPeaking || analysisOptions.falseColor
        )
        let processed = usesSynchronizedFrame ? analyzer.result : nil
        let processedImage = processed.map { $0.falseColor ?? $0.frame }
        let background = processedImage.map { UIImage(cgImage: $0, scale: image.scale, orientation: image.imageOrientation) } ?? image

        return ZStack(alignment: .bottomLeading) {
            ZStack {
                Image(uiImage: background)
                    .resizable()
                    .interpolation(analysisOptions.falseColor ? .none : .medium)
                    .frame(width: size.width, height: size.height)
                    .accessibilityLabel("相机视频监看画面")
                if let overlay = processed?.overlay {
                    Image(uiImage: UIImage(cgImage: overlay, scale: image.scale, orientation: image.imageOrientation))
                        .resizable()
                        .interpolation(.none)
                        .frame(width: size.width, height: size.height)
                        .accessibilityHidden(true)
                }
            }
            .scaleEffect(magnified && showsControls ? 2 : 1)
            .clipped()
            if showsControls && (showsGrid || frameGuide != .off) {
                MonitorFramingGuides(grid: showsGrid, guide: frameGuide)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if showsControls && controller.movieRecordingState == .recording {
                Rectangle()
                    .strokeBorder(.red.opacity(0.85), lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if showsControls && !hasFooterNotice {
                exposureScope
                    .padding(.leading, 8)
                    .padding(.bottom, landscape ? (analysisOptions.falseColor ? 85 : 68) : 8)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    @ViewBuilder
    private var exposureScope: some View {
        if analysisOptions.waveform, let waveform = analyzer.result?.waveform?.image {
            MonitorLumaWaveform(image: waveform, afterLUT: exposureAfterLUT)
        } else if analysisOptions.histogram, let bins = analyzer.result?.histogram, !bins.isEmpty {
            MonitorLumaHistogram(bins: bins, afterLUT: exposureAfterLUT)
        }
    }

    @ViewBuilder
    private var bottomControls: some View {
        footer
        if showsControls {
            ViewThatFits(in: .horizontal) {
                monitorTools(compact: false)
                monitorTools(compact: true)
            }
            .padding(.horizontal, 5)
            .background(.black.opacity(0.90), in: .rect(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.17), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .padding(.bottom, 4)
        }
    }

    private func monitorTools(compact: Bool) -> some View {
        HStack(spacing: 2) {
            Menu {
                Picker("亮度示波器", selection: $scope) {
                    ForEach(MonitorScope.allCases) { option in
                        Label(option.title, systemImage: option.symbol).tag(option)
                    }
                }
            } label: {
                commandLabel(scope == .off ? "示波器" : scope.title, symbol: scope.symbol, compact: compact, selected: scope != .off)
            }
            .accessibilityLabel("亮度示波器")
            .accessibilityValue(scope.title)

            toolToggle("假色", symbol: "paintpalette", isOn: $showsFalseColor, compact: compact)
            Menu {
                Toggle("显示斑马纹", isOn: $showsZebras)
                Picker("预览亮度阈值", selection: $zebraThreshold) {
                    ForEach([70, 80, 90, 95, 100], id: \.self) { level in
                        Text(verbatim: "\(level)%").tag(level)
                    }
                }
            } label: {
                commandLabel(showsZebras ? "\(zebraThreshold)%" : "斑马纹",
                             symbol: "line.3.horizontal", compact: compact, selected: showsZebras)
            }
            .accessibilityLabel("斑马纹")
            .accessibilityValue(showsZebras ? "\(zebraThreshold)%" : "关闭")

            toolToggle("峰值", symbol: "scope", isOn: $showsPeaking, compact: compact)
                .accessibilityLabel("峰值对焦")
            framingMenu(compact: compact)
            zoomButton(compact: compact)
            lutButton
        }
        .fixedSize(horizontal: true, vertical: false)
        .buttonStyle(.plain)
    }

    private func framingMenu(compact: Bool) -> some View {
        Menu {
            Toggle("三分线", isOn: $showsGrid)
            Picker("构图参考", selection: $frameGuide) {
                ForEach(MonitorFrameGuide.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            commandLabel("构图", symbol: "viewfinder", compact: compact, selected: showsGrid || frameGuide != .off)
        }
        .accessibilityLabel("构图")
    }

    private func zoomButton(compact: Bool) -> some View {
        Button {
            magnified.toggle()
        } label: {
            commandLabel(magnified ? "2×" : "1×", symbol: "magnifyingglass", compact: compact, selected: magnified)
        }
        .accessibilityLabel(magnified ? "还原画面" : "放大画面两倍")
    }

    private func toolToggle(_ label: String, symbol: String, isOn: Binding<Bool>, compact: Bool) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            commandLabel(label, symbol: symbol, compact: compact, selected: isOn.wrappedValue)
        }
        .accessibilityLabel(label)
        .accessibilityValue(isOn.wrappedValue ? "开启" : "关闭")
    }

    private func commandLabel(_ label: String, symbol: String, compact: Bool, selected: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
            if !compact {
                Text(label).font(.caption.weight(.medium))
            }
        }
        .foregroundStyle(selected ? Color.cyan : .white)
        .padding(.horizontal, compact ? 4 : 9)
        .frame(minWidth: 44, minHeight: 44)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 5)
                    .fill(.cyan.opacity(0.12))
                    .padding(.vertical, 5)
            }
        }
        .contentShape(Rectangle())
    }

    private var lutButton: some View {
        Button {
            showsLUTChooser.toggle()
        } label: {
            Text("LUT")
                .font(.caption.weight(.bold).monospaced())
                .foregroundStyle(lutLibrary.activeLUT != nil || showsLUTChooser ? Color.cyan : .white)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(lutLibrary.isLoading)
        .accessibilityLabel("预览 LUT")
        .accessibilityValue(lutLibrary.activeLUT?.title ?? "无 LUT")
    }

    private var lutChooser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("预览 LUT").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button {
                    showsLUTChooser = false
                    showsLUTImporter = true
                } label: {
                    Label("导入", systemImage: "folder")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(lutLibrary.isLoading)
                .accessibilityLabel("导入 .cube LUT")
                .accessibilityIdentifier("monitor-lut-import")
                Button("关闭 LUT 列表", systemImage: "xmark") {
                    showsLUTChooser = false
                }
                .labelStyle(.iconOnly)
                .buttonStyle(MonitorIconStyle())
                .accessibilityIdentifier("monitor-lut-close")
            }
            .buttonStyle(.plain)
            .padding(.leading, 14)
            Divider()
            ScrollView {
                LazyVStack(spacing: 2) {
                    lutChoice("无 LUT", id: nil)
                    ForEach(lutLibrary.presets) { preset in
                        lutChoice(preset.title, id: preset.id)
                    }
                    Divider().padding(.vertical, 4)
                    Toggle("使用 LUT 后的预览亮度", isOn: $measuresAfterLUT)
                        .disabled(lutLibrary.activeLUT == nil)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                    Link(destination: nikonLUTs) {
                        Label("尼康与 RED 官方 LUT", systemImage: "arrow.up.right.square")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 10)
                            .contentShape(Rectangle())
                    }
                }
                .font(.subheadline)
                .padding(7)
            }
            .accessibilityIdentifier("monitor-lut-list")
        }
        .background(Color(white: 0.10), in: .rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .clipShape(.rect(cornerRadius: 13))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("monitor-lut-panel")
        .accessibilityAction(.escape) { showsLUTChooser = false }
    }

    private func lutChoice(_ title: String, id: UUID?) -> some View {
        let selected = lutLibrary.activeLUT?.id == id
        return Button {
            showsLUTChooser = false
            Task { await runLUTAction { try await lutLibrary.select(id) } }
        } label: {
            HStack(spacing: 8) {
                Text(title).lineLimit(2)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.cyan)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(selected ? Color.cyan.opacity(0.12) : .clear, in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(lutLibrary.isLoading)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func handlePictureTap() {
        if showsLUTChooser {
            showsLUTChooser = false
        } else if showsControls {
            if canEnterFullScreen { selectMode(.fullScreen) }
        } else {
            showsModeSelector.toggle()
        }
    }

    private var pictureActionTitle: String {
        if showsLUTChooser { return "关闭 LUT 列表" }
        if showsControls { return "全屏取景" }
        return showsSelector ? "隐藏模式切换" : "显示模式切换"
    }

    private var canReturnToCapture: Bool {
        !isPreparing && !isClosing && !controller.isBusy && !controller.movieRecordingState.blocksClose
    }

    private var disabledModes: Set<ShootingMode> {
        if isPreparing || isClosing { return [.capture, .monitor, .fullScreen] }
        return canReturnToCapture ? [] : [.capture]
    }

    private func selectMode(_ destination: ShootingMode) {
        guard destination != mode, !disabledModes.contains(destination) else { return }
        showsLUTChooser = false
        if destination == .capture {
            Task { await close() }
        } else {
            showsModeSelector = false
            mode = destination
            if !canReuseCurrentPreview {
                isPreparing = true
                Task { await prepare() }
            }
        }
    }

    private var canEnterFullScreen: Bool {
        guard canDisplayPreview, controller.liveViewFrame != nil,
              !isPreparing, !isClosing, !hasFooterNotice else { return false }
        switch controller.movieRecordingState {
        case .idle, .recording: return true
        case .starting, .stopping, .uncertain: return false
        }
    }

    private var canReuseCurrentPreview: Bool {
        if controller.isMovieMonitorActive && controller.movieRecordingState.blocksClose { return true }
        switch controller.liveViewState {
        case .starting, .waitingForFrame, .streaming:
            return mode == .fullScreen || controller.isMovieMonitorActive
        case .idle, .stopping, .failed:
            return false
        }
    }

    private func importLUTs(_ result: Result<[URL], any Error>) {
        Task {
            do {
                var failures: [String] = []
                for url in try result.get() {
                    do {
                        try await lutLibrary.importFile(at: url)
                    } catch is CancellationError {
                        return
                    } catch {
                        failures.append("\(url.lastPathComponent) · \(error.localizedDescription)")
                    }
                }
                if !failures.isEmpty { lutError = failures.joined(separator: "\n") }
            } catch {
                lutError = error.localizedDescription
            }
        }
    }

    private func runLUTAction(_ action: () async throws -> Void) async {
        do {
            try await action()
        } catch is CancellationError {
            return
        } catch {
            lutError = error.localizedDescription
        }
    }

    private var canStopRecording: Bool { controller.movieRecordingState.canStop }

    private var recordButton: some View {
        let isTransitioning = controller.movieRecordingState == .starting || controller.movieRecordingState == .stopping
        return Button {
            Task {
                if canStopRecording {
                    await controller.stopMovieRecording()
                } else {
                    await controller.startMovieRecording()
                }
            }
        } label: {
            ZStack {
                Circle().fill(.black.opacity(0.82))
                Circle().strokeBorder(.white.opacity(0.92), lineWidth: 1.5)
                if isTransitioning {
                    ProgressView().tint(.white)
                } else if canStopRecording {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.red)
                        .frame(width: 22, height: 22)
                } else {
                    Circle().fill(.red)
                        .frame(width: 33, height: 33)
                }
            }
            .frame(width: 54, height: 54)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(model.phase != .ready || controller.isBusy || isPreparing || isClosing ||
                  (!canStopRecording && !controller.canStartMovieRecording))
        .accessibilityLabel(canStopRecording ? "停止录像" : "开始录像")
    }

    private var hasFooterNotice: Bool {
        if case .uncertain = controller.movieRecordingState { return true }
        return analyzer.errorMessage != nil || (controller.liveViewState == .streaming && controller.errorMessage != nil)
    }

    @ViewBuilder
    private var footer: some View {
        if case let .uncertain(reason) = controller.movieRecordingState {
            VStack(alignment: .center, spacing: 5) {
                Text(reason)
                if model.phase == .ready {
                    Text("也可直接用机身停录，再检查 REC 指示。")
                } else {
                    Button("我已在机身停止录像") { confirmsBodyStop = true }
                        .buttonStyle(.bordered)
                }
            }
            .modifier(MonitorNoticeStyle())
        } else if let message = (controller.liveViewState == .streaming ? controller.errorMessage : nil) ?? analyzer.errorMessage {
            Text(message).modifier(MonitorNoticeStyle())
        } else if showsControls {
            if analysisOptions.falseColor && controller.liveViewState == .streaming {
                MonitorFalseColorLegend(afterLUT: exposureAfterLUT)
                    .padding(.bottom, 4)
            } else {
                HStack {
                    if analysisOptions.zebras {
                        footerLabel(exposureAfterLUT ? "斑马纹 \(zebraThreshold)% · LUT 后" : "斑马纹 \(zebraThreshold)% · 输入")
                    }
                    Spacer(minLength: 0)
                    if let lut = lutLibrary.activeLUT {
                        footerLabel("预览 LUT · \(lut.title)")
                            .frame(maxWidth: 252, alignment: .trailing)
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }

    private func footerLabel(_ text: String) -> some View {
        Text(text)
            .lineLimit(1)
            .truncationMode(.middle)
            .font(.caption2.monospaced())
            .foregroundStyle(.white.opacity(0.87))
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(.black.opacity(0.76), in: Capsule())
    }

    @ViewBuilder
    private var pictureStatus: some View {
        if model.phase != .ready {
            VStack(spacing: 8) {
                Label("USB 相机未就绪", systemImage: "cable.connector")
                if !controller.movieRecordingState.blocksClose {
                    Text("请在「拍摄」连接相机并点「准备拍摄」。").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .multilineTextAlignment(.center)
        } else if !canStartPreview && !controller.movieRecordingState.blocksClose {
            if controller.phase == .ready {
                Text(mode == .monitor ? "当前相机未提供视频监看。" : "当前相机未提供 USB 实时取景。")
            } else {
                Text("请在「拍摄」中点「准备拍摄」。")
            }
        } else {
            switch controller.liveViewState {
            case .starting, .waitingForFrame, .streaming:
                ProgressView("正在等待相机画面")
            case .stopping:
                ProgressView("正在结束监看")
            case let .failed(reason, requiresReconnect):
                pictureRecovery(reason, requiresReconnect: requiresReconnect)
            case .idle:
                if isPreparing {
                    ProgressView(mode == .monitor ? "正在准备视频监看" : "正在准备实时取景")
                } else if isClosing {
                    ProgressView("正在结束监看")
                } else {
                    pictureRecovery(controller.errorMessage ?? "取景画面未开启。", requiresReconnect: false)
                }
            }
        }
    }

    private func pictureRecovery(_ reason: String, requiresReconnect: Bool) -> some View {
        VStack(spacing: 12) {
            Text(reason).fixedSize(horizontal: false, vertical: true)
            if !controller.movieRecordingState.blocksClose {
                if requiresReconnect {
                    Text("请到「拍摄」重新连接相机。").foregroundStyle(.secondary)
                } else {
                    Button(mode == .monitor ? "重试监看" : "重试取景", systemImage: "arrow.clockwise") {
                        Task { await prepare() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isPreparing || isClosing || controller.isBusy)
                }
            }
        }
        .font(.subheadline)
        .multilineTextAlignment(.center)
    }

    private var exposureAfterLUT: Bool {
        measuresAfterLUT && lutLibrary.activeLUT != nil && analyzer.errorMessage == nil
    }

    private var analysisOptions: MonitorAnalysisOptions {
        MonitorAnalysisOptions(
            histogram: showsControls && scope == .histogram,
            waveform: showsControls && scope == .waveform,
            zebras: showsControls && showsZebras,
            zebraThreshold: zebraThreshold,
            focusPeaking: showsControls && showsPeaking,
            falseColor: showsControls && showsFalseColor,
            measureAfterLUT: measuresAfterLUT
        )
    }

    private func updateAnalysis(for image: UIImage?) {
        guard showsControls, canDisplayPreview, let frame = image?.cgImage else {
            analyzer.reset()
            return
        }
        analyzer.update(frame: frame, options: analysisOptions, lut: lutLibrary.activeLUT)
    }

    private var canStartPreview: Bool {
        mode == .monitor ? controller.canMonitorMovies : controller.canLiveView
    }

    private func prepare() async {
        isPreparing = true
        defer { isPreparing = false }
        guard canStartPreview, !canReuseCurrentPreview, !controller.liveViewState.requiresReconnect else { return }
        if mode == .monitor {
            await controller.prepareMovieMonitor()
        } else {
            // The fullscreen tab can display either an existing movie feed or ordinary live view.
            if controller.isMovieMonitorActive { await controller.closeMovieMonitor() }
            await controller.startLiveView()
        }
    }

    private func close() async {
        guard canReturnToCapture else { return }
        isClosing = true
        defer { isClosing = false }
        if controller.isMovieMonitorActive { await controller.closeMovieMonitor() }
        if !controller.movieRecordingState.blocksClose { mode = .capture }
    }
}

private struct MonitorIconStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(selected ? Color.cyan : .white)
            .frame(minWidth: 44, minHeight: 44)
            .background {
                if selected || configuration.isPressed {
                    Color.white.opacity(0.12).clipShape(.rect(cornerRadius: 10))
                }
            }
            .contentShape(Rectangle())
    }
}

private struct MonitorNoticeStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.footnote)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 10))
            .padding(.bottom, 5)
    }
}

private enum MonitorScope: String, CaseIterable, Identifiable {
    case waveform, histogram, off

    var id: Self { self }

    var title: String {
        switch self {
        case .waveform: "波形"
        case .histogram: "直方图"
        case .off: "关闭"
        }
    }

    var symbol: String {
        switch self {
        case .waveform, .off: "waveform"
        case .histogram: "chart.bar.xaxis"
        }
    }
}

private enum MonitorFrameGuide: String, CaseIterable, Identifiable {
    case off, center, widescreen, square, vertical

    var id: Self { self }

    var title: String {
        switch self {
        case .off: "关闭"
        case .center: "中心标记"
        case .widescreen: "2.39:1"
        case .square: "1:1"
        case .vertical: "9:16"
        }
    }

    var aspect: CGFloat? {
        switch self {
        case .off, .center: nil
        case .widescreen: 2.39
        case .square: 1
        case .vertical: 9 / 16
        }
    }
}

private struct MonitorFramingGuides: View {
    let grid: Bool
    let guide: MonitorFrameGuide

    var body: some View {
        Canvas { context, size in
            var lines = Path()
            if let aspect = guide.aspect {
                let width = min(size.width, size.height * aspect)
                let height = width / aspect
                let guideRect = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
                var matte = Path(CGRect(origin: .zero, size: size))
                matte.addRect(guideRect)
                context.fill(matte, with: .color(.black.opacity(0.45)), style: FillStyle(eoFill: true))
                lines.addRect(guideRect)
            }
            if grid {
                for fraction: CGFloat in [1.0 / 3, 2.0 / 3] {
                    let x = size.width * fraction
                    let y = size.height * fraction
                    lines.move(to: CGPoint(x: x, y: 0))
                    lines.addLine(to: CGPoint(x: x, y: size.height))
                    lines.move(to: CGPoint(x: 0, y: y))
                    lines.addLine(to: CGPoint(x: size.width, y: y))
                }
            }
            if guide == .center {
                let x = size.width / 2
                let y = size.height / 2
                lines.move(to: CGPoint(x: x - 8, y: y))
                lines.addLine(to: CGPoint(x: x + 8, y: y))
                lines.move(to: CGPoint(x: x, y: y - 8))
                lines.addLine(to: CGPoint(x: x, y: y + 8))
            }
            context.stroke(lines, with: .color(.black.opacity(0.60)), lineWidth: 2)
            context.stroke(lines, with: .color(.white.opacity(0.75)), lineWidth: 0.75)
        }
    }
}

private struct MonitorLumaWaveform: View {
    let image: CGImage
    let afterLUT: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(afterLUT ? "亮度波形 · LUT 后 %" : "亮度波形 · 输入 %")
                .font(.system(size: 10, weight: .medium))
            HStack(spacing: 4) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("100")
                    Spacer(minLength: 0)
                    Text("50")
                    Spacer(minLength: 0)
                    Text("0")
                }
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(.white.opacity(0.70))
                .frame(width: 18)

                ZStack {
                    Canvas { context, size in
                        var grid = Path()
                        for fraction: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
                            let y = min(size.height - 0.5, max(0.5, size.height * fraction))
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        context.stroke(grid, with: .color(.white.opacity(0.26)), lineWidth: 0.5)
                    }
                    Image(uiImage: UIImage(cgImage: image))
                        .resizable()
                        .interpolation(.none)
                }
                .frame(width: 114)
            }
            .frame(height: 52)
        }
        .padding(7)
        .background(.black.opacity(0.87), in: .rect(cornerRadius: 7))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(afterLUT ? "LUT 后预览亮度波形，相对亮度零至百分之百" : "输入预览亮度波形，相对亮度零至百分之百")
    }
}

private struct MonitorFalseColorLegend: View {
    let afterLUT: Bool

    var body: some View {
        HStack(spacing: 1) {
            Text(afterLUT ? "LUT 后 %" : "输入 %")
                .font(.system(size: 9, weight: .medium))
                .padding(.trailing, 5)
            ForEach(MonitorFalseColorBand.bands) { band in
                VStack(spacing: 2) {
                    Rectangle()
                        .fill(Color(red: Double(band.rgb.x) / 255,
                                    green: Double(band.rgb.y) / 255,
                                    blue: Double(band.rgb.z) / 255))
                        .frame(height: 4)
                    Text(verbatim: "\(band.lowerPercent)–\(band.upperPercent)")
                        .font(.system(size: 8, design: .monospaced))
                        .fixedSize()
                }
                .frame(minWidth: 32)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .fixedSize(horizontal: true, vertical: false)
        .background(.black.opacity(0.88), in: .rect(cornerRadius: 6))
        .accessibilityLabel(afterLUT ? "LUT 后假色，预览相对亮度百分比" : "输入假色，预览相对亮度百分比")
    }
}

private struct MonitorLumaHistogram: View {
    let bins: [Int]
    let afterLUT: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(afterLUT ? "亮度 · LUT 后" : "亮度 · 输入")
                .font(.caption2.monospaced())
                .foregroundStyle(.white.opacity(0.83))
            Canvas { context, size in
                guard let peak = bins.max(), peak > 0 else { return }
                let width = size.width / CGFloat(bins.count)
                var bars = Path()
                for (index, count) in bins.enumerated() {
                    let height = CGFloat(count) / CGFloat(peak) * size.height
                    bars.addRect(CGRect(x: CGFloat(index) * width, y: size.height - height, width: width, height: height))
                }
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: size.height - 0.5))
                baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
                context.stroke(baseline, with: .color(.white.opacity(0.29)), lineWidth: 1)
                context.fill(bars, with: .color(.white.opacity(0.88)))
            }
            .frame(width: 100, height: 30)
        }
        .padding(7)
        .background(.black.opacity(0.77), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(afterLUT ? "LUT 后预览亮度直方图" : "输入预览亮度直方图")
    }
}

private struct MovieMonitorLandscapeRequest: UIViewRepresentable {
    func makeUIView(context: Context) -> LandscapeView { LandscapeView() }
    func updateUIView(_ view: LandscapeView, context: Context) {}

    final class LandscapeView: UIView {
        private var hasRequestedLandscape = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard !hasRequestedLandscape, let scene = window?.windowScene else { return }
            hasRequestedLandscape = true
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
        }
    }
}
