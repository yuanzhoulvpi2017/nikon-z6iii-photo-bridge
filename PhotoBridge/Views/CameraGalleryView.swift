import SwiftUI
import UIKit

struct CameraGalleryView: View {
    @ObservedObject var model: BridgeModel
    let onShowConnection: () -> Void
    let onShowImportResults: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var galleryColumns: [GridItem] {
        let wide = horizontalSizeClass == .regular
        return [GridItem(.adaptive(minimum: wide ? 132 : 96, maximum: wide ? 202 : 164), spacing: 10)]
    }

    @State private var dateFilter: GalleryDateFilter = .all
    @State private var formatFilter: CameraPhotoFormat?
    @State private var customDateRange: ClosedRange<Date>?
    @State private var showsDateRange = false

    private var hasFilters: Bool { dateFilter != .all || formatFilter != nil }

    private var filteredPhotos: [CameraPhoto] {
        guard hasFilters else { return model.photos }
        let calendar = Calendar.current
        let dates = dateFilter.interval(in: calendar, custom: customDateRange)
        return model.photos.filter { photo in
            if let formatFilter, formatFilter != photo.format { return false }
            guard let dates else { return true }
            return photo.date.map { dates.contains($0) } ?? false
        }
    }

    var body: some View {
        let visiblePhotos = filteredPhotos
        let visibleSelectedCount = hasFilters && !model.selectedIDs.isEmpty
            ? visiblePhotos.lazy.filter { model.selectedIDs.contains($0.id) }.count
            : model.selectedIDs.count

        Group {
            if model.canBrowsePhotos && !model.photos.isEmpty {
                if visiblePhotos.isEmpty {
                    ContentUnavailableView {
                        Label("没有符合筛选的照片", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text(model.phase == .loading ? "相机仍在读取存储卡。" : "可以调整日期或文件类型。")
                    } actions: {
                        Button("清除筛选", action: clearFilters)
                            .buttonStyle(.bordered)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if model.phase == .ready || hasFilters {
                                gallerySummary(count: visiblePhotos.count)
                            }

                            LazyVGrid(columns: galleryColumns, spacing: 14) {
                                ForEach(visiblePhotos) { photo in
                                    CameraPhotoTile(
                                        photo: photo,
                                        isSelected: model.selectedIDs.contains(photo.id),
                                        canLoadThumbnail: model.canImportPhotos,
                                        loadThumbnail: model.thumbnail,
                                        onSelect: { model.toggleSelection(photo) }
                                    )
                                }
                            }
                            .disabled(model.importProgress != nil)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            } else if model.isCatalogIndexing {
                ProgressView("正在整理相机照片")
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
                    Text("需要浏览照片时，再读取相机存储卡。")
                } actions: {
                    Button("读取存储卡", action: model.camera.openSession)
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
        .background(BridgePalette.page)
        .toolbar {
            if model.canBrowsePhotos && !visiblePhotos.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Group {
                        if visibleSelectedCount == visiblePhotos.count {
                            Button(hasFilters ? "取消当前选择" : "取消全选") {
                                model.deselectPhotos(visiblePhotos)
                            }
                        } else {
                            Button(hasFilters ? "全选当前结果" : (model.phase == .loading ? "选择已读取" : "全选")) {
                                model.selectPhotos(visiblePhotos)
                            }
                        }
                    }
                    .disabled(model.importProgress != nil)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if model.phase == .loading && model.canBrowsePhotos {
                    catalogStatus
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                } else if !model.importResults.isEmpty && model.importProgress == nil {
                    recentImport
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }

                if model.canBrowsePhotos && !model.photos.isEmpty {
                    filterControls
                }
            }
            .background(BridgePalette.page)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let progress = model.importProgress {
                transferFooter(progress)
            } else if model.canBrowsePhotos && !model.photos.isEmpty {
                selectionFooter(visiblePhotos: visiblePhotos, visibleSelectedCount: visibleSelectedCount)
            }
        }
        .sheet(isPresented: $showsDateRange) {
            GalleryDateRangeSheet(initialRange: customDateRange) { range in
                customDateRange = range
                dateFilter = .custom
            }
            .tint(BridgePalette.accent)
        }
    }

    private var filterControls: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(GalleryDateFilter.allCases, id: \.self) { filter in
                    Button {
                        if filter == .custom {
                            showsDateRange = true
                        } else {
                            dateFilter = filter
                        }
                    } label: {
                        filterLabel(filter.rawValue, selected: dateFilter == filter)
                    }
                }
            } label: {
                Label(dateFilter.rawValue, systemImage: "calendar")
                    .lineLimit(1)
            }
            .accessibilityHint("按日期筛选")

            Menu {
                Button { formatFilter = nil } label: {
                    filterLabel("全部格式", selected: formatFilter == nil)
                }
                ForEach([CameraPhotoFormat.jpeg, .heif, .nef], id: \.self) { format in
                    Button { formatFilter = format } label: {
                        filterLabel(format.rawValue, selected: formatFilter == format)
                    }
                }
            } label: {
                Label(formatFilter?.rawValue ?? "全部格式", systemImage: "doc")
                    .lineLimit(1)
            }
            .accessibilityHint("按文件类型筛选")

            Spacer(minLength: 0)
            if hasFilters {
                Button(action: clearFilters) {
                    Image(systemName: "xmark.circle.fill")
                        .accessibilityLabel("清除筛选")
                }
            }
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.bordered)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .disabled(model.importProgress != nil)
    }

    @ViewBuilder
    private func filterLabel(_ title: String, selected: Bool) -> some View {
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

    private func gallerySummary(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(hasFilters ? "筛选结果" : "相机存储卡")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(hasFilters ? "\(count) 张符合条件" : "\(count) 张照片")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if dateFilter == .custom, let customDateRange {
                Text("\(customDateRange.lowerBound.formatted(date: .numeric, time: .omitted)) 至 \(customDateRange.upperBound.formatted(date: .numeric, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var catalogStatus: some View {
        CameraCatalogProgressView(
            progress: model.catalogProgress,
            photoCount: model.photos.count,
            isSlow: model.isCatalogSlow
        )
    }

    private func selectionFooter(visiblePhotos: [CameraPhoto], visibleSelectedCount: Int) -> some View {
        let hiddenCount = model.selectedIDs.count - visibleSelectedCount

        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.selectedIDs.isEmpty ? (visiblePhotos.isEmpty ? "未选择照片" : "点按照片选取") : "已选 \(model.selectedIDs.count) 张")
                    .font(.subheadline.weight(.semibold))
                if hiddenCount > 0 {
                    Text("其中 \(hiddenCount) 张不在当前筛选结果中")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !model.selectedIDs.isEmpty {
                    if !model.canImportPhotos {
                        Text("读卡完成后可导入")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if visibleSelectedCount > 0 {
                        Button(hasFilters ? "清除当前选择" : "清除选择") {
                            model.deselectPhotos(visiblePhotos)
                        }
                        .font(.caption)
                    }
                }
            }
            Spacer(minLength: 0)
            if model.canImportPhotos {
                Button(action: model.importSelected) {
                    Label(hiddenCount > 0 ? "导入 \(model.selectedIDs.count) 张" : "导入原图", systemImage: "arrow.down")
                        .fixedSize()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.selectedIDs.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func transferFooter(_ progress: ImportProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(progress.savingToPhotos ? "正在保存到系统照片" : "正在导入原图")
                    .font(.headline)
                Spacer()
                Text("\(progress.completed) / \(progress.total) 张")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let fileFraction = progress.fileFraction, !progress.savingToPhotos {
                ProgressView(value: progress.fraction) {
                    Text(progress.filename)
                        .lineLimit(1)
                } currentValueLabel: {
                    Text("当前照片 \(fileFraction.formatted(.percent.precision(.fractionLength(0))))")
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(progress.filename)
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var recentImport: some View {
        let failures = model.importResults.filter { $0.file == nil }.count
        let successes = model.importResults.count - failures
        let photosSaves = model.importResults.filter(\.wasSavedToPhotos).count
        let photosFailures = model.importResults.filter { $0.photosSaveError != nil }.count
        let hasFailures = failures > 0 || photosFailures > 0

        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: hasFailures ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(hasFailures ? BridgePalette.alert : BridgePalette.success)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("最近一次导入")
                    .font(.subheadline.weight(.semibold))
                Text(failures == 0 ? "原图已导入 \(successes) 张" : "原图已导入 \(successes) 张，失败 \(failures) 张")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if photosSaves > 0 || photosFailures > 0 {
                    Text(photosFailures == 0 ? "已存入系统照片 \(photosSaves) 张" : "系统照片已保存 \(photosSaves) 张，失败 \(photosFailures) 张")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button("查看结果", action: onShowImportResults)
                .font(.subheadline.weight(.semibold))
        }
        .padding(14)
        .background(BridgePalette.card, in: RoundedRectangle(cornerRadius: 18))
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

private struct CameraPhotoTile: View {
    let photo: CameraPhoto
    let isSelected: Bool
    let canLoadThumbnail: Bool
    let loadThumbnail: (CameraPhoto) async -> UIImage?
    let onSelect: () -> Void
    @State private var thumbnail: UIImage?

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 5) {
                Color.clear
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
                                    .font(.title2)
                                    .foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    }
                    .background(BridgePalette.card)
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(isSelected ? BridgePalette.accent : .white.opacity(0.9))
                            .padding(5)
                            .background(.black.opacity(0.58), in: Circle())
                            .padding(6)
                    }
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(BridgePalette.accent, lineWidth: 2)
                        }
                    }
                    .accessibilityHidden(true)

                Text(photo.filename)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(photo.format.rawValue)
                    .font(.caption2.weight(.medium).monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(photo.filename))
        .accessibilityValue(Text(isSelected ? "已选" : "未选"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: canLoadThumbnail ? photo.id : nil) {
            guard canLoadThumbnail, thumbnail == nil else { return }
            let image = await loadThumbnail(photo)
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
    }
}
