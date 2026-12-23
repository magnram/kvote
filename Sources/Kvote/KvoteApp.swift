// Kvote: one menu bar overview of when AI subscription quotas reset.
// The numbers come from the `codexbar` CLI, which uses the logins the tools already have on this Mac.

import SwiftUI

@main
struct KvoteApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            ContentView(store: store)
        } label: {
            let h = store.headline
            if h.isEmpty {
                Image(systemName: "gauge.with.dots.needle.33percent")
            } else {
                Text("⏳ " + h)
            }
        }
        .menuBarExtraStyle(.window)
    }
}
