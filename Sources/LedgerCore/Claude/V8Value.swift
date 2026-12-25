import Foundation

/// Chromium stores IndexedDB values in the V8 serialization format, sometimes wrapped in Snappy.
/// The decoded types match JSONSerialization (NSDictionary, NSArray, NSNumber, String), so both share the parsing code.
enum V8Value {
    static func decode(_ file: Data) throws -> Any {
        var b = [UInt8](file)
        if b.count > 3, b[0] == 0xff, b[1] == 0x11, b[2] == 0x02 { b = try unsnappy(b, from: 3) }
        var p = 0
        if b.count > 2, b[0] == 0xff { p = 2; if b[p] == 0xfe { p += 13 } }          // Blink header
        if p + 1 < b.count, b[p] == 0xff { p += 2 }                                    // V8 header
        var r = Reader(b: b, p: p)
        return try r.value()
    }

    static func unsnappy(_ b: [UInt8], from: Int) throws -> [UInt8] {
        var p = from, n = 0, shift = 0
        while true { guard p < b.count, shift < 35 else { throw LedgerError("bad snappy header") }; let c = Int(b[p]); p += 1; n |= (c & 127) << shift; if c & 128 == 0 { break }; shift += 7 }
        guard n < 1 << 30 else { throw LedgerError("bad snappy length") }
        var o = [UInt8](); o.reserveCapacity(n)
        while p < b.count {
            let t = Int(b[p]); p += 1
            var len: Int, off: Int
            switch t & 3 {
            case 0:
                len = t >> 2
                if len >= 60 { let k = len - 59; guard p + k <= b.count else { throw LedgerError("truncated snappy data") }; len = 0; for i in 0..<k { len |= Int(b[p + i]) << (8 * i) }; p += k }
                len += 1
                guard p + len <= b.count else { throw LedgerError("truncated snappy data") }
                o.append(contentsOf: b[p..<p + len]); p += len
                continue
            case 1: guard p < b.count else { throw LedgerError("truncated snappy data") }; len = ((t >> 2) & 7) + 4; off = ((t >> 5) << 8) | Int(b[p]); p += 1
            case 2: guard p + 1 < b.count else { throw LedgerError("truncated snappy data") }; len = (t >> 2) + 1; off = Int(b[p]) | Int(b[p + 1]) << 8; p += 2
            default: guard p + 3 < b.count else { throw LedgerError("truncated snappy data") }; len = (t >> 2) + 1; off = Int(b[p]) | Int(b[p + 1]) << 8 | Int(b[p + 2]) << 16 | Int(b[p + 3]) << 24; p += 4
            }
            guard off > 0, off <= o.count else { throw LedgerError("snappy offset out of range") }
            let s = o.count - off
            for i in 0..<len { o.append(o[s + i]) }
        }
        guard o.count == n else { throw LedgerError("snappy length mismatch") }
        return o
    }

    private struct Reader {
        let b: [UInt8]
        var p: Int
        var refs: [Any] = []
        init(b: [UInt8], p: Int) { self.b = b; self.p = p }

        mutating func byte() throws -> UInt8 { guard p < b.count else { throw LedgerError("truncated V8 data") }; p += 1; return b[p - 1] }
        mutating func varint() throws -> Int { var v = 0, s = 0; while true { let c = Int(try byte()); if s < 63 { v |= (c & 127) << s }; if c & 128 == 0 { return v }; s += 7 } }
        mutating func take(_ n: Int) throws -> ArraySlice<UInt8> { guard n >= 0, p + n <= b.count else { throw LedgerError("truncated V8 data") }; p += n; return b[p - n..<p] }
        mutating func double() throws -> Double { var v: UInt64 = 0; for (i, x) in try take(8).enumerated() { v |= UInt64(x) << (8 * UInt64(i)) }; return Double(bitPattern: v) }
        mutating func tag() throws -> UInt8 { while true { let t = try byte(); if t == 0 { continue }; if t == 63 { _ = try varint(); continue }; return t } }
        func peek() -> UInt8? { var q = p; while q < b.count, b[q] == 0 { q += 1 }; return q < b.count ? b[q] : nil }

        mutating func props(into d: NSMutableDictionary, end: UInt8) throws {
            while true {
                guard let t = peek() else { throw LedgerError("truncated V8 data") }
                if t == end { _ = try tag(); return }
                let k = try value(), v = try value()
                d["\(k)"] = v
            }
        }

        mutating func value() throws -> Any {
            let t = try tag()
            switch Character(UnicodeScalar(t)) {
            case "_", "0", "-": return NSNull()
            case "T": return true
            case "F": return false
            case "I": let v = try varint(); return (v >> 1) ^ -(v & 1)
            case "U": return try varint()
            case "N": return try double()
            case "\"": let n = try varint(); return String(String.UnicodeScalarView(try take(n).map { UnicodeScalar($0) }))
            case "c": let n = try varint(); let s = Array(try take(n)); return String(decoding: stride(from: 0, to: s.count - 1, by: 2).map { UInt16(s[$0]) | UInt16(s[$0 + 1]) << 8 }, as: UTF16.self)
            case "S": let n = try varint(); return String(decoding: try take(n), as: UTF8.self)
            case "^": let i = try varint(); guard i < refs.count else { throw LedgerError("V8 reference out of range") }; return refs[i]
            case "o": let d = NSMutableDictionary(); refs.append(d); try props(into: d, end: 0x7b); _ = try varint(); return d
            case "A":
                let n = try varint(); let a = NSMutableArray(); refs.append(a)
                for _ in 0..<n { a.add(try value()) }
                try props(into: NSMutableDictionary(), end: 0x24); _ = try varint(); _ = try varint(); return a
            case "a":
                _ = try varint(); let a = NSMutableArray(); refs.append(a); let d = NSMutableDictionary()
                try props(into: d, end: 0x40); _ = try varint(); _ = try varint()
                for k in d.allKeys.compactMap({ Int("\($0)") }).sorted() { a.add(d["\(k)"]!) }
                return a
            case "D": let v = try double(); refs.append(v); return v
            case "y": refs.append(true); return true
            case "x": refs.append(false); return false
            case "n": let v = try double(); refs.append(v); return v
            case "s": let i = refs.count; refs.append(NSNull()); let v = try value(); refs[i] = v; return v
            case "Z": let bits = try varint(); _ = try take(bits >> 1); return 0
            case ";": let d = NSMutableDictionary(); refs.append(d); try props(into: d, end: 0x3a); _ = try varint(); return d
            case "'":
                let a = NSMutableArray(); refs.append(a)
                while let q = peek(), q != 0x2c { a.add(try value()) }
                _ = try tag(); _ = try varint(); return a
            case "B": let n = try varint(); _ = try take(n); refs.append(NSNull()); if peek() == 0x56 { _ = try tag(); for _ in 0..<4 { _ = try varint() }; refs.append(NSNull()) }; return NSNull()
            default: throw LedgerError("unknown V8 tag 0x\(String(t, radix: 16))")
            }
        }
    }
}
