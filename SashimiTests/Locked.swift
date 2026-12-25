import Foundation

/// A stub's value that a test sets while requests read and change it on other
/// threads. Unlocked, clearing a list as a request is added to it can crash
/// the test process.
@propertyWrapper
final class Locked<Value> {
    private let lock = NSLock()
    private var value: Value

    init(wrappedValue: Value) { value = wrappedValue }

    var wrappedValue: Value {
        get { lock.withLock { value } }
        _modify {
            lock.lock()
            defer { lock.unlock() }
            yield &value
        }
    }
}
