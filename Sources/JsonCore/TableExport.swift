import Foundation

/// Turns a JSON value into rows and columns for a spreadsheet.
///
/// Rows: the items of an array, the lines of an NDJSON stream, or a single row for an
/// object. Columns: the keys of the row objects, in order of first appearance. A row
/// that is not an object goes into a column named `value`.
///
/// Works directly on the buffer with the scanner, so it can run on a background queue.
public struct TableExport: @unchecked Sendable {
    public enum Layout: Int, Sendable {
        /// One column per top-level key; nested objects and arrays stay as JSON text.
        case asIs
        /// Nested objects are expanded into their own columns, e.g. `customer.city`.
        case flattenObjects
    }

    public enum Source: Sendable {
        /// The whole document. A single top-level array or object is unwrapped.
        case document
        /// One value inside the document (an array, object or scalar).
        case value(NodeRecord)
    }

    public enum Cell: Equatable, Sendable {
        case string(String)
        case number(String)
        case bool(Bool)
    }

    public struct Summary: Sendable {
        public var rows = 0
        public var columns = 0
        /// Rows left out because Excel stops at 1,048,576 rows.
        public var droppedRows = 0
        /// Columns left out because Excel stops at 16,384 columns.
        public var droppedColumns = 0
        /// Cells cut to Excel's 32,767-character limit.
        public var truncatedCells = 0
    }

    public static let maxRows = 1_048_576 - 1 // minus the header row
    public static let maxColumns = 16_384
    public static let maxCellLength = 32_767

    public let scanner: JsonScanner
    public let source: Source
    public let layout: Layout

    public init(document: JsonDocument, source: Source, layout: Layout) {
        self.scanner = document.scanner
        self.source = source
        self.layout = layout
    }

    private var bytes: UnsafePointer<UInt8> { scanner.buffer.bytes }

    // MARK: Rows

    /// The records that become rows.
    public func rowRecords(cancel: CancelToken? = nil) throws -> ContiguousArray<NodeRecord> {
        switch source {
        case .document:
            let top = try scanner.scanChildren(mode: .stream, start: 0, end: scanner.count, cancel: cancel)
            if top.count == 1 { return try rows(of: top[0], cancel: cancel) }
            return top
        case .value(let r):
            return try rows(of: r, cancel: cancel)
        }
    }

    private func rows(of r: NodeRecord, cancel: CancelToken?) throws -> ContiguousArray<NodeRecord> {
        guard r.kind == .array else { return [r] }
        return try scanner.scanChildren(mode: .array, start: Int(r.valueOff), end: r.valueEnd, cancel: cancel)
    }

    /// Calls `body` with each column name and value of one row.
    public func forEachField(of row: NodeRecord, _ body: (String, NodeRecord) -> Void) {
        guard row.kind == .object else { return body("value", row) }
        visitChildren(of: row, prefix: "", body)
    }

    private func visitChildren(of object: NodeRecord, prefix: String, _ body: (String, NodeRecord) -> Void) {
        guard object.hasChildren,
              let children = try? scanner.scanChildren(mode: .object, start: Int(object.valueOff), end: object.valueEnd)
        else { return }
        for child in children {
            let key = prefix + keyName(child)
            if layout == .flattenObjects && child.kind == .object && child.hasChildren {
                visitChildren(of: child, prefix: key + ".", body)
            } else {
                body(key, child)
            }
        }
    }

    private func keyName(_ r: NodeRecord) -> String {
        guard r.hasName else { return "" }
        return JsonText.unescape(bytes + Int(r.nameOff), Int(r.nameLen))
    }

    // MARK: Cells

    /// The spreadsheet cell for a value, or nil for null and empty values.
    public func cell(for r: NodeRecord) -> (cell: Cell, truncated: Bool)? {
        let p = bytes + Int(r.valueOff)
        let n = max(0, min(Int(r.valueLen), scanner.count - Int(r.valueOff)))
        switch r.kind {
        case .null:
            return nil
        case .bool:
            return (.bool(p[0] == UInt8(ascii: "t")), false)
        case .number:
            let text = String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
            return Self.isExcelNumber(text) ? (.number(text), false) : Self.text(text)
        case .string:
            return Self.text(JsonText.stringContent(p, n))
        case .object, .array:
            let (text, cut) = JsonText.minify(p, n, limit: Self.maxCellLength * 4)
            let result = Self.text(text)
            return (result.cell, result.truncated || cut)
        case .invalid:
            guard n > 0 else { return nil }
            return Self.text(String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self))
        }
    }

    private static func text(_ s: String) -> (cell: Cell, truncated: Bool) {
        guard s.utf16.count > maxCellLength else { return (.string(s), false) }
        var cut = String.UTF16View.Index(utf16Offset: maxCellLength, in: s)
        cut = s.rangeOfComposedCharacterSequence(at: cut).lowerBound
        return (.string(String(s[..<cut])), true)
    }

    /// Plain JSON numbers that Excel keeps exactly. Longer ones (IDs, big integers)
    /// are exported as text so no digits are lost.
    static func isExcelNumber(_ s: String) -> Bool {
        var digits = 0
        var leading = true
        var seenDot = false
        var seenExponent = false
        let bytes = Array(s.utf8)
        guard !bytes.isEmpty else { return false }
        var i = bytes[0] == UInt8(ascii: "-") ? 1 : 0
        guard i < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[i]) else { return false }
        // No leading zeros like "007": that is an identifier, not a number.
        if bytes[i] == UInt8(ascii: "0"), i + 1 < bytes.count,
           (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[i + 1]) { return false }
        while i < bytes.count {
            let c = bytes[i]
            switch c {
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                if !seenExponent {
                    if c != UInt8(ascii: "0") { leading = false }
                    if !leading { digits += 1 }
                }
            case UInt8(ascii: "."):
                if seenDot || seenExponent { return false }
                seenDot = true
            case UInt8(ascii: "e"), UInt8(ascii: "E"):
                if seenExponent { return false }
                seenExponent = true
                if i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "+") || bytes[i + 1] == UInt8(ascii: "-") { i += 1 }
            default:
                return false
            }
            i += 1
        }
        guard digits <= 15, let value = Double(s), value.isFinite else { return false }
        return true
    }

    // MARK: Export

    /// Writes the table to an .xlsx file. Progress goes from 0 to 1.
    @discardableResult
    public func writeXlsx(
        to url: URL,
        sheetName: String,
        cancel: CancelToken? = nil,
        progress: ((Double) -> Void)? = nil
    ) throws -> Summary {
        var summary = Summary()
        var throttle = Throttle()
        func report(_ value: Double) {
            if let progress, throttle.due() { progress(value) }
        }

        var rows = try rowRecords(cancel: cancel)
        if rows.count > Self.maxRows {
            summary.droppedRows = rows.count - Self.maxRows
            rows.removeLast(rows.count - Self.maxRows)
        }

        // Pass 1: column names in order of first appearance, and widths from the first rows.
        var columns: [String] = []
        var widths: [Int] = []
        var columnIndex: [String: Int] = [:]
        for (k, row) in rows.enumerated() {
            if k & 0x3FF == 0 {
                if cancel?.isCancelled == true { throw CancelledError() }
                report(0.3 * Double(k) / Double(max(rows.count, 1)))
            }
            let sample = k < 200
            forEachField(of: row) { name, value in
                let column: Int
                if let existing = columnIndex[name] {
                    column = existing
                } else {
                    column = columns.count
                    columnIndex[name] = column
                    columns.append(name)
                    widths.append(name.count + 3)
                }
                if sample, let (cell, _) = cell(for: value) {
                    let length: Int
                    switch cell {
                    case .string(let text): length = min(text.count, 80)
                    case .number(let text): length = text.count
                    case .bool: length = 5
                    }
                    widths[column] = max(widths[column], length + 1)
                }
            }
        }
        if columns.count > Self.maxColumns {
            summary.droppedColumns = columns.count - Self.maxColumns
            columns.removeLast(columns.count - Self.maxColumns)
            widths.removeLast(widths.count - Self.maxColumns)
        }
        summary.columns = columns.count

        // Pass 2: the sheet.
        let writer = try XlsxWriter(url: url, sheetName: sheetName, columns: columns, widths: widths)
        do {
            var cells: [(Int, Cell)] = []
            for (k, row) in rows.enumerated() {
                if k & 0x3FF == 0 {
                    if cancel?.isCancelled == true { throw CancelledError() }
                    report(0.3 + 0.7 * Double(k) / Double(max(rows.count, 1)))
                }
                cells.removeAll(keepingCapacity: true)
                var seen = Set<Int>()
                forEachField(of: row) { name, value in
                    guard let column = columnIndex[name], column < Self.maxColumns,
                          let (cell, truncated) = cell(for: value) else { return }
                    if truncated { summary.truncatedCells += 1 }
                    if seen.insert(column).inserted {
                        cells.append((column, cell))
                    } else if let at = cells.firstIndex(where: { $0.0 == column }) {
                        cells[at].1 = cell // duplicate key: the last one wins
                    }
                }
                cells.sort { $0.0 < $1.0 }
                try writer.addRow(cells)
                summary.rows += 1
            }
            try writer.finish()
        } catch {
            writer.abandon()
            throw error
        }
        progress?(1)
        return summary
    }
}
