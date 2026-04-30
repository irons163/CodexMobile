import SwiftUI

@main
struct CodexMacCompanionApp: App {
    @State private var store = CodexCloudStore(role: .macCompanion)

    var body: some Scene {
        WindowGroup {
            CompanionRootView(store: store)
                .frame(minWidth: 760, minHeight: 520)
                .task {
                    await store.bootstrap()
                }
        }
    }
}
