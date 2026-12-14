import Foundation

// A board calculator's formulas (`docs/chat.md` §3): the same small language Hermes Desktop reads,
// ported from its formula engine so an output reads the same number in both. Numbers, input names,
// + - * / ^, comparisons and a fixed set of helpers; nothing else runs. An error or a number that
// isn't finite reads as no value, shown as a dash.
public enum GenuiFormula {
    static let maxLength = 300
    static let maxDepth = 30
    static let maxYears = 100.0

    static let helpers: [String: ClosedRange<Int>] = [
        "min": 1...10, "max": 1...10, "round": 1...2, "abs": 1...1, "if": 3...3, "emi": 3...3, "sip": 3...3,
        "pct": 2...2, "prepay_years": 4...4, "prepay_interest": 4...4, "balance": 4...4,
        "principal_paid": 4...4, "interest_paid": 4...4, "sip_value": 3...3,
    ]

    public static func isHelper(_ name: String) -> Bool { helpers[name] != nil }

    indirect enum Node: Sendable, Equatable {
        case number(Double)
        case name(String)
        case negate(Node)
        case binary(String, Node, Node)
        case call(String, [Node])
    }

    struct Failure: Error {}

    /// The formula's value for these inputs, or nil when it can't be read or worked out.
    public static func evaluate(_ formula: String, values: [String: Double]) -> Double? {
        guard let tree = try? parse(formula) else { return nil }
        var budget = 100_000
        guard let value = try? valueOf(tree, values, &budget), value.isFinite else { return nil }
        return value
    }

    static func tokenize(_ text: String) throws -> [String] {
        guard text.count <= maxLength else { throw Failure() }
        var tokens: [String] = []
        let chars = Array(text.unicodeScalars)
        var at = 0
        func isDigit(_ c: Unicode.Scalar) -> Bool { ("0"..."9").contains(c) }
        func isNameStart(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("A"..."Z").contains(c) || c == "_" }
        while at < chars.count {
            let c = chars[at]
            if c.properties.isWhitespace { at += 1; continue }
            let start = at
            if isDigit(c) || (c == "." && at + 1 < chars.count && isDigit(chars[at + 1])) {
                while at < chars.count, isDigit(chars[at]) { at += 1 }
                if at < chars.count, chars[at] == "." {
                    at += 1
                    while at < chars.count, isDigit(chars[at]) { at += 1 }
                }
                if at < chars.count, chars[at] == "e" || chars[at] == "E" {
                    var look = at + 1
                    if look < chars.count, chars[look] == "+" || chars[look] == "-" { look += 1 }
                    if look < chars.count, isDigit(chars[look]) {
                        at = look
                        while at < chars.count, isDigit(chars[at]) { at += 1 }
                    }
                }
            } else if isNameStart(c) {
                while at < chars.count, isNameStart(chars[at]) || isDigit(chars[at]) { at += 1 }
            } else if at + 1 < chars.count, ["<=", ">=", "==", "!="].contains(String(c) + String(chars[at + 1])) {
                at += 2
            } else if "-+*/^(),<>".unicodeScalars.contains(c) {
                at += 1
            } else {
                throw Failure()
            }
            var token = ""
            token.unicodeScalars.append(contentsOf: chars[start..<at])
            tokens.append(token)
        }
        return tokens
    }

    static func parse(_ text: String) throws -> Node {
        let tokens = try tokenize(text)
        var at = 0
        var depth = 0
        func peek() -> String? { at < tokens.count ? tokens[at] : nil }
        @discardableResult func take(_ want: String? = nil) throws -> String {
            guard at < tokens.count else { throw Failure() }
            let token = tokens[at]
            if let want, token != want { throw Failure() }
            at += 1
            return token
        }
        func comparison() throws -> Node {
            let left = try sum()
            if let op = peek(), ["<", "<=", ">", ">=", "==", "!="].contains(op) {
                try take()
                return .binary(op, left, try sum())
            }
            return left
        }
        func sum() throws -> Node {
            var left = try product()
            while let op = peek(), op == "+" || op == "-" {
                try take()
                left = .binary(op, left, try product())
            }
            return left
        }
        func product() throws -> Node {
            var left = try unary()
            while let op = peek(), op == "*" || op == "/" {
                try take()
                left = .binary(op, left, try unary())
            }
            return left
        }
        func unary() throws -> Node {
            depth += 1
            guard depth <= maxDepth else { throw Failure() }
            defer { depth -= 1 }
            if peek() == "-" { try take(); return .negate(try unary()) }
            if peek() == "+" { try take(); return try unary() }
            return try power()
        }
        func power() throws -> Node {
            let base = try primary()
            if peek() == "^" { try take(); return .binary("^", base, try unary()) }
            return base
        }
        func primary() throws -> Node {
            let token = try take()
            guard let first = token.unicodeScalars.first else { throw Failure() }
            if ("0"..."9").contains(first) || first == "." {
                guard let value = Double(token) else { throw Failure() }
                return .number(value)
            }
            if token == "(" {
                let inside = try comparison()
                try take(")")
                return inside
            }
            guard ("a"..."z").contains(first) || ("A"..."Z").contains(first) || first == "_" else { throw Failure() }
            guard peek() == "(" else { return .name(token) }
            guard let counts = helpers[token] else { throw Failure() }
            try take("(")
            var args = [try comparison()]
            while peek() == "," { try take(); args.append(try comparison()) }
            try take(")")
            guard counts.contains(args.count) else { throw Failure() }
            return .call(token, args)
        }
        let tree = try comparison()
        guard at == tokens.count else { throw Failure() }
        return tree
    }

    static func valueOf(_ node: Node, _ values: [String: Double], _ budget: inout Int) throws -> Double {
        budget -= 1
        guard budget >= 0 else { throw Failure() }
        switch node {
        case .number(let value): return value
        case .name(let name):
            guard let value = values[name] else { throw Failure() }
            return value
        case .negate(let arg): return -(try valueOf(arg, values, &budget))
        case .binary(let op, let left, let right):
            return try binary(op, try valueOf(left, values, &budget), try valueOf(right, values, &budget))
        case .call(let fn, let args):
            if fn == "if" {
                return try valueOf(args[0], values, &budget) != 0
                    ? valueOf(args[1], values, &budget) : valueOf(args[2], values, &budget)
            }
            var numbers: [Double] = []
            for arg in args { numbers.append(try valueOf(arg, values, &budget)) }
            return try helper(fn, numbers, &budget)
        }
    }

    static func binary(_ op: String, _ a: Double, _ b: Double) throws -> Double {
        switch op {
        case "+": a + b
        case "-": a - b
        case "*": a * b
        case "/": try divide(a, b)
        case "^": pow(a, b)
        case "<": a < b ? 1 : 0
        case "<=": a <= b ? 1 : 0
        case ">": a > b ? 1 : 0
        case ">=": a >= b ? 1 : 0
        case "==": a == b ? 1 : 0
        case "!=": a != b ? 1 : 0
        default: throw Failure()
        }
    }

    static func divide(_ a: Double, _ b: Double) throws -> Double {
        guard b != 0 else { throw Failure() }
        return a / b
    }

    static func helper(_ fn: String, _ args: [Double], _ budget: inout Int) throws -> Double {
        switch fn {
        case "min": return args.min() ?? 0
        case "max": return args.max() ?? 0
        case "abs": return abs(args[0])
        case "round":
            // JavaScript's Math.round: halves round up, toward +∞.
            let scale = pow(10, (args.count > 1 ? args[1] : 0).rounded())
            return (args[0] * scale + 0.5).rounded(.down) / scale
        case "pct": return try divide(args[0], args[1]) * 100
        case "emi": return try emi(args[0], args[1], args[2])
        case "sip", "sip_value": return sip(args[0], args[1], args[2])
        case "prepay_years": return try prepay(args[0], args[1], args[2], args[3], &budget).months / 12
        case "prepay_interest": return try prepay(args[0], args[1], args[2], args[3], &budget).interest
        case "balance": return try balance(args[0], args[1], args[2], args[3])
        case "principal_paid": return try args[0] - balance(args[0], args[1], args[2], args[3])
        case "interest_paid":
            let paid = min(max(args[3] * 12, 0), args[2] * 12)
            return try emi(args[0], args[1], args[2]) * paid - (args[0] - balance(args[0], args[1], args[2], args[3]))
        default: throw Failure()
        }
    }

    static func termMonths(_ years: Double) throws -> Double {
        guard years <= maxYears else { throw Failure() }
        return years * 12
    }

    static func emi(_ principal: Double, _ ratePct: Double, _ years: Double) throws -> Double {
        let months = try termMonths(years)
        guard months > 0 else { throw Failure() }
        let r = ratePct / 12 / 100
        if r == 0 { return principal / months }
        let growth = pow(1 + r, months)
        return principal * r * growth / (growth - 1)
    }

    static func sip(_ monthly: Double, _ ratePct: Double, _ years: Double) -> Double {
        let months = years * 12
        let i = ratePct / 12 / 100
        if i == 0 { return monthly * months }
        return monthly * (pow(1 + i, months) - 1) / i * (1 + i)
    }

    static func balance(_ principal: Double, _ ratePct: Double, _ years: Double, _ afterYears: Double) throws -> Double {
        let months = try termMonths(years)
        guard months > 0 else { throw Failure() }
        let paid = afterYears * 12
        if paid <= 0 { return principal }
        if paid >= months { return 0 }
        let r = ratePct / 12 / 100
        if r == 0 { return principal * (1 - paid / months) }
        let growth = pow(1 + r, paid)
        let monthly = try emi(principal, ratePct, years)
        return max(0, principal * growth - monthly * (growth - 1) / r)
    }

    static func prepay(
        _ principal: Double, _ ratePct: Double, _ years: Double, _ yearlyExtra: Double, _ budget: inout Int
    ) throws -> (months: Double, interest: Double) {
        guard yearlyExtra >= 0 else { throw Failure() }
        let monthly = try emi(principal, ratePct, years)
        let r = ratePct / 12 / 100
        let lastMonth = try termMonths(years).rounded(.up)
        var owed = principal
        var interest = 0.0
        var months = 0.0
        while owed > 0.005, months < lastMonth {
            budget -= 1
            guard budget >= 0 else { throw Failure() }
            months += 1
            let thisMonth = owed * r
            interest += thisMonth
            owed = max(0, owed + thisMonth - monthly)
            if months.truncatingRemainder(dividingBy: 12) == 0 { owed = max(0, owed - yearlyExtra) }
        }
        return (months, interest)
    }
}

/// Numbers as a board shows them, the way Hermes Desktop writes them: money units put the sign
/// first, "%" follows directly, other units follow after a space.
public enum GenuiNumber {
    public static func format(_ value: Double, digits: Int? = nil, locale: Locale = .current) -> String {
        let magnitude = abs(value)
        let digits = digits ?? (magnitude >= 1000 ? 0 : magnitude >= 100 ? 1 : 2)
        return value.formatted(.number.locale(locale).precision(.fractionLength(0...digits)))
    }

    public static func withUnit(_ value: Double, unit: String?, locale: Locale = .current) -> String {
        if let money = amount(value, unit: unit, locale: locale) { return money }
        let number = format(value, locale: locale)
        guard let unit, !unit.isEmpty else { return number }
        if unit == "%" { return number + "%" }
        if value == 1, unit.count >= 4, unit.hasSuffix("s"), unit.allSatisfy({ $0.isASCII && $0.isLetter }) {
            return number + " " + unit.dropLast()
        }
        return number + " " + unit
    }

    static func amount(_ value: Double, unit: String?, locale: Locale) -> String? {
        guard let unit, let symbol = unit.first, "$₹€£¥".contains(symbol) else { return nil }
        let rest = String(unit.dropFirst())
        let usual = ["", "Cr", "K", "M", "B"].contains(rest)
        let words = !usual && (1...12).contains(rest.count)
            && rest.trimmingCharacters(in: .whitespaces).first?.isLetter == true
            && rest.allSatisfy { $0.isLetter || $0 == " " || $0 == "." }
        guard usual || words else { return nil }
        let magnitude = abs(value)
        let digits = magnitude >= 1000 ? 0 : usual ? (rest.isEmpty ? 2 : 1) : magnitude >= 100 ? 1 : 2
        let number = format(magnitude, digits: digits, locale: symbol == "₹" ? Locale(identifier: "en_IN") : locale)
        let scale = usual ? (rest == "Cr" ? " Cr" : rest) : rest
        return (value < 0 ? "-" : "") + String(symbol) + number + scale
    }

    /// "▲ 12.0%", "▼ 0.9 pt", or nothing when there's no change to show.
    public static func change(_ change: Double?, points: Bool) -> String? {
        guard let change, change.isFinite else { return nil }
        let text = String(format: "%.1f", abs(change)) + (points ? " pt" : "%")
        return change > 0 ? "▲ " + text : change < 0 ? "▼ " + text : text
    }
}
