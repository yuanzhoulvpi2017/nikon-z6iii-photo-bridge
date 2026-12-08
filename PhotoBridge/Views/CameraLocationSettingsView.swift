import SwiftUI
import UIKit

struct CameraLocationSettingsView: View {
    @ObservedObject var sync: CameraLocationSync
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                Toggle("发送拍摄位置", isOn: Binding(
                    get: { sync.isEnabled },
                    set: sync.setEnabled
                ))

                if sync.isEnabled {
                    Label(locationTitle, systemImage: sync.hasRecentDelivery ? "checkmark.circle.fill" : "location")
                        .foregroundStyle(sync.hasRecentDelivery ? BridgePalette.success : .secondary)
                }

                if let lastDeliveryAt = sync.lastDeliveryAt {
                    LabeledContent("上次蓝牙写入") {
                        Text(lastDeliveryAt, format: .dateTime.hour().minute().second())
                            .monospacedDigit()
                    }
                }

                if sync.status == .locationPermissionRequired || sync.status == .waitingForAccuracy {
                    Button("打开系统设置", systemImage: "gearshape", action: openAppSettings)
                }
            } footer: {
                Text("相机蓝牙就绪且定位已授权后，影桥会在前台发送位置。")
            }

            Section {
                LabeledContent("连接状态", value: bluetoothTitle)
                if let name = sync.selectedCameraName {
                    LabeledContent("相机", value: name)
                }
                bluetoothActions
            } header: {
                Text("相机蓝牙")
            } footer: {
                if !sync.isLinkReady {
                    Text("首次连接时，在机身选择「连接至智能设备 → 配对（蓝牙）→ 开始配对」。如果接着 USB 时无法开启蓝牙，请在传输结束后拔线再试。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("拍摄位置同步")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var bluetoothActions: some View {
        switch sync.linkState {
        case .idle:
            Button("搜索蓝牙相机", systemImage: "magnifyingglass", action: sync.beginDiscovery)
        case .scanning:
            ProgressView("正在搜索蓝牙相机")
            ForEach(sync.devices) { device in
                Button {
                    sync.connect(to: device.id)
                } label: {
                    Label(device.name, systemImage: "camera")
                }
            }
            Button("停止搜索", action: sync.cancelConnection)
        case .connecting:
            ProgressView("正在连接相机蓝牙")
            Button("取消连接", action: sync.cancelConnection)
        case .ready:
            Button("断开蓝牙定位", action: sync.disconnectCamera)
        case let .failed(reason):
            Text(reason).foregroundStyle(BridgePalette.alert)
            Button("重新搜索", systemImage: "arrow.clockwise", action: sync.beginDiscovery)
            Button("打开系统设置", systemImage: "gearshape", action: openAppSettings)
        }
    }

    private var bluetoothTitle: String {
        switch sync.linkState {
        case .idle: "未连接"
        case .scanning: "正在搜索"
        case .connecting: "正在连接"
        case .ready: "已就绪"
        case .failed: "暂不可用"
        }
    }

    private var locationTitle: String {
        switch sync.status {
        case .off: "定位同步已关闭"
        case .paused: "定位同步已暂停"
        case .waitingForCamera where sync.linkState == .idle: "请在下方搜索并连接相机蓝牙"
        case .waitingForCamera: "等待相机蓝牙就绪"
        case .requestingPermission: "等待定位授权"
        case .locationPermissionRequired: "请允许影桥在使用期间访问位置"
        case .waitingForLocation: "等待手机定位"
        case .waitingForAccuracy: "等待更准确的位置和高度，可检查「精确位置」设置"
        case .sending: "正在发送位置"
        case .delivered: "相机蓝牙已确认写入"
        case .stale: "上次发送的位置已过期，等待更新"
        case let .failed(reason): reason
        }
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

struct CameraLocationStatusBadge: View {
    @ObservedObject var sync: CameraLocationSync

    var body: some View {
        if sync.isEnabled {
            let delivered = sync.hasRecentDelivery
            Image(systemName: delivered ? "location.fill" : "location")
                .font(.caption.weight(.semibold))
                .foregroundStyle(delivered ? BridgePalette.success : BridgePalette.alert)
                .accessibilityLabel(delivered ? "位置已发送至相机" : "定位同步待更新")
        }
    }
}
