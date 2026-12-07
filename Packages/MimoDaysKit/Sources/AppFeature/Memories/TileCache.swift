import Foundation
import Observation

/// A tile's details or picture by moment, each entry watched on its own: a tile redraws when its own picture comes,
/// not when any tile's does (B4: with a dictionary, every picture read while scrolling redrew the whole screen).
@MainActor
final class TileCache<Value> {
    @MainActor @Observable
    final class Entry {
        var value: Value?

        init(_ value: Value?) {
            self.value = value
        }
    }

    private var entries: [UUID: Entry] = [:]
    /// The moments with a value.
    private(set) var keys: Set<UUID> = []
    /// Setting a value the entry already has redraws nothing.
    private let isSame: (Value, Value) -> Bool

    init(isSame: @escaping (Value, Value) -> Bool) {
        self.isSame = isSame
    }

    subscript(id: UUID) -> Value? {
        get { entry(id).value }
        set {
            let entry = entry(id)
            if let old = entry.value, let newValue, isSame(old, newValue) { return }
            if entry.value == nil, newValue == nil { return }
            entry.value = newValue
            if newValue == nil { keys.remove(id) } else { keys.insert(id) }
        }
    }

    /// The old value, if there was one.
    @discardableResult
    func updateValue(_ value: Value, forKey id: UUID) -> Value? {
        let old = self[id]
        self[id] = value
        return old
    }

    /// Exactly these values: the rest are emptied.
    func replaceAll(with values: [UUID: Value]) {
        for id in keys where values[id] == nil { self[id] = nil }
        for (id, value) in values { self[id] = value }
    }

    /// A tile reading a moment not loaded yet watches the entry its value will come in.
    private func entry(_ id: UUID) -> Entry {
        if let entry = entries[id] { return entry }
        let entry = Entry(nil)
        entries[id] = entry
        return entry
    }
}
