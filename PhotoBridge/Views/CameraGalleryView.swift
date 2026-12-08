import SwiftUI
import UIKit

struct CameraGalleryView: View {
    @ObservedObject var model: BridgeModel
    let onShowConnection: () -> Void
    let onShowImportResults: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("gallery.density") private var density: GalleryDensity = .standard
    @State private var dateFilter: GalleryDateFilter = .all
    @State private var formatFilter: CameraPhotoFormat?
    @State private var customDateRange: ClosedRange<Date>?
    @State private var showsDateRange = false
    @State private var isSelecting = false
    @State private var sweepSelection: GallerySweepSelection?
    @State private var preview: GalleryPreviewItem?
    @State private var completedImportNotice: UUID?

    private let gridSpacing: CGFloat = 2

    private var hasFilters: Bool { dateFilter != .all || formatFilter != nil }

    private var filteredPhotos: [CameraPhoto] {
        guard hasFilters else { return model.photos }
        let dates = dateFilter.interval(in: .current, custom: customDateRange)
        return model.photos.filter { photo in
            if let formatFilter, formatFilter != photo.format { return false }
            guard let dates else { return true }
            return photo.date.map { dates.contains($0) } ?? false
        }
    }

    var body: some View {
        let visiblePhotos = filteredPhotos
        let selectedIDs = sweepSelection?.selectedIDs ?? model.selectedIDs
        let selectedCount = selectedIDs.count
        let visibleSelectedCount = hasFilters && selectedCount > 0
            ? visiblePhotos.lazy.filter { selectedIDs.contains($0.id) }.count
            : selectedCount

        galleryContent(visiblePhotos, selectedIDs: selectedIDs)
            .background(Color(uiColor: .systemBackground))
            .navigationTitle(isSelecting && selectedCount > 0 ? "已选 \(selectedCount) 张" : "最近照片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isSelecting {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") {
                            isSelecting = false
                            model.clearSelection()
                        }
                    }
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onShowImportResults) {
                            Label("已导入", systemImage: "tray.and.arrow.down")
                        }
                    }
                }

                if model.canBrowsePhotos && !model.photos.isEmpty {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        galleryMenu(visiblePhotos: visiblePhotos, visibleSelectedCount: visibleSelectedCount)
                            .disabled(model.importProgress != nil || sweepSelection != nil)

                        if isSelecting {
                            Button(selectedCount > 0 ? "导入 \(selectedCount) 张" : "导入") {
                                model.importSelected()
                                if model.importProgress != nil { isSelecting = false }
                            }
                            .disabled(selectedCount == 0 || !model.canImportPhotos || model.importProgress != nil || sweepSelection != nil)
                        } else if !visiblePhotos.isEmpty {
                            Button("选择") { isSelecting = true }
                                .disabled(model.importProgress != nil)
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                statusOverlay(hiddenSelectionCount: selectedCount - visibleSelectedCount)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            .onChange(of: model.importProgress == nil) { _, isIdle in
                sweepSelection = nil
                completedImportNotice = isIdle && !model.importResults.isEmpty ? UUID() : nil
            }
            .onChange(of: model.canBrowsePhotos) { _, canBrowse in
                if !canBrowse { isSelecting = false }
            }
            .onChange(of: isSelecting) { _, selecting in
                if !selecting { sweepSelection = nil }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { sweepSelection = nil }
            }
            .onDisappear { sweepSelection = nil }
            .task(id: completedImportNotice) {
                guard let notice = completedImportNotice else { return }
                do {
                    try await Task.sleep(for: .seconds(6))
                    if completedImportNotice == notice { completedImportNotice = nil }
                } catch {
                    return
                }
            }
            .sheet(item: $preview) { item in
                GalleryPhotoPreview(
                    item: item,
                    canLoadThumbnail: model.canImportPhotos,
                    loadThumbnail: model.thumbnail
                )
            }
            .sheet(isPresented: $showsDateRange) {
                GalleryDateRangeSheet(initialRange: customDateRange) { range in
                    customDateRange = range
                    dateFilter = .custom
                }
            }
    }

    @ViewBuilder
    private func galleryContent(_ visiblePhotos: [CameraPhoto], selectedIDs: Set<String>) -> some View {
        if model.canBrowsePhotos && !model.photos.isEmpty {
            if visiblePhotos.isEmpty {
                ContentUnavailableView {
                    Label("没有符合筛选的照片", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(model.phase == .loading ? "iOS 正在准备相机目录。" : "筛选范围为最近 \(CameraCatalog.recentPhotoLimit) 张。")
                } actions: {
                    Button("清除筛选", action: clearFilters)
                        .buttonStyle(.bordered)
                }
            } else {
                photoGrid(visiblePhotos, selectedIDs: selectedIDs)
            }
        } else if model.isCatalogIndexing {
            ProgressView("正在整理最近照片")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.phase == .ready {
            ContentUnavailableView(
                "没有可导入的照片",
                systemImage: "photo.on.rectangle",
                description: Text("可导入 JPEG、HEIF 和尼康 NEF 文件。")
            )
        } else if model.phase == .loading {
            catalogStatus
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.phase == .connecting {
            ProgressView("正在打开相机会话")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.phase == .detected {
            ContentUnavailableView {
                Label("相机已识别", systemImage: "sdcard")
            } description: {
                Text("最多显示最近 \(CameraCatalog.recentPhotoLimit) 张可导入的照片。")
            } actions: {
                Button("查看最近 \(CameraCatalog.recentPhotoLimit) 张", action: model.camera.openSession)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("相机图库不可用", systemImage: "camera")
            } description: {
                Text("连接相机后即可浏览存储卡。")
            } actions: {
                Button("前往连接", action: onShowConnection)
                    .buttonStyle(.bordered)
            }
        }
    }

    private func photoGrid(_ photos: [CameraPhoto], selectedIDs: Set<String>) -> some View {
        GeometryReader { geometry in
            let gridWidth = max(0, geometry.size.width - 2 * gridSpacing)
            let columnCount = horizontalSizeClass == .regular
                ? max(1, Int((gridWidth + gridSpacing) / (density.regularMinimum + gridSpacing)))
                : density.compactColumns
            let layout = GalleryGridLayout(width: gridWidth, columns: columnCount, spacing: gridSpacing,
                                           rightToLeft: layoutDirection == .rightToLeft)
            let context = GallerySweepContext(layout: layout, viewportHeight: geometry.size.height, density: density,
                                              dateFilter: dateFilter, formatFilter: formatFilter,
                                              customDateRange: customDateRange, photos: photos)
            let columns = Array(repeating: GridItem(.fixed(layout.cellSize), spacing: gridSpacing), count: columnCount)

            ScrollView {
                LazyVGrid(columns: columns, spacing: gridSpacing) {
                    ForEach(photos) { photo in
                        CameraPhotoTile(
                            photo: photo,
                            isSelecting: isSelecting,
                            isSelected: selectedIDs.contains(photo.id),
                            canLoadThumbnail: model.canImportPhotos,
                            loadThumbnail: model.thumbnail
                        ) { thumbnail in
                            if isSelecting {
                                if sweepSelection == nil { model.toggleSelection(photo) }
                            } else {
                                preview = GalleryPreviewItem(photo: photo, thumbnail: thumbnail)
                            }
                        }
                    }
                }
                .background {
                    GallerySwipeRecognizer(
                        isEnabled: isSelecting && model.importProgress == nil,
                        canStart: { layout.index(at: $0, count: photos.count, isStart: true) != nil },
                        onStart: { beginSweep(at: $0, in: context) },
                        onMove: { moveSweep(to: $0, in: context) },
                        onFinish: { finishSweep(commit: $0, in: context) }
                    )
                }
                .padding(.horizontal, gridSpacing)
                .padding(.top, gridSpacing)
            }
            .onChange(of: context) { _, _ in sweepSelection = nil }
            .onDisappear { sweepSelection = nil }
            .simultaneousGesture(MagnifyGesture().onEnded { value in
                let levels = GalleryDensity.allCases
                guard let current = levels.firstIndex(of: density) else { return }
                if value.magnification > 1.2, current > 0 {
                    density = levels[current - 1]
                } else if value.magnification < 0.83, current + 1 < levels.count {
                    density = levels[current + 1]
                }
            })
        }
    }

    private func beginSweep(at point: CGPoint, in context: GallerySweepContext) {
        guard isSelecting, model.importProgress == nil,
              let index = context.layout.index(at: point, count: context.photos.count, isStart: true) else { return }
        sweepSelection = GallerySweepSelection(context: context, originalIDs: model.selectedIDs,
                                                anchor: index, endpoint: index)
    }

    private func moveSweep(to point: CGPoint, in context: GallerySweepContext) {
        guard let selection = sweepSelection, selection.context == context,
              let endpoint = context.layout.index(at: point, count: context.photos.count),
              endpoint != selection.endpoint else { return }
        sweepSelection?.endpoint = endpoint
    }

    private func finishSweep(commit: Bool, in context: GallerySweepContext) {
        if commit, isSelecting, let selection = sweepSelection, selection.context == context {
            model.commitSweepSelection(selection.selectedIDs, replacing: selection.originalIDs)
        }
        sweepSelection = nil
    }

    private func galleryMenu(visiblePhotos: [CameraPhoto], visibleSelectedCount: Int) -> some View {
        Menu {
            Section(hasFilters ? "筛选结果 · \(visiblePhotos.count) 张" : "相机存储卡 · \(visiblePhotos.count) 张") {
                Menu {
                    ForEach(GalleryDateFilter.allCases, id: \.self) { filter in
                        Button {
                            if filter == .custom {
                                showsDateRange = true
                            } else {
                                dateFilter = filter
                            }
                        } label: {
                            menuChoice(filter.rawValue, selected: dateFilter == filter)
                        }
                    }
                } label: {
                    Label(dateFilterTitle, systemImage: "calendar")
                }

                Menu {
                    Button { formatFilter = nil } label: {
                        menuChoice("全部格式", selected: formatFilter == nil)
                    }

                    ForEach([CameraPhotoFormat.jpeg, .heif, .nef], id: \.self) { format in
                        Button { formatFilter = format } label: {
                            menuChoice(format.rawValue, selected: formatFilter == format)
                        }
                    }
                } label: {
                    Label(formatFilter?.rawValue ?? "全部格式", systemImage: "doc")
                }

                if hasFilters {
                    Button("清除筛选", systemImage: "xmark.circle", action: clearFilters)
                }
            }

            Section {
                Picker("缩略图大小", systemImage: "square.grid.3x3", selection: $density) {
                    ForEach(GalleryDensity.allCases, id: \.self) { level in
                        Text(level.rawValue).tag(level)
                    }
                }
            }

            if isSelecting && !visiblePhotos.isEmpty {
                Section {
                    if visibleSelectedCount == visiblePhotos.count {
                        Button(hasFilters ? "取消当前选择" : "取消全选", systemImage: "circle") {
                            model.deselectPhotos(visiblePhotos)
                        }
                    } else {
                        Button(selectAllTitle, systemImage: "checkmark.circle") {
                            model.selectPhotos(visiblePhotos)
                        }
                    }
                }
            }
        } label: {
            Label("筛选与显示", systemImage: hasFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityValue(hasFilters ? Text("已应用筛选") : Text("最近照片"))
    }

    private var dateFilterTitle: String {
        guard dateFilter == .custom, let customDateRange else { return dateFilter.rawValue }
        let start = customDateRange.lowerBound.formatted(date: .numeric, time: .omitted)
        let end = customDateRange.upperBound.formatted(date: .numeric, time: .omitted)
        return "\(start) 至 \(end)"
    }

    private var selectAllTitle: String {
        if hasFilters { return "全选当前结果" }
        return model.phase == .loading ? "选择已读取" : "全选"
    }

    @ViewBuilder
    private func menuChoice(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private func clearFilters() {
        dateFilter = .all
        formatFilter = nil
    }

    private var catalogStatus: some View {
        CameraCatalogProgressView(
            progress: model.catalogProgress,
            photoCount: model.photos.count,
            isSlow: model.isCatalogSlow
        )
    }

    @ViewBuilder
    private func statusOverlay(hiddenSelectionCount: Int) -> some View {
        if let progress = model.importProgress {
            transferNotice(progress)
                .padding(12)
                .frame(maxWidth: 400)
                .background(.regularMaterial, in: .rect(cornerRadius: 16))
                .allowsHitTesting(false)
        } else if model.phase == .loading && model.canBrowsePhotos {
            catalogStatus
                .padding(12)
                .frame(maxWidth: 400)
                .background(.regularMaterial, in: .rect(cornerRadius: 16))
                .allowsHitTesting(false)
        } else if completedImportNotice != nil {
            recentImport
        } else if isSelecting && hiddenSelectionCount > 0 {
            Text("\(hiddenSelectionCount) 张已选照片不在当前筛选结果中")
                .font(.footnote)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .allowsHitTesting(false)
        }
    }

    private func transferNotice(_ progress: ImportProgress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(progress.savingToPhotos ? "正在保存到系统照片" : "正在导入原图")
                    .fontWeight(.semibold)
                Spacer(minLength: 8)
                Text("\(progress.completed) / \(progress.total)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: progress.fraction)
            HStack {
                Text(progress.filename)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let fileFraction = progress.fileFraction, !progress.savingToPhotos {
                    let percentage = fileFraction.formatted(.percent.precision(.fractionLength(0)))
                    Spacer(minLength: 8)
                    Text(percentage)
                        .monospacedDigit()
                        .accessibilityLabel("当前照片进度 \(percentage)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private var recentImport: some View {
        let failures = model.importResults.filter { $0.file == nil }.count
        let localOnly = model.importResults.filter { $0.photosSaveError != nil }.count
        let saved = model.importResults.count - failures - localOnly
        let hasIssues = failures > 0 || localOnly > 0

        return Button {
            completedImportNotice = nil
            onShowImportResults()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: hasIssues ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(hasIssues ? BridgePalette.alert : BridgePalette.success)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("已存入系统照片 \(saved) 张")
                        .font(.subheadline.weight(.semibold))
                    if localOnly > 0 {
                        Text("仅保存在影桥 \(localOnly) 张")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if failures > 0 {
                        Text("下载失败 \(failures) 张")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Text("查看结果")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.tint)
            }
            .padding(12)
            .frame(maxWidth: 400)
            .background(.regularMaterial, in: .rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

private enum GalleryDensity: String, CaseIterable {
    case large = "大"
    case standard = "标准"
    case compact = "紧凑"

    var compactColumns: Int {
        switch self {
        case .large: 3
        case .standard: 4
        case .compact: 5
        }
    }

    var regularMinimum: CGFloat {
        switch self {
        case .large: 160
        case .standard: 116
        case .compact: 88
        }
    }
}

private struct GalleryGridLayout: Equatable {
    let width: CGFloat
    let columns: Int
    let spacing: CGFloat
    let rightToLeft: Bool

    var cellSize: CGFloat {
        max(0, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
    }

    func index(at point: CGPoint, count: Int, isStart: Bool = false) -> Int? {
        guard count > 0, cellSize > 0, point.x.isFinite, point.y.isFinite else { return nil }
        let stride = cellSize + spacing
        let rows = 1 + (count - 1) / columns
        let height = CGFloat(rows) * stride - spacing
        let x = rightToLeft ? width - point.x : point.x
        let y = point.y

        if isStart {
            guard (0..<width).contains(x), (0..<height).contains(y) else { return nil }
            let column = Int(x / stride)
            let row = Int(y / stride)
            let index = row * columns + column
            guard index < count, x - CGFloat(column) * stride < cellSize,
                  y - CGFloat(row) * stride < cellSize else { return nil }
            return index
        }

        // Between tiles, use the closest row and column so a fast sweep does not leave gaps.
        let column = min(columns - 1, Int((min(max(0, x), width) + spacing / 2) / stride))
        let row = min(rows - 1, Int((min(max(0, y), height) + spacing / 2) / stride))
        return min(row * columns + column, count - 1)
    }
}

private struct GallerySweepContext: Equatable {
    let layout: GalleryGridLayout
    let viewportHeight: CGFloat
    let density: GalleryDensity
    let dateFilter: GalleryDateFilter
    let formatFilter: CameraPhotoFormat?
    let customDateRange: ClosedRange<Date>?
    let photos: [CameraPhoto]
}

private struct GallerySweepSelection {
    let context: GallerySweepContext
    let originalIDs: Set<String>
    let anchor: Int
    var endpoint: Int

    var selectedIDs: Set<String> {
        let range = min(anchor, endpoint)...max(anchor, endpoint)
        let sweptIDs = context.photos[range].lazy.map(\.id)
        if originalIDs.contains(context.photos[anchor].id) {
            return originalIDs.subtracting(sweptIDs)
        }
        return originalIDs.union(sweptIDs)
    }
}

private struct GallerySwipeRecognizer: UIViewRepresentable {
    let isEnabled: Bool
    let canStart: (CGPoint) -> Bool
    let onStart: (CGPoint) -> Void
    let onMove: (CGPoint) -> Void
    let onFinish: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> AnchorView {
        let anchor = AnchorView()
        anchor.isUserInteractionEnabled = false
        anchor.onHierarchyChange = { [weak coordinator = context.coordinator] view in
            coordinator?.attach(to: view)
        }
        return anchor
    }

    func updateUIView(_ anchor: AnchorView, context: Context) {
        context.coordinator.update(self)
        context.coordinator.attach(to: anchor)
    }

    static func dismantleUIView(_ anchor: AnchorView, coordinator: Coordinator) {
        anchor.onHierarchyChange = nil
        coordinator.detach()
    }

    final class AnchorView: UIView {
        var onHierarchyChange: ((AnchorView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onHierarchyChange?(self)
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            onHierarchyChange?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var configuration: GallerySwipeRecognizer
        private weak var anchor: AnchorView?
        private weak var scrollView: UIScrollView?
        private var startPoint: CGPoint?
        private var isSweeping = false

        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(panChanged(_:)))
            recognizer.maximumNumberOfTouches = 1
            recognizer.delegate = self
            recognizer.isEnabled = configuration.isEnabled
            return recognizer
        }()

        init(_ configuration: GallerySwipeRecognizer) {
            self.configuration = configuration
        }

        func update(_ configuration: GallerySwipeRecognizer) {
            self.configuration = configuration
            if pan.isEnabled != configuration.isEnabled {
                if !configuration.isEnabled {
                    startPoint = nil
                    isSweeping = false
                }
                pan.isEnabled = configuration.isEnabled
            }
        }

        func attach(to anchor: AnchorView) {
            var ancestor = anchor.superview
            if anchor.window != nil {
                while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            } else {
                ancestor = nil
            }
            guard let scroll = ancestor as? UIScrollView else {
                detach()
                return
            }
            guard self.anchor !== anchor || scrollView !== scroll else { return }
            detach()
            self.anchor = anchor
            scrollView = scroll
            scroll.addGestureRecognizer(pan)
        }

        func detach() {
            startPoint = nil
            isSweeping = false
            scrollView?.removeGestureRecognizer(pan)
            scrollView = nil
            anchor = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            startPoint = nil
            guard let anchor, configuration.isEnabled else { return false }
            let movement = pan.translation(in: anchor)
            guard abs(movement.x) > 1.2 * abs(movement.y) else { return false }
            let location = pan.location(in: anchor)
            let start = CGPoint(x: location.x - movement.x, y: location.y - movement.y)
            guard configuration.canStart(start) else { return false }
            startPoint = start
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Once the sweep claims a horizontal drag, the scroll pan does not move the tiles under it.
            otherGestureRecognizer === scrollView?.panGestureRecognizer
        }

        @objc private func panChanged(_ recognizer: UIPanGestureRecognizer) {
            guard let anchor else { return }
            switch recognizer.state {
            case .began:
                guard let startPoint else { return }
                isSweeping = true
                configuration.onStart(startPoint)
                configuration.onMove(recognizer.location(in: anchor))
            case .changed where isSweeping:
                configuration.onMove(recognizer.location(in: anchor))
            case .ended where isSweeping:
                configuration.onMove(recognizer.location(in: anchor))
                endSweep(commit: true)
            case .cancelled, .failed:
                endSweep(commit: false)
            default:
                break
            }
        }

        private func endSweep(commit: Bool) {
            startPoint = nil
            guard isSweeping else { return }
            isSweeping = false
            configuration.onFinish(commit)
        }
    }
}

private enum GalleryDateFilter: String, CaseIterable {
    case all = "全部日期"
    case today = "今天"
    case week = "最近 7 天"
    case month = "最近 30 天"
    case custom = "自定义日期"

    func interval(in calendar: Calendar, custom: ClosedRange<Date>?) -> Range<Date>? {
        let today = calendar.startOfDay(for: .now)
        let start: Date?
        let end: Date
        switch self {
        case .all: return nil
        case .today:
            start = today
            end = today
        case .week:
            start = calendar.date(byAdding: .day, value: -6, to: today)
            end = today
        case .month:
            start = calendar.date(byAdding: .day, value: -29, to: today)
            end = today
        case .custom:
            guard let custom else { return nil }
            start = calendar.startOfDay(for: custom.lowerBound)
            end = calendar.startOfDay(for: custom.upperBound)
        }
        guard let start, let nextDay = calendar.date(byAdding: .day, value: 1, to: end), start < nextDay else { return nil }
        return start..<nextDay
    }
}

private struct GalleryDateRangeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var startDate: Date
    @State private var endDate: Date
    let onApply: (ClosedRange<Date>) -> Void

    init(initialRange: ClosedRange<Date>?, onApply: @escaping (ClosedRange<Date>) -> Void) {
        let today = Calendar.current.startOfDay(for: .now)
        _startDate = State(initialValue: initialRange?.lowerBound ?? today)
        _endDate = State(initialValue: initialRange?.upperBound ?? today)
        self.onApply = onApply
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("开始日期", selection: $startDate, in: ...endDate, displayedComponents: .date)
                DatePicker("结束日期", selection: $endDate, in: startDate..., displayedComponents: .date)
            }
            .navigationTitle("选择日期范围")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        guard startDate <= endDate else { return }
                        onApply(startDate...endDate)
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct GalleryPreviewItem: Identifiable {
    let photo: CameraPhoto
    let thumbnail: UIImage?
    var id: String { photo.id }
}

private struct GalleryPhotoPreview: View {
    @Environment(\.dismiss) private var dismiss
    let item: GalleryPreviewItem
    let canLoadThumbnail: Bool
    let loadThumbnail: (CameraPhoto) async -> UIImage?
    @State private var loadedThumbnail: UIImage?
    @State private var finishedLoading = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Group {
                    if let thumbnail = item.thumbnail ?? loadedThumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFit()
                            .accessibilityLabel(item.photo.filename)
                    } else if canLoadThumbnail && !finishedLoading {
                        ProgressView("正在读取缩略图")
                    } else {
                        ContentUnavailableView("缩略图不可用", systemImage: "photo")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(spacing: 4) {
                    Text(item.photo.filename)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding(16)
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("缩略图预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .task(id: canLoadThumbnail) {
            guard canLoadThumbnail, item.thumbnail == nil, loadedThumbnail == nil else { return }
            let thumbnail = await loadThumbnail(item.photo)
            guard !Task.isCancelled else { return }
            loadedThumbnail = thumbnail
            finishedLoading = true
        }
    }

    private var details: String {
        let size = ByteCountFormatter.string(fromByteCount: item.photo.size, countStyle: .file)
        if let date = item.photo.date {
            return "\(item.photo.format.rawValue) · \(size) · \(date.formatted(date: .abbreviated, time: .shortened))"
        }
        return "\(item.photo.format.rawValue) · \(size)"
    }
}

private struct CameraPhotoTile: View {
    let photo: CameraPhoto
    let isSelecting: Bool
    let isSelected: Bool
    let canLoadThumbnail: Bool
    let loadThumbnail: (CameraPhoto) async -> UIImage?
    let onTap: (UIImage?) -> Void
    @State private var thumbnail: UIImage?

    var body: some View {
        Button {
            onTap(thumbnail)
        } label: {
            Color(uiColor: .tertiarySystemFill)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        if let thumbnail {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                        } else {
                            Image(systemName: "photo")
                                .font(.headline)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if isSelecting {
                        Text(photo.format.rawValue)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.62), in: .rect(cornerRadius: 3))
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isSelecting && isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .padding(4)
                    }
                }
                .clipped()
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(photo.filename)，\(photo.format.rawValue)"))
        .accessibilityHint(isSelecting ? Text("更改选中状态") : Text("打开缩略图预览"))
        .accessibilityAddTraits(isSelecting && isSelected ? .isSelected : [])
        .task(id: canLoadThumbnail ? photo.id : nil) {
            guard canLoadThumbnail, thumbnail == nil else { return }
            let image = await loadThumbnail(photo)
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
    }
}
