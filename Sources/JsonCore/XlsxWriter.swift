import Compression
import Foundation

public enum ExportError: Error, LocalizedError {
    case cannotCreate(path: String, errno: Int32)
    case writeFailed(errno: Int32)
    case tooLarge
    case compressionFailed

    public var errorDescription: String? {
        switch self {
        case .cannotCreate(let path, let code):
            return "Cannot create file: \(path) (\(String(cString: strerror(code))))"
        case .writeFailed(let code):
            return "Write error: \(String(cString: strerror(code)))"
        case .tooLarge:
            return "The table is too large for an Excel file (over 4 GB of sheet data)."
        case .compressionFailed:
            return "Could not compress the Excel file."
        }
    }
}

/// Streams a single-sheet .xlsx workbook to disk: a bold, frozen header row with a
/// filter, then one `addRow` call per row. Memory use does not grow with the row count.
final class XlsxWriter {
    private let zip: ZipWriter
    private let sheetName: String
    private let columnCount: Int
    private var rowNumber = 1
    private var line: [UInt8] = []
    private var finished = false

    /// `widths`: wanted column widths in characters (clamped to 8…60).
    init(url: URL, sheetName: String, columns: [String], widths: [Int] = []) throws {
        zip = try ZipWriter(path: url.path)
        self.sheetName = Self.sanitizedSheetName(sheetName)
        columnCount = columns.count

        try zip.addFile("[Content_Types].xml", Self.contentTypes)
        try zip.beginEntry("xl/worksheets/sheet1.xml")
        var head = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
            + #"<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">"#
        if !columns.isEmpty {
            head += #"<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>"#
            head += "<cols>"
            for (k, name) in columns.enumerated() {
                let width = min(60, max(8, k < widths.count ? widths[k] : name.count + 3))
                head += #"<col min="\#(k + 1)" max="\#(k + 1)" width="\#(width)" customWidth="1"/>"#
            }
            head += "</cols>"
        }
        head += "<sheetData>"
        try zip.write(Array(head.utf8))
        if !columns.isEmpty {
            try writeRow(columns.enumerated().map { ($0.offset, .string($0.element)) }, style: 1)
        }
    }

    func addRow(_ cells: [(Int, TableExport.Cell)]) throws {
        try writeRow(cells, style: 0)
    }

    private func writeRow(_ cells: [(Int, TableExport.Cell)], style: Int) throws {
        let r = rowNumber
        rowNumber += 1
        guard !cells.isEmpty else { return }
        line.removeAll(keepingCapacity: true)
        append(#"<row r="\#(r)">"#)
        let styleAttribute = style == 0 ? "" : #" s="\#(style)""#
        for (column, cell) in cells {
            let ref = Self.columnName(column) + String(r)
            switch cell {
            case .string(let text):
                let space = text.first?.isWhitespace == true || text.last?.isWhitespace == true ? #" xml:space="preserve""# : ""
                append(#"<c r="\#(ref)" t="inlineStr"\#(styleAttribute)><is><t\#(space)>"#)
                appendEscaped(text)
                append("</t></is></c>")
            case .number(let text):
                append(#"<c r="\#(ref)"\#(styleAttribute)><v>\#(text)</v></c>"#)
            case .bool(let value):
                append(#"<c r="\#(ref)" t="b"\#(styleAttribute)><v>\#(value ? 1 : 0)</v></c>"#)
            }
        }
        append("</row>")
        try zip.write(line)
    }

    func finish() throws {
        guard !finished else { return }
        finished = true
        let lastRow = rowNumber - 1
        var tail = "</sheetData>"
        var definedNames = ""
        if columnCount > 0 {
            let range = "$A$1:$\(Self.columnName(columnCount - 1))$\(max(lastRow, 1))"
            tail += #"<autoFilter ref="\#(range.replacingOccurrences(of: "$", with: ""))"/>"#
            let quotedName = "'" + sheetName.replacingOccurrences(of: "'", with: "''") + "'"
            definedNames = #"<definedNames><definedName name="_xlnm._FilterDatabase" localSheetId="0" hidden="1">"#
                + Self.escaped(quotedName + "!" + range) + "</definedName></definedNames>"
        }
        tail += "</worksheet>"
        try zip.write(Array(tail.utf8))
        try zip.endEntry()

        let workbook = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
            + #"<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">"#
            + #"<sheets><sheet name="\#(Self.escaped(sheetName))" sheetId="1" r:id="rId1"/></sheets>"#
            + definedNames + "</workbook>"
        try zip.addFile("xl/workbook.xml", workbook)
        try zip.addFile("xl/_rels/workbook.xml.rels", Self.workbookRels)
        try zip.addFile("xl/styles.xml", Self.styles)
        try zip.addFile("_rels/.rels", Self.rootRels)
        try zip.close()
    }

    /// Stops writing; the caller deletes the partial file.
    func abandon() {
        finished = true
        zip.abandon()
    }

    // MARK: Text

    private func append(_ s: String) {
        line.append(contentsOf: s.utf8)
    }

    /// XML-escapes `text` and drops characters XML 1.0 does not allow.
    private func appendEscaped(_ text: String) {
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": append("&amp;")
            case "<": append("&lt;")
            case ">": append("&gt;")
            case "\"": append("&quot;")
            case "\t", "\n", "\r": line.append(contentsOf: String(scalar).utf8)
            default:
                let v = scalar.value
                if v < 0x20 || v == 0xFFFE || v == 0xFFFF { continue }
                line.append(contentsOf: String(scalar).utf8)
            }
        }
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 0 → A, 25 → Z, 26 → AA.
    static func columnName(_ index: Int) -> String {
        var n = index + 1
        var letters: [Character] = []
        while n > 0 {
            let r = (n - 1) % 26
            letters.append(Character(Unicode.Scalar(UInt8(65 + r))))
            n = (n - 1) / 26
        }
        return String(letters.reversed())
    }

    /// Excel sheet names: at most 31 characters, none of `[]:*?/\`, not empty.
    static func sanitizedSheetName(_ name: String) -> String {
        let cleaned = String(name.map { "[]:*?/\\".contains($0) ? "_" : $0 })
            .trimmingCharacters(in: CharacterSet(charactersIn: "' ").union(.whitespacesAndNewlines))
        let short = String(cleaned.prefix(31))
        return short.isEmpty ? "Sheet1" : short
    }

    // MARK: Fixed parts

    private static let contentTypes = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
        + #"<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">"#
        + #"<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>"#
        + #"<Default Extension="xml" ContentType="application/xml"/>"#
        + #"<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>"#
        + #"<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>"#
        + #"<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>"#
        + "</Types>"

    private static let rootRels = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
        + #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"#
        + #"<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>"#
        + "</Relationships>"

    private static let workbookRels = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
        + #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"#
        + #"<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>"#
        + #"<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>"#
        + "</Relationships>"

    private static let styles = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
        + #"<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">"#
        + #"<fonts count="2"><font><sz val="11"/><name val="Calibri"/><family val="2"/></font>"#
        + #"<font><b/><sz val="11"/><name val="Calibri"/><family val="2"/></font></fonts>"#
        + #"<fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>"#
        + #"<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"#
        + #"<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>"#
        + #"<cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>"#
        + #"<xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs>"#
        + #"<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>"#
        + "</styleSheet>"
}

// MARK: - Zip

/// Minimal streaming ZIP writer: deflated entries with data descriptors, no ZIP64.
final class ZipWriter {
    private struct Entry {
        var name: [UInt8]
        var offset: UInt32
        var crc: UInt32
        var compressed: UInt32
        var size: UInt32
    }

    private let file: UnsafeMutablePointer<FILE>
    private var offset: UInt64 = 0
    private var entries: [Entry] = []
    private var closed = false
    private let time: UInt16
    private let date: UInt16

    // Current entry.
    private var current: Entry?
    private var crc = CRC32()
    private var size: UInt64 = 0
    private var compressedSize: UInt64 = 0
    private var pending: [UInt8] = []
    private var stream: UnsafeMutablePointer<compression_stream>?
    private let outCapacity = 256 << 10
    private let outBuffer: UnsafeMutablePointer<UInt8>

    init(path: String) throws {
        guard let file = fopen(path, "wb") else { throw ExportError.cannotCreate(path: path, errno: errno) }
        self.file = file
        outBuffer = .allocate(capacity: outCapacity)
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let hour: Int = parts.hour ?? 0, minute: Int = parts.minute ?? 0, second: Int = parts.second ?? 0
        let year: Int = max(0, (parts.year ?? 1980) - 1980), month: Int = parts.month ?? 1, day: Int = parts.day ?? 1
        let packedTime: Int = (hour << 11) | (minute << 5) | (second / 2)
        let packedDate: Int = (year << 9) | (month << 5) | day
        time = UInt16(truncatingIfNeeded: packedTime)
        date = UInt16(truncatingIfNeeded: packedDate)
    }

    deinit {
        if !closed { fclose(file) }
        if let stream {
            compression_stream_destroy(stream)
            stream.deallocate()
        }
        outBuffer.deallocate()
    }

    func addFile(_ name: String, _ text: String) throws {
        try beginEntry(name)
        try write(Array(text.utf8))
        try endEntry()
    }

    func beginEntry(_ name: String) throws {
        precondition(current == nil, "finish the previous entry first")
        guard offset <= UInt64(UInt32.max) else { throw ExportError.tooLarge }
        let nameBytes = Array(name.utf8)
        current = Entry(name: nameBytes, offset: UInt32(offset), crc: 0, compressed: 0, size: 0)
        crc = CRC32()
        size = 0
        compressedSize = 0

        var header = [UInt8]()
        header.le32(0x0403_4B50)
        header.le16(20)          // version needed
        header.le16(0x0808)      // data descriptor + UTF-8 names
        header.le16(8)           // deflate
        header.le16(time)
        header.le16(date)
        header.le32(0)           // crc, sizes: in the data descriptor
        header.le32(0)
        header.le32(0)
        header.le16(UInt16(nameBytes.count))
        header.le16(0)
        header.append(contentsOf: nameBytes)
        try raw(header)

        let s = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        guard compression_stream_init(s, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            s.deallocate()
            throw ExportError.compressionFailed
        }
        stream = s
    }

    /// Buffered: data is compressed in pieces of about 1 MB.
    func write(_ bytes: [UInt8]) throws {
        pending.append(contentsOf: bytes)
        if pending.count >= 1 << 20 { try flushPending() }
    }

    private func flushPending() throws {
        guard !pending.isEmpty else { return }
        crc.update(pending)
        size += UInt64(pending.count)
        guard size <= UInt64(UInt32.max) else { throw ExportError.tooLarge }
        try pending.withUnsafeBufferPointer { try deflate($0.baseAddress!, $0.count, finalize: false) }
        pending.removeAll(keepingCapacity: true)
    }

    func endEntry() throws {
        guard var entry = current else { return }
        try flushPending()
        var empty: UInt8 = 0
        try deflate(&empty, 0, finalize: true)
        if let stream {
            compression_stream_destroy(stream)
            stream.deallocate()
        }
        stream = nil
        guard compressedSize <= UInt64(UInt32.max) else { throw ExportError.tooLarge }
        entry.crc = crc.value
        entry.size = UInt32(size)
        entry.compressed = UInt32(compressedSize)
        var descriptor = [UInt8]()
        descriptor.le32(0x0807_4B50)
        descriptor.le32(entry.crc)
        descriptor.le32(entry.compressed)
        descriptor.le32(entry.size)
        try raw(descriptor)
        entries.append(entry)
        current = nil
    }

    func close() throws {
        precondition(current == nil, "finish the last entry first")
        let start = offset
        var directory = [UInt8]()
        for e in entries {
            directory.le32(0x0201_4B50)
            directory.le16(20)       // made by
            directory.le16(20)       // needed
            directory.le16(0x0808)
            directory.le16(8)
            directory.le16(time)
            directory.le16(date)
            directory.le32(e.crc)
            directory.le32(e.compressed)
            directory.le32(e.size)
            directory.le16(UInt16(e.name.count))
            directory.le16(0)        // extra
            directory.le16(0)        // comment
            directory.le16(0)        // disk
            directory.le16(0)        // internal attributes
            directory.le32(0)        // external attributes
            directory.le32(e.offset)
            directory.append(contentsOf: e.name)
        }
        let directorySize = directory.count
        guard start + UInt64(directorySize) <= UInt64(UInt32.max) else { throw ExportError.tooLarge }
        directory.le32(0x0605_4B50)
        directory.le16(0)
        directory.le16(0)
        directory.le16(UInt16(entries.count))
        directory.le16(UInt16(entries.count))
        directory.le32(UInt32(directorySize))
        directory.le32(UInt32(start))
        directory.le16(0)
        try raw(directory)
        closed = true
        guard fclose(file) == 0 else { throw ExportError.writeFailed(errno: errno) }
    }

    func abandon() {
        guard !closed else { return }
        closed = true
        fclose(file)
    }

    private func deflate(_ source: UnsafePointer<UInt8>, _ count: Int, finalize: Bool) throws {
        guard let stream else { throw ExportError.compressionFailed }
        stream.pointee.src_ptr = source
        stream.pointee.src_size = count
        while true {
            stream.pointee.dst_ptr = outBuffer
            stream.pointee.dst_size = outCapacity
            let status = compression_stream_process(stream, finalize ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
            guard status != COMPRESSION_STATUS_ERROR else { throw ExportError.compressionFailed }
            let produced = outCapacity - stream.pointee.dst_size
            if produced > 0 {
                try raw(UnsafeBufferPointer(start: outBuffer, count: produced))
                compressedSize += UInt64(produced)
            }
            if finalize {
                if status == COMPRESSION_STATUS_END { return }
            } else if stream.pointee.src_size == 0 && stream.pointee.dst_size > 0 {
                return
            }
        }
    }

    private func raw(_ bytes: [UInt8]) throws {
        try bytes.withUnsafeBufferPointer { try raw($0) }
    }

    private func raw(_ bytes: UnsafeBufferPointer<UInt8>) throws {
        guard bytes.count > 0 else { return }
        guard fwrite(bytes.baseAddress, 1, bytes.count, file) == bytes.count else {
            throw ExportError.writeFailed(errno: errno)
        }
        offset += UInt64(bytes.count)
    }
}

/// CRC-32 (IEEE), as used by ZIP.
struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private var state: UInt32 = 0xFFFF_FFFF

    var value: UInt32 { state ^ 0xFFFF_FFFF }

    mutating func update(_ bytes: [UInt8]) {
        Self.table.withUnsafeBufferPointer { table in
            var c = state
            for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
            state = c
        }
    }
}

private extension Array where Element == UInt8 {
    mutating func le16(_ v: UInt16) {
        append(UInt8(v & 0xFF))
        append(UInt8(v >> 8))
    }

    mutating func le32(_ v: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { append(UInt8((v >> UInt32(shift)) & 0xFF)) }
    }
}
