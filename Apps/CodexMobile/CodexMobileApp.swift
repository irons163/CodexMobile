import SwiftUI

@main
struct CodexMobileApp: App {
    @State private var store = CodexCloudStore(role: .controller)

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CodexMobileSampleTask") {
                TaskDetailView.sampleHarness
            } else {
                mobileRoot
            }
            #else
            mobileRoot
            #endif
        }
    }

    private var mobileRoot: some View {
        MobileRootView(store: store)
            .task {
                await store.bootstrap()
            }
    }
}
