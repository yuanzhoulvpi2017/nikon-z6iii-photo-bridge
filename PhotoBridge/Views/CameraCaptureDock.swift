import SwiftUI

struct CameraShootingTools: View {
    @ObservedObject var controller: CameraControl
    @Binding var shutterDelay: Int
    let canUseCamera: Bool
    var vertical = false

    private let shutterDelays = [0, 2, 5, 10]

    private var cameraActionsAvailable: Bool {
        canUseCamera && !controller.isBusy && controller.countdownRemaining == nil
    }

    var body: some View {
        Group {
            if vertical {
                VStack(spacing: 6) { controls }
                    .labelStyle(.iconOnly)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { controls }
                    VStack(alignment: .leading, spacing: 6) { controls }
                }
            }
        }
        .buttonStyle(ShootingToolStyle())
    }

    @ViewBuilder
    private var controls: some View {
        Button("AF-ON", systemImage: "scope") {
            Task { await controller.autofocus() }
        }
        .disabled(!cameraActionsAvailable || !controller.canAutofocus)
        .accessibilityLabel("自动对焦 AF-ON")

        Menu {
            Picker("拍摄倒计时", selection: $shutterDelay) {
                ForEach(shutterDelays, id: \.self) { seconds in
                    Text(seconds == 0 ? "关闭" : "\(seconds) 秒").tag(seconds)
                }
            }
        } label: {
            Label(shutterDelay == 0 ? "定时" : "\(shutterDelay) 秒", systemImage: "timer")
        }
        .menuIndicator(.hidden)
        .disabled(!cameraActionsAvailable || !controller.canCapture)
        .accessibilityLabel("拍摄倒计时")
        .accessibilityValue(shutterDelay == 0 ? "关闭" : "\(shutterDelay) 秒")

        switch controller.liveViewState {
        case .starting, .waitingForFrame, .streaming:
            Button("结束取景", systemImage: "stop") {
                Task { await controller.stopLiveView() }
            }
        case .idle, .stopping, .failed:
            EmptyView()
        }
    }
}

struct CameraFinderPrompt: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var controller: CameraControl
    let canPrepare: Bool
    let onPrepare: () -> Void
    let onOpenConnection: () -> Void
    let onStart: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            switch controller.liveViewState {
            case .starting:
                ProgressView("正在开启实时取景")
            case .waitingForFrame:
                ProgressView("正在等待相机画面")
            case .stopping:
                ProgressView("正在结束取景")
            case .streaming:
                EmptyView()
            case let .failed(reason, requiresReconnect: true):
                message(reason)
                Button("重新连接相机", systemImage: "cable.connector", action: onOpenConnection)
                    .buttonStyle(FinderActionStyle())
            case let .failed(reason, requiresReconnect: false):
                message(reason)
                startButton("重试取景")
            case .idle:
                connectionContent
            }
        }
        .font(.subheadline)
        .multilineTextAlignment(.center)
        .padding(16)
    }

    @ViewBuilder
    private var connectionContent: some View {
        switch model.phase {
        case .idle, .disconnected, .failed:
            message("用 USB-C 连接相机后即可取景。")
            Button("连接相机", systemImage: "cable.connector", action: onOpenConnection)
                .buttonStyle(FinderActionStyle())
        case .searching:
            ProgressView("正在查找 USB 相机")
        case .connecting, .loading:
            ProgressView("相机准备中")
            if model.isCatalogSlow || model.errorMessage != nil {
                message("相机准备耗时较长。")
                Button("查看连接状态", systemImage: "cable.connector", action: onOpenConnection)
                    .buttonStyle(FinderActionStyle())
            }
        case .detected:
            prepareButton
        case .ready:
            if model.importProgress != nil {
                ProgressView("正在导入照片")
            } else {
                switch controller.phase {
                case .idle, .failed:
                    prepareButton
                case .loading:
                    ProgressView("正在读取相机状态")
                case .ready:
                    if controller.canLiveView {
                        startButton("开始取景")
                    } else {
                        message("当前相机连接不支持实时取景。")
                    }
                }
            }
        }
    }

    private var prepareButton: some View {
        Button("准备拍摄", systemImage: "camera", action: onPrepare)
            .buttonStyle(FinderActionStyle())
            .disabled(!canPrepare)
    }

    private func startButton(_ label: String) -> some View {
        Button(action: onStart) {
            Label(label, systemImage: "viewfinder")
        }
        .buttonStyle(FinderActionStyle())
        .disabled(model.phase != .ready || model.importProgress != nil || controller.isBusy)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct FinderActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 15)
            .frame(minHeight: 44)
            .background(.white.opacity(configuration.isPressed ? 0.18 : 0.1), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.19), lineWidth: 1) }
            .opacity(isEnabled ? 1 : 0.48)
    }
}

private struct ShootingToolStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 44)
            .background(.white.opacity(configuration.isPressed ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 12))
            .opacity(isEnabled ? 1 : 0.46)
    }
}
