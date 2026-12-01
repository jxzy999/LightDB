import TableProSyncTransport

extension SyncPushRegistrar {
    // Folder synchronization uses file coordination and refreshes on activation.
    static let live = SyncPushRegistrar(register: {}, unregister: {})
}
