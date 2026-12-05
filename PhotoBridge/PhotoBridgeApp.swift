// xcode: set sdk=iOS

import SwiftUI

@main
struct PhotoBridgeApp: App {
    @StateObject private var model = BridgeModel()

    var body: some Scene {
        WindowGroup {
            BridgeRootView(model: model)
        }
    }
}
