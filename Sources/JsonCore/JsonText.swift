import Darwin

/// Turns raw JSON text from the buffer into plain text for copying and export.
public enum JsonText {
    /// Decodes the escapes in the content of a string literal (quotes already removed):
    /// `\"`, `\\`, `\n`, `\uXXXX` (with surrogate pairs) and friends.
    public static func unescape(_ p: UnsafePointer<UInt8>, _ n: Int) -> String {
        guard n > 0 else { return "" }
        guard memchr(p, Int32(UInt8(ascii: "\\")), n) != nil else {
            return String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
        }
        var out = [UInt8]()
        out.reserveCapacity(n)
        var i = 0

        func hex4(_ at: Int) -> UInt32? {
            guard at + 4 <= n else { return nil }
            var value: UInt32 = 0
            for k in 0..<4 {
                let c = p[at + k]
                let digit: UInt8
                switch c {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = c - UInt8(ascii: "0")
                case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = c - UInt8(ascii: "a") + 10
                case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = c - UInt8(ascii: "A") + 10
                default: return nil
                }
                value = value << 4 | UInt32(digit)
            }
            return value
        }

        while i < n {
            let c = p[i]
            guard c == UInt8(ascii: "\\"), i + 1 < n else {
                out.append(c)
                i += 1
                continue
            }
            let e = p[i + 1]
            i += 2
            switch e {
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "u"):
                guard var unit = hex4(i) else {
                    out.append(contentsOf: [UInt8(ascii: "\\"), e])
                    continue
                }
                i += 4
                if (0xD800...0xDBFF).contains(unit), i + 6 <= n, p[i] == UInt8(ascii: "\\"),
                   p[i + 1] == UInt8(ascii: "u"), let low = hex4(i + 2), (0xDC00...0xDFFF).contains(low) {
                    unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                    i += 6
                }
                let scalar = Unicode.Scalar(unit) ?? "\u{FFFD}"
                out.append(contentsOf: Array(String(Character(scalar)).utf8))
            default:
                // `\"`, `\\`, `\/`, `\'` and unknown escapes: keep the escaped character.
                out.append(e)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The text of a string literal starting at `p[0]` (its opening quote), unescaped.
    /// Tolerates a missing closing quote (truncated input).
    public static func stringContent(_ p: UnsafePointer<UInt8>, _ n: Int) -> String {
        guard n > 0 else { return "" }
        let q = p[0]
        guard q == UInt8(ascii: "\"") || q == UInt8(ascii: "'") else { return unescape(p, n) }
        var end = n
        if n >= 2 && p[n - 1] == q && !isEscaped(p, n - 1) { end = n - 1 }
        return unescape(p + 1, end - 1)
    }

    /// True when the byte at `index` is preceded by an odd number of backslashes.
    private static func isEscaped(_ p: UnsafePointer<UInt8>, _ index: Int) -> Bool {
        var count = 0
        var k = index - 1
        while k > 0 && p[k] == UInt8(ascii: "\\") {
            count += 1
            k -= 1
        }
        return count % 2 == 1
    }

    /// Removes whitespace outside strings, so nested JSON fits on one line.
    /// Stops after about `limit` output bytes and reports whether it was cut.
    public static func minify(_ p: UnsafePointer<UInt8>, _ n: Int, limit: Int = .max) -> (text: String, truncated: Bool) {
        var out = [UInt8]()
        out.reserveCapacity(min(n, limit))
        var quote: UInt8 = 0
        var i = 0
        while i < n && out.count < limit {
            let c = p[i]
            if quote != 0 {
                out.append(c)
                if c == UInt8(ascii: "\\"), i + 1 < n {
                    out.append(p[i + 1])
                    i += 2
                    continue
                }
                if c == quote { quote = 0 }
            } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                quote = c
                out.append(c)
            } else if c > 0x20 {
                out.append(c)
            }
            i += 1
        }
        // Do not end in the middle of a multi-byte character.
        var truncated = false
        if i < n {
            truncated = true
            while let last = out.last, last & 0xC0 == 0x80 { out.removeLast() }
            if let last = out.last, last >= 0xC0 { out.removeLast() }
        }
        return (String(decoding: out, as: UTF8.self), truncated)
    }
}

extension JsonDocument {
    /// What "Copy Value" puts on the pasteboard: strings without their quotes and
    /// with escapes decoded, everything else as written in the file.
    public func plainValueText(_ r: NodeRecord) -> String {
        guard r.kind == .string else { return valueText(r) }
        let offset = max(0, min(Int(r.valueOff), buffer.count))
        let length = max(0, min(Int(r.valueLen), buffer.count - offset))
        return JsonText.stringContent(buffer.bytes + offset, length)
    }

    /// The key with escapes decoded.
    public func plainKeyText(_ r: NodeRecord) -> String {
        guard r.hasName else { return "" }
        let offset = max(0, min(Int(r.nameOff), buffer.count))
        let length = max(0, min(Int(r.nameLen), buffer.count - offset))
        return JsonText.unescape(buffer.bytes + offset, length)
    }
}
