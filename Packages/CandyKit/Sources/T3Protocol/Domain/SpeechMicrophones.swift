import Foundation

/// The saved microphone order (6316 apps/web/src/speech/microphoneOrder.ts), the `voiceMicrophones` client setting:
/// `{kind: "default"}` for System default and `{kind: "device", deviceId, label}` for a named microphone. Dictation
/// records from the first entry that is connected now. Here a device id is the Core Audio device UID.
public enum SpeechMicrophones {
    public enum Entry: Equatable, Sendable {
        case systemDefault
        case device(id: String, label: String)

        /// `microphoneEntryKey`.
        public var key: String {
            switch self {
            case .systemDefault: "default"
            case .device(let id, _): "device:\(id)"
            }
        }

        public var json: JSONValue {
            switch self {
            case .systemDefault: .object(["kind": .string("default")])
            case .device(let id, let label): .object(["kind": .string("device"), "deviceId": .string(id), "label": .string(label)])
            }
        }

        init?(_ json: JSONValue) {
            switch json["kind"]?.stringValue {
            case "default": self = .systemDefault
            case "device":
                guard let id = json["deviceId"]?.stringValue else { return nil }
                self = .device(id: id, label: json["label"]?.stringValue ?? "")
            default: return nil
            }
        }
    }

    /// A connected input as the system reports it.
    public struct Device: Equatable, Sendable {
        public var id: String
        public var label: String
        public init(id: String, label: String) { self.id = id; self.label = label }
    }

    /// `microphoneOrder`: the saved order with exactly one System default; an empty order starts from the legacy
    /// `voiceMicrophone` choice.
    public static func order(_ client: ClientSettings) -> [Entry] {
        let saved = client["voiceMicrophones"].arrayValue?.compactMap(Entry.init) ?? []
        if saved.isEmpty {
            let legacy = client["voiceMicrophone"].stringValue ?? ""
            return legacy.isEmpty ? [.systemDefault] : [.device(id: legacy, label: ""), .systemDefault]
        }
        var keys = Set<String>()
        let order = saved.filter { keys.insert($0.key).inserted }
        return keys.contains("default") ? order : order + [.systemDefault]
    }

    public static func patch(_ order: [Entry]) -> [String: JSONValue] { ["voiceMicrophones": .array(order.map(\.json))] }

    /// `rememberMicrophones`: devices seen for the first time go right below System default; known ones get fresh labels.
    public static func remember(_ order: [Entry], devices: [Device]) -> [Entry] {
        var next = order
        var insertAt = (next.firstIndex(of: .systemDefault) ?? -1) + 1
        for device in devices where !device.label.isEmpty {
            let entry = Entry.device(id: device.id, label: device.label)
            if let index = next.firstIndex(where: { $0.key == entry.key }) {
                next[index] = entry
            } else {
                next.insert(entry, at: insertAt)
                insertAt += 1
            }
        }
        return next
    }

    /// `preferredMicrophone`: the first entry connected now. System default always is.
    public static func preferred(_ order: [Entry], devices: [Device]) -> Entry {
        order.first { entry in
            if case .device(let id, _) = entry { return devices.contains { $0.id == id } }
            return true
        } ?? .systemDefault
    }

    /// `moveMicrophone`.
    public static func move(_ order: [Entry], key: String, steps: Int) -> [Entry] {
        guard let from = order.firstIndex(where: { $0.key == key }) else { return order }
        let to = max(0, min(order.count - 1, from + steps))
        guard from != to else { return order }
        var next = order
        next.insert(next.remove(at: from), at: to)
        return next
    }

    /// `forgetMicrophone`: System default stays.
    public static func forget(_ order: [Entry], key: String) -> [Entry] {
        key == "default" ? order : order.filter { $0.key != key }
    }
}
