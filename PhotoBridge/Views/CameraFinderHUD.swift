import SwiftUI

struct CameraFinderHUD: View {
    let settings: [CameraControlSetting]
    let selectedID: UInt16?
    let onSelect: (CameraControlSetting) -> Void

    static let primaryOrder: [UInt16] = [0x500D, 0x5007, 0x500F, 0x5010, 0x5005]

    private var primarySettings: [CameraControlSetting] {
        Self.primaryOrder.compactMap { id in settings.first { $0.id == id } }
    }

    private var otherSettings: [CameraControlSetting] {
        settings.filter { !Self.primaryOrder.contains($0.id) }
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(primarySettings) { setting in
                let isSelected = selectedID == setting.id
                Button { onSelect(setting) } label: {
                    VStack(spacing: 2) {
                        Text(Self.shortTitle(setting))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(isSelected ? CameraFinderInk.accent : CameraFinderInk.secondary)
                        Text(shortValue(setting))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(isSelected ? CameraFinderInk.accent : CameraFinderInk.primary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.66)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .padding(.horizontal, 3)
                    .background(isSelected ? CameraFinderInk.accent.opacity(0.12) : .clear, in: Capsule())
                    .contentShape(Rectangle())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(setting.title)
                .accessibilityValue(setting.value)
                .accessibilityAddTraits(.isButton)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityHint("展开弧形刻度")
            }

            if !otherSettings.isEmpty {
                Rectangle()
                    .fill(.white.opacity(0.2))
                    .frame(width: 1, height: 18)
                    .accessibilityHidden(true)
                moreSettings
            }
        }
        .padding(3)
        .frame(maxWidth: primarySettings.isEmpty ? 60 : 432)
        .background(.black.opacity(0.64), in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1).allowsHitTesting(false) }
        .buttonStyle(.plain)
    }

    private var moreSettings: some View {
        let showsMoreSetting = otherSettings.contains { $0.id == selectedID }
        return Menu {
            ForEach(otherSettings) { setting in
                Button { onSelect(setting) } label: {
                    Text(setting.value == "—" ? setting.title : "\(setting.title) · \(setting.value)")
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(showsMoreSetting ? CameraFinderInk.accent : CameraFinderInk.primary)
                .frame(width: 44, height: 42)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("其他相机参数")
    }

    static func shortTitle(_ setting: CameraControlSetting) -> String {
        switch setting.id {
        case 0x500D: "快门"
        case 0x5010: "EV"
        default: setting.title
        }
    }

    private func shortValue(_ setting: CameraControlSetting) -> String {
        switch setting.id {
        case 0x500D where setting.value.hasPrefix("1/"):
            setting.value.replacingOccurrences(of: " 秒", with: "")
        case 0x500F:
            setting.value.replacingOccurrences(of: "ISO ", with: "")
        case 0x5010:
            setting.value.replacingOccurrences(of: " EV", with: "")
        case 0x5005 where setting.value == "自然光自动适应":
            "自然光自动"
        default:
            setting.value
        }
    }
}

enum CameraFinderInk {
    static let background = Color(red: 0.05, green: 0.06, blue: 0.07)
    static let primary = Color(red: 0.98, green: 0.97, blue: 0.93)
    static let secondary = Color(red: 0.78, green: 0.79, blue: 0.79)
    static let accent = Color(red: 1, green: 0.79, blue: 0.43)
}
