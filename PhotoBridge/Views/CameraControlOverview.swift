import SwiftUI

struct CameraControlOverview: View {
    @ObservedObject var controller: CameraControl
    var modelName: String? = nil
    var singleColumn = false
    let onOpenSetting: (CameraControlSetting) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(minimum: 0), spacing: 8, alignment: .top),
            count: singleColumn || dynamicTypeSize.isAccessibilitySize ? 1 : 2
        )
    }

    private var sizeSetting: CameraControlSetting? { controller.settings.first { $0.id == 0x5003 } }
    private var qualitySetting: CameraControlSetting? { controller.settings.first { $0.id == 0x5004 } }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            bodyPanel
            lensPanel
            storagePanel
            imagePanel
        }
    }

    private var bodyPanel: some View {
        OverviewPanel(title: "机身", symbol: "camera", minHeight: singleColumn ? 72 : 63) {
            VStack(alignment: .leading, spacing: 1) {
                Text(detail("model") ?? modelName ?? "—")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ControlPalette.primary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Text("固件 \(detail("version") ?? "—")")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ControlPalette.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var lensPanel: some View {
        OverviewPanel(title: "镜头", symbol: "camera.aperture", minHeight: singleColumn ? 72 : 63) {
            Text(detail("lens") ?? "—")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ControlPalette.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.78)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var storagePanel: some View {
        OverviewPanel(title: "存储卡", symbol: "sdcard", minHeight: 81) {
            if controller.storage.isEmpty {
                Text("—")
                    .font(.subheadline)
                    .foregroundStyle(ControlPalette.secondary)
                    .accessibilityLabel("存储卡容量未读取")
            } else {
                VStack(spacing: 5) {
                    ForEach(controller.storage.prefix(2)) { card in
                        storageRow(card)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var imagePanel: some View {
        let settings = [sizeSetting, qualitySetting].compactMap { $0 }
        if settings.isEmpty {
            imagePanelLabel(showAction: false)
                .accessibilityElement(children: .combine)
        } else {
            Menu {
                ForEach(settings) { setting in
                    Button(setting.title) { onOpenSetting(setting) }
                }
            } label: {
                imagePanelLabel(showAction: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("图像格式")
            .accessibilityValue("尺寸 \(sizeSetting?.value ?? "—")，画质 \(qualitySetting?.value ?? "—")")
        }
    }

    private func imagePanelLabel(showAction: Bool) -> some View {
        OverviewPanel(title: "图像格式", symbol: "aspectratio", minHeight: 81, showAction: showAction) {
            VStack(spacing: 5) {
                formatRow("尺寸", value: sizeSetting?.value)
                formatRow("画质", value: qualitySetting?.value)
            }
        }
    }

    private func formatRow(_ title: String, value: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title)
                .foregroundStyle(ControlPalette.secondary)
                .fixedSize()
            Spacer(minLength: 0)
            Text(value ?? "—")
                .foregroundStyle(ControlPalette.primary)
                .fontWeight(.semibold)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.78)
        }
        .font(.caption.monospacedDigit())
    }

    private func storageRow(_ card: CameraControlStorage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(card.title)
                    .foregroundStyle(ControlPalette.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(storageValue(card))
                    .foregroundStyle(ControlPalette.primary)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .layoutPriority(1)
            }
            .font(.caption2.monospacedDigit())

            if let fraction = card.usedFraction {
                ProgressView(value: fraction)
                    .tint(ControlPalette.accent)
                    .accessibilityHidden(true)
            } else {
                Capsule()
                    .fill(ControlPalette.line)
                    .frame(height: 3)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.title)
        .accessibilityValue(card.value)
    }

    private func storageValue(_ card: CameraControlStorage) -> String {
        guard let capacity = card.capacityBytes, let used = card.usedBytes else { return card.value }
        let usedLabel = ByteCountFormatter.string(fromByteCount: Int64(clamping: used), countStyle: .file)
        let capacityLabel = ByteCountFormatter.string(fromByteCount: Int64(clamping: capacity), countStyle: .file)
        return "\(usedLabel) / \(capacityLabel)"
    }

    private func detail(_ id: String) -> String? {
        guard let value = controller.details.first(where: { $0.id == id })?.value,
              !value.isEmpty, value != "相机未返回" else { return nil }
        return value
    }
}

private struct OverviewPanel<Content: View>: View {
    let title: String
    let symbol: String
    let minHeight: CGFloat
    var showAction = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .foregroundStyle(ControlPalette.accent)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(ControlPalette.secondary)
                Spacer(minLength: 0)
                if showAction {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ControlPalette.accent)
                        .accessibilityHidden(true)
                }
            }
            .font(.caption2.weight(.semibold))

            content
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .background(ControlPalette.surface, in: .rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(ControlPalette.line, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .contentShape(.rect(cornerRadius: 13))
    }
}
