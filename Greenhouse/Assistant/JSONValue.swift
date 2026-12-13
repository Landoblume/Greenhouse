import Foundation

/// Any JSON value. The chat keeps the model's replies in this form so they go
/// back to the Worker exactly as they came (thinking blocks and all), and tool
/// inputs are read from it.
enum JSONValue: Equatable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            // Before Double, so a whole number goes back out without a ".0".
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    // MARK: Reading

    subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// Whole numbers only; 7.0 counts, 7.5 doesn't.
    var int: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value) where value.rounded() == value && abs(value) < 1e15: return Int(value)
        default: return nil
        }
    }

    var double: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }

    var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var array: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var object: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByFloatLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .int(value) }
    init(floatLiteral value: Double) { self = .double(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

// MARK: - Tool input

/// A tool call the assistant can't carry out as asked: a missing or bad
/// field, or a ref that isn't in the snapshot. Goes back to the model as an
/// error tool result, so it can fix the call; it never crashes the chat.
struct ToolInputError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Typed reads of a tool's `input` that throw `ToolInputError` with a message
/// the model can act on.
extension JSONValue {
    func requiredString(_ key: String) throws -> String {
        guard let value = self[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            throw ToolInputError("\(key) must be a non-empty string.")
        }
        return value
    }

    func optionalString(_ key: String) -> String? {
        let value = self[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    func requiredInt(_ key: String, in range: ClosedRange<Int>) throws -> Int {
        guard let value = self[key]?.int, range.contains(value) else {
            throw ToolInputError("\(key) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
        }
        return value
    }

    func requiredNumber(_ key: String, min: Double = 0) throws -> Double {
        guard let value = self[key]?.double, value.isFinite, value >= min else {
            throw ToolInputError("\(key) must be a number of at least \(min.formatted()).")
        }
        return value
    }

    func requiredBool(_ key: String) throws -> Bool {
        guard let value = self[key]?.bool else { throw ToolInputError("\(key) must be true or false.") }
        return value
    }

    /// A list of strings; `allowEmpty` false means at least one.
    func requiredStringArray(_ key: String, allowEmpty: Bool = false) throws -> [String] {
        guard let items = self[key]?.array else { throw ToolInputError("\(key) must be a list of strings.") }
        let strings = items.compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard strings.count == items.count, !strings.contains(where: \.isEmpty) else {
            throw ToolInputError("\(key) must be a list of non-empty strings.")
        }
        guard allowEmpty || !strings.isEmpty else { throw ToolInputError("\(key) must not be empty.") }
        return strings
    }

    /// `day`, `week` or `month` (the assistant can't make one-time tasks).
    func requiredUnit(_ key: String = "unit") throws -> IntervalUnit {
        guard let raw = self[key]?.string, let unit = IntervalUnit(rawValue: raw), unit != .once else {
            throw ToolInputError("\(key) must be day, week or month.")
        }
        return unit
    }
}
