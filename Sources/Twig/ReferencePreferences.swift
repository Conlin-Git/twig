import Foundation

struct ReferencePreferences: Codable, Equatable {
    var pinned: [String] = []
    var hidden: Set<String> = []

    mutating func togglePin(_ name: String) {
        if pinned.contains(name) { pinned.removeAll { $0 == name } }
        else { pinned.append(name) }
    }

    static let changed = Notification.Name("Twig.referencePreferencesChanged")

    static func load(_ key: String, defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key), let state = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return state
    }

    func save(_ key: String, defaults: UserDefaults) {
        if self == Self() { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) }
        NotificationCenter.default.post(name: Self.changed, object: key)
    }
}
