import SwiftUI

struct ControlSettingSelection: Identifiable {
    let id: UInt16
    let title: String
}

struct CameraParameterGrid: View {
    @ObservedObject var controller: CameraControl
    var preferredColumnCount = 3
    var spacious = false
    let onOpenSetting: (CameraControlSetting) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("control.hiddenParameters") private var hiddenParameters = Parameter.defaultHidden
    @State private var showAll = false
    @State private var isEditing = false

    private var hiddenIDs: Set<UInt16> {
        Set(hiddenParameters.split(separator: ",").compactMap { UInt16($0) })
    }

    private var columns: [GridItem] {
        let count = dynamicTypeSize >= .accessibility3 ? 1 : (dynamicTypeSize.isAccessibilitySize ? 2 : preferredColumnCount)
        return Array(repeating: GridItem(.flexible(minimum: 0), spacing: tileSpacing, alignment: .top), count: count)
    }

    private var tileSpacing: CGFloat { spacious ? 12 : 9 }

    var body: some View {
        let hidden = hiddenIDs
        let settings = Dictionary(uniqueKeysWithValues: controller.settings.map { ($0.id, $0) })
        let mode = controller.details.first(where: { $0.id == "mode" })?.value
        let available = Parameter.layout.filter { parameter in
            if parameter.id == Parameter.exposureMode { return mode != nil && mode != "相机未返回" }
            guard let setting = settings[parameter.id] else { return false }
            return setting.value != "—"
        }
        let displayed = showAll ? available : available.filter { !hidden.contains($0.id) }

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("拍摄参数")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 0)

                Menu {
                    if available.contains(where: { hidden.contains($0.id) }) {
                        Button(showAll ? "使用我的布局" : "显示全部", systemImage: "square.grid.3x3") {
                            showAll.toggle()
                        }
                    }
                    Button("选择常显参数", systemImage: "slider.horizontal.3") { isEditing = true }
                } label: {
                    Label("显示选项", systemImage: "ellipsis.circle")
                        .font(.caption.weight(.semibold))
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }

            if displayed.isEmpty {
                Text(available.isEmpty ? "相机暂未提供参数读数" : "可在显示选项中选择常显参数")
                    .font(.footnote)
                    .foregroundStyle(ControlPalette.secondary)
                    .padding(.vertical, 10)
            } else {
                LazyVGrid(columns: columns, spacing: tileSpacing) {
                    ForEach(displayed) { parameter in
                        if parameter.id == Parameter.exposureMode {
                            tile(parameter, value: mode ?? "—", indicator: "lock.fill", writable: false)
                                .accessibilityHint("由机身拨盘决定")
                        } else if let setting = settings[parameter.id] {
                            Button {
                                onOpenSetting(setting)
                            } label: {
                                tile(parameter, value: setting.value, indicator: setting.canWrite ? "chevron.up.chevron.down" : "lock.fill", writable: setting.canWrite)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(setting.canWrite ? "打开可用的参数选项" : "查看参数状态")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $isEditing) {
            NavigationStack {
                List {
                    ForEach(available) { item in
                        Toggle(isOn: visibility(for: item.id)) {
                            Label(item.title, systemImage: item.symbol)
                        }
                    }
                    if hiddenParameters != Parameter.defaultHidden {
                        Button("恢复默认显示") {
                            hiddenParameters = Parameter.defaultHidden
                            showAll = false
                        }
                    }
                }
                .navigationTitle("显示参数")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { isEditing = false }
                    }
                }
            }
            .tint(ControlPalette.accent)
            .preferredColorScheme(.dark)
        }
    }

    private func visibility(for id: UInt16) -> Binding<Bool> {
        Binding {
            !hiddenIDs.contains(id)
        } set: { visible in
            var hidden = hiddenIDs
            if visible { hidden.remove(id) } else { hidden.insert(id) }
            hiddenParameters = hidden.sorted().map(String.init).joined(separator: ",")
            showAll = false
        }
    }

    private func tile(_ parameter: Parameter, value: String, indicator: String?, writable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                Image(systemName: parameter.symbol)
                    .accessibilityHidden(true)
                Text(parameter.title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if let indicator {
                    Image(systemName: indicator)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(writable ? ControlPalette.accent : ControlPalette.secondary)
                        .accessibilityHidden(true)
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(ControlPalette.secondary)

            Spacer(minLength: 0)

            Text(value)
                .font(parameter.isNumeric
                      ? .system(spacious ? .title2 : .title3, design: .monospaced).weight(.semibold)
                      : (spacious ? .headline : .callout.weight(.semibold)))
                .foregroundStyle(value == "—" ? ControlPalette.secondary : ControlPalette.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.77)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, spacious ? 13 : 10)
        .padding(.vertical, spacious ? 13 : 9)
        .frame(minHeight: spacious || dynamicTypeSize.isAccessibilitySize ? 105 : 74)
        .background(ControlPalette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(writable ? ControlPalette.line : ControlPalette.line.opacity(0.66), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parameter.title)
        .accessibilityValue(value == "—" ? "暂无读数" : value)
    }

    private struct Parameter: Identifiable {
        static let exposureMode: UInt16 = 0
        private static let pinned: Set<UInt16> = [0x500D, 0x5007, 0x500F, exposureMode, 0x5010, 0x500A]
        static let defaultHidden = layout.map(\.id).filter { !pinned.contains($0) }.sorted().map(String.init).joined(separator: ",")

        let id: UInt16
        let title: String
        let symbol: String
        var isNumeric = false

        static let layout: [Self] = [
            .init(id: 0x500D, title: "快门速度", symbol: "timer", isNumeric: true),
            .init(id: 0x5007, title: "光圈", symbol: "camera.aperture", isNumeric: true),
            .init(id: 0x500F, title: "ISO", symbol: "camera.metering.center.weighted", isNumeric: true),
            .init(id: exposureMode, title: "拍摄模式", symbol: "dial.medium"),
            .init(id: 0x5005, title: "白平衡", symbol: "drop"),
            .init(id: 0x500B, title: "测光", symbol: "rectangle.dashed"),
            .init(id: 0x5010, title: "曝光补偿", symbol: "plusminus", isNumeric: true),
            .init(id: 0x500A, title: "对焦模式", symbol: "scope"),
            .init(id: 0x501C, title: "AF 区域", symbol: "viewfinder"),
            .init(id: 0xFFFF, title: "色调模式", symbol: "circle.lefthalf.filled"),
            .init(id: 0xD140, title: "优化校准", symbol: "slider.horizontal.3"),
            .init(id: 0xD138, title: "减震", symbol: "hand.raised")
        ]
    }
}

struct ControlSettingSheet: View {
    @ObservedObject var controller: CameraControl
    let selection: ControlSettingSelection
    let canEdit: Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if let setting = controller.settings.first(where: { $0.id == selection.id }) {
                List {
                    Section {
                        LabeledContent("当前值", value: setting.value)
                        if let reason = setting.limitation {
                            Text(reason).foregroundStyle(ControlPalette.secondary)
                        }
                    }

                    if !setting.options.isEmpty {
                        Section("可用选项") {
                            ForEach(setting.options) { option in
                                Button {
                                    Task { await controller.set(settingID: setting.id, optionID: option.id) }
                                } label: {
                                    HStack {
                                        Text(option.title)
                                        Spacer()
                                        if option.isSelected { Image(systemName: "checkmark") }
                                    }
                                }
                                .disabled(!canEdit || controller.isBusy || option.isSelected)
                                .accessibilityAddTraits(option.isSelected ? .isSelected : [])
                            }
                        }
                    }
                }
                .navigationTitle(selection.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
        .tint(ControlPalette.accent)
    }
}
