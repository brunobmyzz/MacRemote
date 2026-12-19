import CoreFoundation
import Foundation

enum JSONValue: Codable, Hashable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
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
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    var anyValue: Any {
        switch self {
        case .object(let value):
            return value.mapValues(\.anyValue)
        case .array(let value):
            return value.map(\.anyValue)
        case .string(let value):
            return value
        case .number(let value):
            return value
        case .bool(let value):
            return value
        case .null:
            return NSNull()
        }
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self {
            return value
        }
        return nil
    }

    static func fromJSONObject(_ value: Any) -> JSONValue? {
        switch value {
        case let object as [String: Any]:
            var result = [String: JSONValue]()
            for (key, value) in object {
                guard let jsonValue = JSONValue.fromJSONObject(value) else {
                    return nil
                }
                result[key] = jsonValue
            }
            return .object(result)
        case let array as [Any]:
            var result = [JSONValue]()
            for value in array {
                guard let jsonValue = JSONValue.fromJSONObject(value) else {
                    return nil
                }
                result.append(jsonValue)
            }
            return .array(result)
        case let string as String:
            return .string(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            guard number.doubleValue.isFinite else { return nil }
            return .number(number.doubleValue)
        case _ as NSNull:
            return .null
        default:
            return nil
        }
    }
}

struct InvalidJSONObjectError: LocalizedError {
    var errorDescription: String? { "The JSON is not valid or is nested too deeply." }
}

extension JSONSerialization {
    /// Serializes like `data(withJSONObject:)`, but throws for an object that is
    /// not valid JSON. Foundation raises an Objective-C exception there, which
    /// Swift cannot catch and which ends the process. Client requests and tool
    /// output both reach serialization, and Foundation itself parses `-1e999`
    /// to an infinity it then refuses to write, so every write is checked.
    static func checkedData(withJSONObject object: Any, options: WritingOptions = []) throws -> Data {
        let isContainer = object is NSArray || object is NSDictionary
        guard isValidJSONObject(isContainer ? object : [object]) else {
            throw InvalidJSONObjectError()
        }
        return try data(withJSONObject: object, options: options)
    }

    /// Parses like `jsonObject(with:)`, for data from a server, an app, or a
    /// tool. Foundation parses and writes by recursion, and a background
    /// thread's stack runs out first, so a few kilobytes of brackets would
    /// end the process.
    static func checkedObject(with data: Data, options: ReadingOptions = []) throws -> Any {
        guard nestsWithinLimit(data) else { throw InvalidJSONObjectError() }
        return try jsonObject(with: data, options: options)
    }

    /// Writing JSON back with sorted keys overflows at about 140 levels, so
    /// don't raise this. A tool's schema may use 64 of them.
    private static let maximumNesting = 96

    private static func nestsWithinLimit(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var depth = 0
            var isInString = false, isEscaped = false
            for byte in bytes {
                // JSON is UTF-8 (RFC 8259), where this byte has no place.
                // Foundation also reads UTF-16, which this can't count.
                if byte == 0 { return false }
                if isInString {
                    if isEscaped {
                        isEscaped = false
                    } else if byte == UInt8(ascii: "\\") {
                        isEscaped = true
                    } else if byte == UInt8(ascii: "\"") {
                        isInString = false
                    }
                    continue
                }
                switch byte {
                case UInt8(ascii: "\""): isInString = true
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                default: break
                }
                if depth > maximumNesting { return false }
            }
            return true
        }
    }
}
