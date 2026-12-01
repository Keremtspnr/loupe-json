import XCTest
@testable import JsonCore

final class ExportTests: XCTestCase {
    private func document(_ json: String) throws -> JsonDocument {
        let doc = JsonDocument(buffer: try JsonBuffer.from(string: json), name: "test")
        doc.ensureScanned(doc.root)
        return doc
    }

    private func unescape(_ s: String) -> String {
        let bytes = Array(s.utf8)
        return bytes.withUnsafeBufferPointer { JsonText.stringContent($0.baseAddress!, $0.count) }
    }

    // MARK: Copy without quotes

    func testStringContentRemovesQuotesAndDecodesEscapes() {
        XCTAssertEqual(unescape(#""Ada""#), "Ada")
        XCTAssertEqual(unescape(#""""#), "")
        XCTAssertEqual(unescape(#"'single'"#), "single")
        XCTAssertEqual(unescape(#""a\"b\\c\/d""#), #"a"b\c/d"#)
        XCTAssertEqual(unescape(#""line1\nline2\ttab""#), "line1\nline2\ttab")
        XCTAssertEqual(unescape(#""çğ 😀""#), "çğ 😀")
        XCTAssertEqual(unescape(#""bad \uZZ""#), #"bad \uZZ"#)
        XCTAssertEqual(unescape(#""truncated"#), "truncated")
        XCTAssertEqual(unescape(#""ends with \"""#), #"ends with ""#)
    }

    func testPlainValueAndKeyText() throws {
        let doc = try document(#"{"na\"me": "Ada \"L\"", "n": 3.5, "o": {"x": 1}}"#)
        let top = doc.root.child(at: 0)
        doc.ensureScanned(top)
        let kids = (0..<top.displayCount).map { top.child(at: $0).record }
        XCTAssertEqual(doc.plainKeyText(kids[0]), #"na"me"#)
        XCTAssertEqual(doc.plainValueText(kids[0]), #"Ada "L""#)
        XCTAssertEqual(doc.plainValueText(kids[1]), "3.5")
        XCTAssertEqual(doc.plainValueText(kids[2]), #"{"x": 1}"#)
    }

    func testMinify() {
        let json = "{ \"a\" : [1, 2],\n  \"b\": \"x y\" }"
        let bytes = Array(json.utf8)
        let result = bytes.withUnsafeBufferPointer { JsonText.minify($0.baseAddress!, $0.count) }
        XCTAssertEqual(result.text, #"{"a":[1,2],"b":"x y"}"#)
        XCTAssertFalse(result.truncated)
    }

    // MARK: Table

    private let orders = #"""
    [
      {"id": "o1", "total": 12.5, "paid": true, "customer": {"name": "Ada", "address": {"city": "London"}}, "items": [1, 2]},
      {"id": "o2", "note": null, "customer": {"name": "Linus"}, "extra": "x"}
    ]
    """#

    private func table(_ json: String, _ layout: TableExport.Layout, source: TableExport.Source = .document)
        throws -> (columns: [String], rows: [[String: TableExport.Cell]]) {
        let doc = try document(json)
        let export = TableExport(document: doc, source: source, layout: layout)
        var columns: [String] = []
        var rows: [[String: TableExport.Cell]] = []
        for row in try export.rowRecords() {
            var cells: [String: TableExport.Cell] = [:]
            export.forEachField(of: row) { name, value in
                if !columns.contains(name) { columns.append(name) }
                if let cell = export.cell(for: value)?.cell { cells[name] = cell }
            }
            rows.append(cells)
        }
        return (columns, rows)
    }

    func testAsIsKeepsNestedJson() throws {
        let t = try table(orders, .asIs)
        XCTAssertEqual(t.columns, ["id", "total", "paid", "customer", "items", "note", "extra"])
        XCTAssertEqual(t.rows.count, 2)
        XCTAssertEqual(t.rows[0]["id"], .string("o1"))
        XCTAssertEqual(t.rows[0]["total"], .number("12.5"))
        XCTAssertEqual(t.rows[0]["paid"], .bool(true))
        XCTAssertEqual(t.rows[0]["customer"], .string(#"{"name":"Ada","address":{"city":"London"}}"#))
        XCTAssertEqual(t.rows[0]["items"], .string("[1,2]"))
        XCTAssertNil(t.rows[1]["note"])
    }

    func testFlattenTurnsObjectsIntoColumns() throws {
        let t = try table(orders, .flattenObjects)
        XCTAssertEqual(t.columns, ["id", "total", "paid", "customer.name", "customer.address.city", "items", "note", "extra"])
        XCTAssertEqual(t.rows[0]["customer.address.city"], .string("London"))
        XCTAssertEqual(t.rows[1]["customer.name"], .string("Linus"))
        XCTAssertEqual(t.rows[0]["items"], .string("[1,2]"))
    }

    func testNdjsonScalarsAndSingleObject() throws {
        XCTAssertEqual(try table("{\"a\":1}\n{\"b\":2}\n", .asIs).columns, ["a", "b"])
        let scalars = try table("[1, \"x\", null]", .asIs)
        XCTAssertEqual(scalars.columns, ["value"])
        XCTAssertEqual(scalars.rows.map { $0["value"] }, [.number("1"), .string("x"), nil])
        let single = try table(#"{"a": 1, "b": {"c": 2}}"#, .flattenObjects)
        XCTAssertEqual(single.columns, ["a", "b.c"])
        XCTAssertEqual(single.rows.count, 1)
    }

    func testSelectedValueSource() throws {
        let doc = try document(#"{"meta": 1, "list": [{"a": 1}, {"a": 2}]}"#)
        let top = doc.root.child(at: 0)
        doc.ensureScanned(top)
        let list = top.child(at: 1).record
        let export = TableExport(document: doc, source: .value(list), layout: .asIs)
        XCTAssertEqual(try export.rowRecords().count, 2)
    }

    func testExcelNumbers() {
        for ok in ["0", "-1", "12.5", "1e10", "-2.5E-3", "123456789012345"] {
            XCTAssertTrue(TableExport.isExcelNumber(ok), ok)
        }
        for bad in ["007", "1234567890123456789", "1.2.3", "-", "1e", "NaN", "0x10"] {
            XCTAssertFalse(TableExport.isExcelNumber(bad), bad)
        }
    }

    func testColumnNames() {
        XCTAssertEqual(XlsxWriter.columnName(0), "A")
        XCTAssertEqual(XlsxWriter.columnName(25), "Z")
        XCTAssertEqual(XlsxWriter.columnName(26), "AA")
        XCTAssertEqual(XlsxWriter.columnName(16_383), "XFD")
        XCTAssertEqual(XlsxWriter.sanitizedSheetName("a/b:c"), "a_b_c")
        XCTAssertEqual(XlsxWriter.sanitizedSheetName(""), "Sheet1")
    }

    // MARK: File

    func testWritesValidZip() throws {
        let doc = try document(orders)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-test-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TableExport(document: doc, source: .document, layout: .flattenObjects)
            .writeXlsx(to: url, sheetName: "orders")
        XCTAssertEqual(summary.rows, 2)
        XCTAssertEqual(summary.columns, 8)

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", url.path, "xl/worksheets/sheet1.xml"]
        let pipe = Pipe()
        unzip.standardOutput = pipe
        try unzip.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        let sheet = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(sheet.contains(#"<c r="E2" t="inlineStr"><is><t>London</t></is></c>"#), sheet)
        XCTAssertTrue(sheet.contains(#"<autoFilter ref="A1:H3"/>"#), sheet)
    }
}
