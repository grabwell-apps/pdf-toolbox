import Foundation

/// Saved settings of a tool under a name (T-A15.25): save the current settings, apply one, rename, duplicate or
/// delete. Each tool keeps its own list; values are the tool's settings as JSON.
public final class PresetStore {
    static let key = "tools.presets"
    let defaults: UserDefaults
    /// tool id → preset name → settings
    private var all: [String: [String: Data]] = [:]

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        if let d = defaults.data(forKey: Self.key), let a = try? JSONDecoder().decode([String: [String: Data]].self, from: d) { all = a }
    }

    public func names(_ tool: String) -> [String] { (all[tool] ?? [:]).keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    public func save<T: Encodable>(_ value: T, name: String, tool: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let d = try? JSONEncoder().encode(value) else { return }
        all[tool, default: [:]][n] = d
        store()
    }

    public func load<T: Decodable>(_ type: T.Type, name: String, tool: String) -> T? {
        all[tool]?[name].flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    public func remove(_ name: String, tool: String) { all[tool]?[name] = nil; store() }

    public func rename(_ name: String, to new: String, tool: String) {
        let n = new.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let d = all[tool]?[name] else { return }
        all[tool]?[name] = nil
        all[tool]?[n] = d
        store()
    }

    /// A copy named "<name> copy", "<name> copy 2"…
    @discardableResult
    public func duplicate(_ name: String, tool: String) -> String? {
        guard let d = all[tool]?[name] else { return nil }
        var n = "\(name) copy", k = 2
        while all[tool]?[n] != nil { n = "\(name) copy \(k)"; k += 1 }
        all[tool]?[n] = d
        store()
        return n
    }

    private func store() { if let d = try? JSONEncoder().encode(all) { defaults.set(d, forKey: Self.key) } }
}
