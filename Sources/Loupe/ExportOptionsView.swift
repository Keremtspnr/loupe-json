import AppKit
import JsonCore

/// Options shown under the file name in the "Export to Excel" save panel.
@MainActor
final class ExportOptionsView: NSView {
    private static let layoutKey = "exportLayout"

    private let asIsButton = NSButton(radioButtonWithTitle: "Keep JSON as is", target: nil, action: nil)
    private let flattenButton = NSButton(radioButtonWithTitle: "Turn nested objects into columns", target: nil, action: nil)
    private let sourcePopup = NSPopUpButton()
    private let selectionPath: String?

    /// Called when the rows source changes, so the panel can suggest a new file name.
    var onSourceChange: (() -> Void)?

    /// - Parameter selectionPath: JSONPath of the selected array or object, if any.
    init(selectionPath: String?, preferSelection: Bool) {
        self.selectionPath = selectionPath
        super.init(frame: .zero)

        let stored = UserDefaults.standard.integer(forKey: Self.layoutKey)
        let layout = TableExport.Layout(rawValue: stored) ?? .asIs
        for button in [asIsButton, flattenButton] {
            button.target = self
            button.action = #selector(layoutChanged(_:))
        }
        asIsButton.state = layout == .asIs ? .on : .off
        flattenButton.state = layout == .flattenObjects ? .on : .off

        sourcePopup.addItem(withTitle: "Whole document")
        if let selectionPath {
            sourcePopup.addItem(withTitle: "Selected: \(selectionPath)")
            if preferSelection { sourcePopup.selectItem(at: 1) }
        }
        sourcePopup.target = self
        sourcePopup.action = #selector(sourceChanged(_:))
        sourcePopup.isEnabled = selectionPath != nil

        let columnsColumn = NSStackView(views: [
            asIsButton,
            note("Each top-level key is a column. Nested objects and arrays stay as JSON text in one cell."),
            flattenButton,
            note("Every field of a nested object gets its own column, for example customer.name, customer.city."),
        ])
        columnsColumn.orientation = .vertical
        columnsColumn.alignment = .leading
        columnsColumn.spacing = 4
        columnsColumn.setCustomSpacing(10, after: columnsColumn.views[1])

        let grid = NSGridView(views: [
            [label("Columns:"), columnsColumn],
            [label("Rows from:"), sourcePopup],
        ])
        grid.rowSpacing = 14
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.row(at: 0).yPlacement = .top
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            grid.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var layout: TableExport.Layout {
        flattenButton.state == .on ? .flattenObjects : .asIs
    }

    var usesSelection: Bool {
        selectionPath != nil && sourcePopup.indexOfSelectedItem == 1
    }

    @objc private func layoutChanged(_ sender: NSButton) {
        asIsButton.state = sender === asIsButton ? .on : .off
        flattenButton.state = sender === flattenButton ? .on : .off
        UserDefaults.standard.set(layout.rawValue, forKey: Self.layoutKey)
    }

    @objc private func sourceChanged(_ sender: Any?) {
        onSourceChange?()
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    /// Small grey explanation, indented to line up with the radio button title.
    private func note(_ text: String) -> NSView {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .secondaryLabelColor
        field.preferredMaxLayoutWidth = 340
        field.translatesAutoresizingMaskIntoConstraints = false
        let holder = NSView()
        holder.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 20),
            field.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            field.topAnchor.constraint(equalTo: holder.topAnchor),
            field.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            field.widthAnchor.constraint(equalToConstant: 340),
        ])
        return holder
    }
}
