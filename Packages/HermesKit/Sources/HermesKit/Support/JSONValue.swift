import Foundation
import Synchronization

/// Any JSON value, for payloads whose shape the server keeps open (tool args, extras).
public enum JSONValue: Hashable, Sendable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: any Decoder) throws {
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

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { object[key] } else { nil }
    }

    public var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    public var doubleValue: Double? {
        switch self {
        case .number(let value): value
        case .string(let value): Double(value)
        default: nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    /// The number (or numeric string) as an Int, cut toward zero like `Int(_:)`, or nil when it's
    /// not finite or doesn't fit. Gateway and model JSON can carry `1e300` or `"nan"`, on which
    /// `Int(_:)` stops the app (security scan F3, F14).
    public var truncatedIntValue: Int? {
        doubleValue.flatMap(Int.init(checking:))
    }

    /// A compact, human-readable rendering for previews.
    public var displayText: String {
        switch self {
        case .string(let value): value
        case .number(let value): value.rounded() == value && abs(value) < 1e15 ? String(Int64(value)) : String(value)
        case .bool(let value): value ? "true" : "false"
        case .null: "null"
        case .array, .object:
            (try? String(decoding: JSONEncoder.sortedCompact.encode(self), as: UTF8.self)) ?? ""
        }
    }

    /// Parses a JSON document held in a string, as tool-call `arguments` are.
    public static func parse(_ text: String) -> JSONValue? {
        parse(Data(text.utf8))
    }

    /// Parses JSON in one pass over Foundation's parser. `init(from:)` tries each type in turn and
    /// throws a `DecodingError` for every miss — a few per value — which every socket frame, tool
    /// result and graph paid for.
    public static func parse(_ data: Data) -> JSONValue? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return JSONValue(foundation: object)
    }

    /// `parse(_:)` for callers that throw: a `DecodingError` when the data isn't JSON.
    public static func decode(_ data: Data) throws -> JSONValue {
        guard let value = parse(data) else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "The data isn't valid JSON."))
        }
        return value
    }

    /// A value from `JSONSerialization`'s output. Booleans arrive as `NSNumber`s too; their
    /// CoreFoundation type tells them apart from numbers.
    init(foundation value: Any) {
        switch value {
        case let string as String:
            self = .string(string)
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let array as [Any]:
            self = .array(array.map(JSONValue.init(foundation:)))
        case let object as [String: Any]:
            self = .object(object.mapValues(JSONValue.init(foundation:)))
        default:
            self = .null
        }
    }
}

extension JSONEncoder {
    static let sortedCompact: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}

/// Lenient date parsing for the two encodings Hermes uses: epoch seconds and ISO 8601.
public enum HermesDate {
    public static func fromEpoch(_ seconds: Double?) -> Date? {
        guard let seconds, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Parses Python `isoformat()` output, which may carry microseconds and an offset.
    ///
    /// A chat list and its transcripts parse hundreds of these on open, and a formatter made per
    /// call cost about 0.3 ms each. The shape gateways send is read by arithmetic; anything else
    /// goes through the formatter reading it always had, so every text reads as it did before.
    /// Fractional seconds count to the millisecond.
    public static func fromISO(_ text: String?) -> Date? {
        guard let text else { return nil }
        if let date = text.utf8.withContiguousStorageIfAvailable(canonicalParse) ?? nil { return date }
        return formatterParse(text)
    }

    /// Reads the one shape gateways send, `2026-11-19T09:12:00[.123456][Z|+02:00]`, by arithmetic.
    /// Nil hands the text to `formatterParse`, which also decides what to refuse: any other shape,
    /// a date the calendar doesn't have, years before 1900 (where calendars disagree).
    private static func canonicalParse(_ bytes: UnsafeBufferPointer<UInt8>) -> Date? {
        guard bytes.count >= 19, bytes[4] == .minus, bytes[7] == .minus, bytes[10] == .letterT,
              bytes[13] == .colon, bytes[16] == .colon,
              let year = number(bytes, 0, 4), let month = number(bytes, 5, 2), let day = number(bytes, 8, 2),
              let hour = number(bytes, 11, 2), let minute = number(bytes, 14, 2), let second = number(bytes, 17, 2),
              year >= 1900, (1...12).contains(month), day >= 1, day <= daysIn(month, of: year),
              hour <= 23, minute <= 59, second <= 59 else { return nil }
        var index = 19
        var milliseconds = 0
        if index < bytes.count, bytes[index] == .dot {
            index += 1
            let digitsStart = index
            while index < bytes.count, bytes[index].isDigit {
                if index - digitsStart < 3 { milliseconds = milliseconds * 10 + Int(bytes[index] - .zero) }
                index += 1
            }
            let digits = index - digitsStart
            guard digits > 0 else { return nil }
            for _ in digits..<max(digits, 3) { milliseconds *= 10 }
        }
        // Nothing after the seconds is UTC (naive timestamps are UTC on the server), as is a lone Z.
        var offset = 0
        if index < bytes.count, !(bytes[index] == .letterZ && index + 1 == bytes.count) {
            guard bytes[index] == .plus || bytes[index] == .minus, index + 6 == bytes.count, bytes[index + 3] == .colon,
                  let hours = number(bytes, index + 1, 2), let minutes = number(bytes, index + 4, 2),
                  hours <= 14, minutes <= 59 else { return nil }
            offset = (hours * 60 + minutes) * 60 * (bytes[index] == .minus ? -1 : 1)
        }
        // Days since 1970 from a proleptic Gregorian date (Howard Hinnant's days_from_civil).
        let shifted = month <= 2 ? year - 1 : year
        let era = shifted / 400, yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
        let seconds = days * 86_400 + hour * 3_600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: Double(seconds) + Double(milliseconds) / 1000)
    }

    private static func number(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ count: Int) -> Int? {
        var value = 0
        for index in start..<start + count {
            guard bytes[index].isDigit else { return nil }
            value = value * 10 + Int(bytes[index] - .zero)
        }
        return value
    }

    private static func daysIn(_ month: Int, of year: Int) -> Int {
        switch month {
        case 2: year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// The general reading: fractions cut to milliseconds, `Z` added to a naive time. Format
    /// styles read offsets such as `+24:00` and `+05:3` differently, so this keeps the formatter.
    private static func formatterParse(_ text: String) -> Date? {
        var text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if let dot = text.firstIndex(of: "."), let timeStart = text.firstIndex(of: "T"), dot > timeStart {
            let digitsEnd = text[text.index(after: dot)...].firstIndex { !$0.isNumber } ?? text.endIndex
            let millis = String((text[text.index(after: dot)..<digitsEnd] + "000").prefix(3))
            text.replaceSubrange(dot..<digitsEnd, with: "." + millis)
        }
        let time = text.firstIndex(of: "T").map { text[$0...] }
        let hasOffset = time.map { $0.contains("+") || $0.dropFirst().contains("-") } ?? false
        if !text.contains("Z"), !hasOffset { text += "Z" }
        let fractional = text.contains(".")
        return formatters.withLock { (fractional ? $0.fractional : $0.whole).date(from: text) }
    }

    /// Made once, not per call; the lock keeps each on one thread at a time.
    private static let formatters = Mutex((whole: isoFormatter([.withInternetDateTime]),
                                           fractional: isoFormatter([.withInternetDateTime, .withFractionalSeconds])))

    private static func isoFormatter(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }
}

private extension UInt8 {
    static let dot = UInt8(ascii: "."), colon = UInt8(ascii: ":"), plus = UInt8(ascii: "+"), minus = UInt8(ascii: "-")
    static let zero = UInt8(ascii: "0"), letterT = UInt8(ascii: "T"), letterZ = UInt8(ascii: "Z")
    var isDigit: Bool { self >= .zero && self <= UInt8(ascii: "9") }
}

extension Int {
    /// `Int(value)` without the trap: nil for NaN, infinity and anything outside Int's range.
    public init?(checking value: Double) {
        guard value.isFinite, value >= -0x1p63, value < 0x1p63 else { return nil }
        self.init(value)
    }
}

extension Int {
    /// `Int(value)` held to Int's range (NaN reads as 0): for times and counts that are only shown,
    /// where a wild value from the gateway shouldn't stop the app.
    public init(saturating value: Double) {
        if value.isNaN {
            self = 0
        } else if value >= 0x1p63 {
            self = .max
        } else if value < -0x1p63 {
            self = .min
        } else {
            self.init(value)
        }
    }
}

extension Int64 {
    /// `Int64(value)` without the trap: nil for NaN, infinity and anything outside Int64's range.
    public init?(checking value: Double) {
        guard value.isFinite, value >= -0x1p63, value < 0x1p63 else { return nil }
        self.init(value)
    }
}
