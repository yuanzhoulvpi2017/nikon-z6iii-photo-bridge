import SwiftUI

struct ImportedLibraryView: View {
    @ObservedObject var model: BridgeModel
    @State private var preview: ImportedFile?

    var body: some View {
        Group {
            if model.importedFiles.isEmpty && model.importResults.isEmpty && model.storageErrorMessage == nil {
                ContentUnavailableView(
                    "还没有导入照片",
                    systemImage: "tray.and.arrow.down",
                    description: Text("从相机图库选取照片并导入后，可在这里打开原文件。")
                )
            } else {
                List {
                    if let error = model.storageErrorMessage {
                        Section {
                            Label(error, systemImage: "exclamationmark.circle")
                                .font(.subheadline)
                                .foregroundStyle(BridgePalette.alert)
                                .textSelection(.enabled)
                        }
                    }

                    if !model.importResults.isEmpty {
                        Section("最近一次导入") {
                            let savedToPhotos = model.importResults.filter(\.wasSavedToPhotos).count
                            let localOnly = model.importResults.filter { $0.photosSaveError != nil }.count
                            let failures = model.importResults.count - savedToPhotos - localOnly
                            Label(
                                "已存入系统照片 \(savedToPhotos) 张",
                                systemImage: savedToPhotos == model.importResults.count ? "checkmark.circle" : "exclamationmark.circle"
                            )
                            .foregroundStyle(savedToPhotos == model.importResults.count ? BridgePalette.success : BridgePalette.alert)
                            if localOnly > 0 { Text("仅保存在影桥 \(localOnly) 张").font(.subheadline) }
                            if failures > 0 { Text("下载失败 \(failures) 张").font(.subheadline) }
                            ForEach(model.importResults.filter { !$0.wasSavedToPhotos }) { result in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(result.filename).font(.subheadline.weight(.semibold))
                                    if let error = result.errorMessage ?? result.photosSaveError {
                                        Text(error)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }

                    if !model.importedFiles.isEmpty {
                        Section("原文件") {
                            ForEach(model.importedFiles) { file in
                                Button {
                                    preview = file
                                } label: {
                                    ImportedFileRow(file: file)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .background(BridgePalette.page)
        .sheet(item: $preview) { file in
            OriginalPreviewView(file: file)
        }
    }
}

private struct ImportedFileRow: View {
    let file: ImportedFile

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "photo")
                .font(.headline)
                .foregroundStyle(BridgePalette.accent)
                .frame(width: 42, height: 42)
                .background(BridgePalette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(file.filename)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        let size = ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)
        if let date = file.date {
            return "\(size) · \(date.formatted(.dateTime.year().month().day().hour().minute()))"
        }
        return size
    }
}
