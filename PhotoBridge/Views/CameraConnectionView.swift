import SwiftUI

struct CameraConnectionView: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var controller: CameraControl
    let onBrowsePhotos: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                connectionCard

                if let error = model.errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("连接详情", systemImage: "exclamationmark.circle")
                            .font(.headline)
                            .foregroundStyle(BridgePalette.alert)
                        Text(error)
                            .font(.subheadline)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .background(BridgePalette.alert.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
                }

                connectionActions

                if showsConnectionGuide {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("USB-C 直连")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Label("相机网络菜单 → USB → MTP/PTP", systemImage: "camera")
                        Label("用 USB-C 数据线连接开机的相机和 iPhone", systemImage: "cable.connector")
                        Label("解锁 iPhone，并在系统提示时允许访问", systemImage: "lock.open")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 600)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .background(BridgePalette.page)
    }

    private var showsConnectionGuide: Bool {
        switch model.phase {
        case .detected, .connecting, .loading, .ready: false
        case .idle, .searching, .disconnected, .failed: true
        }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .top) {
                Image(systemName: "camera")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(BridgePalette.accent)
                    .frame(width: 62, height: 62)
                    .background(BridgePalette.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 20))
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                Label(model.phase.title, systemImage: model.phase.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(model.phase.color)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(model.phase.color.opacity(0.13), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(model.modelName ?? "Nikon Z6III")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(model.modelName == nil ? "目标相机 · USB-C" : "USB-C 相机")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(22)
        .background {
            RoundedRectangle(cornerRadius: 28)
                .fill(BridgePalette.card.gradient)
        }
    }

    @ViewBuilder
    private var connectionActions: some View {
        switch model.phase {
        case .ready where controller.liveViewState.requiresReconnect:
            Button(action: model.reconnect) {
                Label("重新连接", systemImage: "arrow.clockwise")
            }
            .buttonStyle(BridgePrimaryButtonStyle())
            .disabled(model.importProgress != nil)
        case .detected, .loading, .ready:
            VStack(alignment: .leading, spacing: 16) {
                if model.phase == .loading {
                    CameraCatalogProgressView(
                        progress: model.catalogProgress,
                        photoCount: model.photos.count,
                        isSlow: model.isCatalogSlow
                    )
                }

                Button(action: onBrowsePhotos) {
                    Label("打开图库", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(BridgePrimaryButtonStyle())

                disconnectButton
            }
        case .connecting:
            VStack(alignment: .leading, spacing: 16) {
                ProgressView("正在打开相机会话")
                    .font(.subheadline)
                disconnectButton
            }
        case .idle, .searching, .disconnected, .failed:
            Button(action: model.reconnect) {
                Label(model.phase == .idle ? "连接相机" : "重新连接", systemImage: "arrow.clockwise")
            }
            .buttonStyle(BridgePrimaryButtonStyle())
        }
    }

    private var disconnectButton: some View {
        Button("断开连接", role: .destructive, action: model.disconnect)
            .buttonStyle(.bordered)
            .disabled(model.importProgress != nil)
    }
}

struct CameraCatalogProgressView: View {
    let progress: Double?
    let photoCount: Int
    let isSlow: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let progress {
                ProgressView(value: progress) {
                    Text("iOS 正在准备相机目录")
                } currentValueLabel: {
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                        .accessibilityHidden(true)
                    Text("iOS 正在准备相机目录")
                }
            }

            if photoCount > 0 {
                Text("已识别 \(photoCount) 张最近照片")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isSlow {
                Text("目录进度暂未更新。可继续等待，或断开后重试。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

private struct BridgePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
            .background(BridgePalette.accent, in: RoundedRectangle(cornerRadius: 15))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

private extension CameraPhase {
    var title: String {
        switch self {
        case .idle: "等待连接"
        case .searching: "正在搜索"
        case .detected: "已识别相机"
        case .connecting: "正在连接"
        case .loading: "准备目录"
        case .ready: "已连接"
        case .disconnected: "已断开"
        case .failed: "连接失败"
        }
    }

    var symbol: String {
        switch self {
        case .idle, .disconnected: "link"
        case .searching: "magnifyingglass"
        case .detected: "cable.connector"
        case .connecting, .loading: "ellipsis.circle"
        case .ready: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .idle, .disconnected: .secondary
        case .searching, .detected, .connecting, .loading: BridgePalette.accent
        case .ready: BridgePalette.success
        case .failed: BridgePalette.alert
        }
    }
}
