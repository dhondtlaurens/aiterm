import Observation

/// Runs `changed` a turn after anything `read` read has changed, again and again for as long as it answers true. A turn
/// later, because a change is heard before the value is written.
@MainActor func follow(_ read: @escaping @MainActor () -> Void, changed: @escaping @MainActor () -> Bool) {
    withObservationTracking(read) {
        Task { @MainActor in if changed() { follow(read, changed: changed) } }
    }
}
