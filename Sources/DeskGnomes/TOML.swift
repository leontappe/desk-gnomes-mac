import Foundation

/// A parsed TOML value. Covers the subset desk-gnomes packs use: tables, dotted keys,
/// strings, integers, floats, booleans, (multi-line) arrays and inline tables.
indirect enum TOMLValue {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([TOMLValue])
    case table([String: TOMLValue])

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var array: [TOMLValue]? { if case .array(let a) = self { return a }; return nil }
    var table: [String: TOMLValue]? { if case .table(let t) = self { return t }; return nil }
    var int: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return d.isFinite ? Int(exactly: d.rounded()) : nil
        default: return nil
        }
    }
    var double: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d.isFinite ? d : nil
        default: return nil
        }
    }
    subscript(key: String) -> TOMLValue? { table?[key] }
}

struct TOMLError: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
}

struct TOMLParser {
    private let s: [Unicode.Scalar]
    private var i = 0
    private var line = 1

    private init(_ text: String) { s = Array(text.unicodeScalars) }

    static func parse(_ text: String) throws -> [String: TOMLValue] {
        var p = TOMLParser(text)
        return try p.document()
    }

    static func parse(file: URL) throws -> [String: TOMLValue] {
        do {
            return try parse(String(contentsOf: file, encoding: .utf8))
        } catch let e as TOMLError {
            throw TOMLError(description: "\(file.path): \(e.description)")
        }
    }

    /// Holds [[name]] tables while parsing; no bare key can start with a space.
    private static let arrayPrefix = " array "

    private var peek: Unicode.Scalar? { i < s.count ? s[i] : nil }

    private func fail(_ m: String) -> TOMLError { TOMLError(description: "line \(line): \(m)") }

    private mutating func skipSpace(newlines: Bool) {
        while let c = peek {
            if c == " " || c == "\t" || c == "\r" {
                i += 1
            } else if c == "\n" && newlines {
                i += 1
                line += 1
            } else if c == "#" {
                while let d = peek, d != "\n" { i += 1 }
            } else {
                break
            }
        }
    }

    private mutating func document() throws -> [String: TOMLValue] {
        var root: [String: TOMLValue] = [:]
        var current: [String] = []
        var arrayTables: [String: Int] = [:]
        while true {
            skipSpace(newlines: true)
            guard let c = peek else {
                // Turn the collected [[name]] tables into arrays, in file order.
                for (name, n) in arrayTables {
                    let items = root[Self.arrayPrefix + name]?.table ?? [:]
                    root[Self.arrayPrefix + name] = nil
                    guard root[name] == nil else { throw TOMLError(description: "\(name) is both [[\(name)]] and a key or table") }
                    root[name] = .array((0..<n).compactMap { items[String($0)] })
                }
                break
            }
            if c == "[" {
                i += 1
                let isArray = peek == "["
                if isArray { i += 1 }
                current = try keyPath()
                skipSpace(newlines: false)
                guard peek == "]" else { throw fail("expected ]") }
                i += 1
                if isArray {
                    // [[name]]: one more table in the array `name`; its keys go to "name.<index>".
                    guard peek == "]" else { throw fail("expected ]]") }
                    i += 1
                    guard current.count == 1 else { throw fail("[[a.b]] is not supported") }
                    let n = arrayTables[current[0], default: 0]
                    arrayTables[current[0]] = n + 1
                    current = [Self.arrayPrefix + current[0], String(n)]
                }
                try Self.ensureTable(&root, current)
            } else {
                let path = try keyPath()
                skipSpace(newlines: false)
                guard peek == "=" else { throw fail("expected =") }
                i += 1
                skipSpace(newlines: false)
                let v = try value()
                try Self.insert(&root, current + path, v)
            }
            skipSpace(newlines: false)
            if let c = peek, c != "\n" { throw fail("unexpected '\(c)'") }
        }
        return root
    }

    private mutating func keyPath() throws -> [String] {
        var parts: [String] = []
        while true {
            skipSpace(newlines: false)
            parts.append(try key())
            skipSpace(newlines: false)
            if peek == "." { i += 1 } else { return parts }
        }
    }

    private mutating func key() throws -> String {
        if peek == "\"" { return try basicString() }
        if peek == "'" { return try literalString() }
        var k = String.UnicodeScalarView()
        while let c = peek, CharacterSet.alphanumerics.contains(c) || c == "_" || c == "-" {
            k.append(c)
            i += 1
        }
        if k.isEmpty { throw fail("expected key") }
        return String(k)
    }

    private mutating func basicString() throws -> String {
        i += 1
        var out = String.UnicodeScalarView()
        while let c = peek {
            i += 1
            switch c {
            case "\"":
                return String(out)
            case "\\":
                guard let e = peek else { throw fail("unterminated string") }
                i += 1
                switch e {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "u", "U":
                    let n = e == "u" ? 4 : 8
                    guard i + n <= s.count,
                          let v = UInt32(String(String.UnicodeScalarView(s[i..<i + n])), radix: 16),
                          let u = Unicode.Scalar(v)
                    else { throw fail("bad unicode escape") }
                    out.append(u)
                    i += n
                default:
                    throw fail("bad escape \\\(e)")
                }
            case "\n":
                throw fail("newline in string")
            default:
                out.append(c)
            }
        }
        throw fail("unterminated string")
    }

    private mutating func literalString() throws -> String {
        i += 1
        var out = String.UnicodeScalarView()
        while let c = peek {
            i += 1
            if c == "'" { return String(out) }
            if c == "\n" { throw fail("newline in string") }
            out.append(c)
        }
        throw fail("unterminated string")
    }

    private mutating func value() throws -> TOMLValue {
        guard let c = peek else { throw fail("expected value") }
        switch c {
        case "\"":
            return .string(try basicString())
        case "'":
            return .string(try literalString())
        case "[":
            i += 1
            var arr: [TOMLValue] = []
            while true {
                skipSpace(newlines: true)
                if peek == "]" { i += 1; return .array(arr) }
                arr.append(try value())
                skipSpace(newlines: true)
                if peek == "," {
                    i += 1
                } else if peek == "]" {
                    i += 1
                    return .array(arr)
                } else {
                    throw fail("expected , or ]")
                }
            }
        case "{":
            i += 1
            var t: [String: TOMLValue] = [:]
            skipSpace(newlines: false)
            if peek == "}" { i += 1; return .table(t) }
            while true {
                let path = try keyPath()
                skipSpace(newlines: false)
                guard peek == "=" else { throw fail("expected =") }
                i += 1
                skipSpace(newlines: false)
                let v = try value()
                try Self.insert(&t, path, v)
                skipSpace(newlines: false)
                if peek == "," {
                    i += 1
                    skipSpace(newlines: false)
                } else if peek == "}" {
                    i += 1
                    return .table(t)
                } else {
                    throw fail("expected , or }")
                }
            }
        default:
            var tok = String.UnicodeScalarView()
            while let d = peek, CharacterSet.alphanumerics.contains(d) || "+-._".unicodeScalars.contains(d) {
                tok.append(d)
                i += 1
            }
            let t = String(tok)
            if t == "true" { return .bool(true) }
            if t == "false" { return .bool(false) }
            let clean = t.replacingOccurrences(of: "_", with: "")
            if let n = Int(clean) { return .int(n) }
            if let d = Double(clean) { return .double(d) }
            throw fail("bad value '\(t)'")
        }
    }

    private static func insert(_ t: inout [String: TOMLValue], _ path: [String], _ v: TOMLValue) throws {
        if path.count == 1 {
            t[path[0]] = v
            return
        }
        if let existing = t[path[0]], existing.table == nil {
            throw TOMLError(description: "key \(path[0]) is not a table")
        }
        var sub = t[path[0]]?.table ?? [:]
        try insert(&sub, Array(path.dropFirst()), v)
        t[path[0]] = .table(sub)
    }

    private static func ensureTable(_ t: inout [String: TOMLValue], _ path: [String]) throws {
        guard let first = path.first else { return }
        if let existing = t[first], existing.table == nil {
            throw TOMLError(description: "key \(first) is not a table")
        }
        var sub = t[first]?.table ?? [:]
        try ensureTable(&sub, Array(path.dropFirst()))
        t[first] = .table(sub)
    }
}
