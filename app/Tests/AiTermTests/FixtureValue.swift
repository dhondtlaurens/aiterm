/// Mutable input shared by a test and the main-actor callbacks it installs.
/// A callback always reads the latest value, even across a suspension.
@MainActor final class FixtureValue<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}
