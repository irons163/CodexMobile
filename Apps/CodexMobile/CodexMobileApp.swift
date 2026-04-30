import SwiftUI

@main
struct CodexMobileApp: App {
    @State private var store = CodexCloudStore(role: .controller)

    var body: some Scene {
        WindowGroup {
            MobileRootView(store: store)
                .task {
                    await store.bootstrap()
                }
        }
    }
}
