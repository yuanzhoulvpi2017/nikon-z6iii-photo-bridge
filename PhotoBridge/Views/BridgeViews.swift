import Combine
import SwiftUI
import UIKit

struct BridgeRootView: View {
    let model: BridgeModel
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("control.presentation") private var controlPresentation: CameraControlPresentation = .cards
    @State private var tab: BridgeTab = .control
    @State private var presentedSheet: BridgeSheet?

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                Group {
                    switch controlPresentation {
                    case .cards:
                        CameraControlView(
                            model: model,
                            controller: model.control,
                            onShowConnection: showConnection,
                            onShowGallery: showGallery,
                            onShowImported: showImported
                        )
                    case .arc:
                        CameraArcControlView(
                            model: model,
                            controller: model.control,
                            onShowConnection: showConnection,
                            onShowGallery: showGallery,
                            onShowImported: showImported
                        )
                    }
                }
                .toolbarBackground(ControlPalette.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .toolbarColorScheme(.dark, for: .tabBar)
            }
            .tabItem { Label("控制", systemImage: "camera.aperture") }
            .tag(BridgeTab.control)

            NavigationStack {
                CameraGalleryView(
                    model: model,
                    onShowConnection: showConnection,
                    onShowImportResults: showImported
                )
                .navigationTitle("图库")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: showImported) {
                            Label("已导入", systemImage: "tray.and.arrow.down")
                        }
                    }
                }
            }
            .tabItem { Label("图库", systemImage: "photo.on.rectangle") }
            .tag(BridgeTab.gallery)

            NavigationStack {
                settings
                    .navigationTitle("设置")
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
            .tag(BridgeTab.settings)
        }
        .tint(tab == .control ? ControlPalette.accent : BridgePalette.accent)
        .preferredColorScheme(tab == .control ? .dark : nil)
        .sheet(item: $presentedSheet, content: sheetContent)
        .task { model.start() }
        .onChange(of: tab, initial: true) { _, _ in updateGalleryActivity() }
        .onChange(of: presentedSheet) { _, _ in updateGalleryActivity() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            updateGalleryActivity()
            model.locationSync.setSceneActive(phase == .active)
            if phase == .active && presentedSheet == .imported {
                model.refreshImportedFiles()
            }
        }
        #if DEBUG
        .task { await runRequestedCatalogDiagnostics() }
        .task { await observeRequestedLocationDiagnostics() }
        #endif
    }

    private var settings: some View {
        List {
            Section {
                Picker("控制界面", selection: $controlPresentation) {
                    Text("UI1 · 卡片").tag(CameraControlPresentation.cards)
                    Text("UI2 · 弧形取景").tag(CameraControlPresentation.arc)
                }

                Button(action: showConnection) {
                    Label("相机连接", systemImage: "cable.connector")
                }

                NavigationLink {
                    CameraLocationSettingsView(sync: model.locationSync, camera: model.camera)
                } label: {
                    Label("拍摄位置同步", systemImage: "location")
                }
            }

            Section {
                Button(action: showImported) {
                    Label("已导入", systemImage: "tray.and.arrow.down")
                }

                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    Button {
                        openURL(settingsURL)
                    } label: {
                        Label("系统照片权限", systemImage: "photo")
                    }
                }
            } footer: {
                Text("导入时添加到系统照片，原文件保存在影桥。")
            }
        }
        .listStyle(.insetGrouped)
    }

    private func sheetContent(_ sheet: BridgeSheet) -> some View {
        NavigationStack {
            Group {
                switch sheet {
                case .connection:
                    CameraConnectionView(model: model, onBrowsePhotos: showGallery)
                case .imported:
                    ImportedLibraryView(model: model)
                }
            }
            .navigationTitle(sheet == .connection ? "相机连接" : "已导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { presentedSheet = nil }
                }
            }
        }
        .tint(BridgePalette.accent)
    }

    private func showConnection() {
        presentedSheet = .connection
    }

    private func showGallery() {
        presentedSheet = nil
        tab = .gallery
    }

    private func showImported() {
        model.refreshImportedFiles()
        presentedSheet = .imported
    }

    private func updateGalleryActivity() {
        model.setGalleryActive(tab == .gallery && presentedSheet == nil && scenePhase == .active)
    }

    #if DEBUG
    private func runRequestedCatalogDiagnostics() async {
        guard ProcessInfo.processInfo.environment["PHOTO_BRIDGE_LOG_CATALOG"] == "1" else { return }
        tab = .control
        for await phase in model.camera.$phase.values {
            if phase == .detected { model.camera.openSession() }
            guard phase == .ready else { continue }
            await model.control.refresh()
            let control = model.control
            let readable = control.settings.filter { $0.value != "—" }.map(\.title)
            let writable = control.settings.filter(\.canWrite).map(\.title)
            let result = "PhotoBridge control: state=\(control.phase), cards=\(control.storage.count), readable=\(readable), writable=\(writable), shutter=\(control.canCapture), autofocus=\(control.canAutofocus), liveView=\(control.canLiveView), error=\(control.errorMessage ?? "none")\n"
            FileHandle.standardError.write(Data(result.utf8))
            if ProcessInfo.processInfo.environment["PHOTO_BRIDGE_LOG_LOCATION"] == "1" {
                tab = .settings
                return
            }
            tab = .gallery
            for await photos in model.camera.$photos.values {
                guard let first = photos.first else { continue }
                let thumbnail = await model.thumbnail(for: first)
                FileHandle.standardError.write(Data("PhotoBridge thumbnail loaded: \(thumbnail != nil)\n".utf8))
                break
            }
            return
        }
    }

    private func observeRequestedLocationDiagnostics() async {
        guard ProcessInfo.processInfo.environment["PHOTO_BRIDGE_LOG_LOCATION"] == "1" else { return }
        let locations = model.locationSync
        for await (link, status) in locations.$linkState.combineLatest(locations.$status).values {
            let result = "PhotoBridge location: bluetooth=\(link), location=\(status), usb=\(model.phase)\n"
            FileHandle.standardError.write(Data(result.utf8))
        }
    }
    #endif
}

private enum BridgeTab {
    case control
    case gallery
    case settings
}

private enum CameraControlPresentation: String, Hashable {
    case cards
    case arc
}

private enum BridgeSheet: String, Identifiable {
    case connection
    case imported

    var id: Self { self }
}

enum BridgePalette {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.67, blue: 0.43, alpha: 1)
            : UIColor(red: 0.64, green: 0.27, blue: 0.10, alpha: 1)
    })
    static let alert = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .systemOrange
            : UIColor(red: 0.59, green: 0.31, blue: 0.02, alpha: 1)
    })
    static let success = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .systemGreen
            : UIColor(red: 0.08, green: 0.43, blue: 0.23, alpha: 1)
    })
    static let page = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
}
