// A place for your own additions, kept outside this repository.
// `KVOTE_EXTRAS=<folder> ./build.sh` compiles the folder's Sources into the app. They must define
// `final class LocalExtras: KvoteExtras` with an `init()`.

import SwiftUI

@MainActor
protocol KvoteExtras: AnyObject {
    func willRefresh(_ store: Store, manual: Bool)
    func didRefresh(_ store: Store)
    /// The user added or removed a saved reset, or Kvote saw that one was used.
    func resetsChanged(_ store: Store)
    /// Keeps the account out of the menu bar and the notifications.
    func mutes(_ account: AccountConfig) -> Bool
    /// Shown above the accounts.
    func listHeader(_ store: Store) -> AnyView?
    /// Shown under the list of saved resets.
    func resetsFooter(_ store: Store) -> AnyView?
}

extension KvoteExtras {
    func willRefresh(_ store: Store, manual: Bool) {}
    func didRefresh(_ store: Store) {}
    func resetsChanged(_ store: Store) {}
    func mutes(_ account: AccountConfig) -> Bool { false }
    func listHeader(_ store: Store) -> AnyView? { nil }
    func resetsFooter(_ store: Store) -> AnyView? { nil }
}

@MainActor
func makeExtras() -> KvoteExtras? {
    #if KVOTE_EXTRAS
    return LocalExtras()
    #else
    return nil
    #endif
}
