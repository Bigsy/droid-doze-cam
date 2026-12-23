import AppKit

/// The headings, cards and rows Settings is built from.
@MainActor
enum SettingsLayout {
    static let width: CGFloat = 540
    static let margin: CGFloat = 20

    /// A pane is its sections stacked at a fixed width, so its height is known before it is shown.
    static func pane(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        for view in views where view is SettingsCard { view.widthAnchor.constraint(equalToConstant: width).isActive = true }
        for (view, next) in zip(views, views.dropFirst()) where !(view is SettingsHeading) && next is SettingsHeading {
            stack.setCustomSpacing(20, after: view)
        }
        return stack
    }

    static func style(note: NSTextField) {
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = width
    }

    static func note(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        style(note: field)
        return field
    }

    static func buttons(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.spacing = 8
        return stack
    }

    /// A large symbol or icon beside a title and a line of explanation.
    static func banner(_ image: NSImageView, title: NSTextField, detail: NSTextField) -> NSStackView {
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = width - 58
        image.widthAnchor.constraint(equalToConstant: 44).isActive = true
        image.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        let banner = NSStackView(views: [image, text])
        banner.spacing = 14
        banner.alignment = .centerY
        return banner
    }
}

final class SettingsHeading: NSTextField {
    convenience init(_ title: String) {
        self.init(labelWithString: title)
        font = .systemFont(ofSize: 13, weight: .semibold)
    }
}

/// A title, with its control at the trailing edge.
final class SettingsRow: NSView {
    init(_ title: String, detail: String? = nil, symbol: NSImageView? = nil, _ control: NSView) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title)
        let text = NSStackView(views: [label])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        if let detail {
            let field = NSTextField(labelWithString: detail)
            field.font = .systemFont(ofSize: 11)
            field.textColor = .secondaryLabelColor
            text.addArrangedSubview(field)
        }
        let leading = NSStackView(views: [symbol, text].compactMap { $0 })
        leading.spacing = 10
        if control is NSControl, !(control is NSButton && !(control is NSPopUpButton)) { control.setAccessibilityLabel(title) }
        for view in [leading, control] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            leading.centerYAnchor.constraint(equalTo: centerYAnchor),
            leading.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            control.leadingAnchor.constraint(greaterThanOrEqualTo: leading.trailingAnchor, constant: 12),
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            control.centerYAnchor.constraint(equalTo: centerYAnchor),
            control.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8)
        ])
        if control is NSPopUpButton { control.widthAnchor.constraint(equalToConstant: 220).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Rows in a rounded box with hairlines between them.
final class SettingsCard: NSBox {
    private let rows = NSStackView()

    init(_ views: [NSView] = []) {
        super.init(frame: .zero)
        boxType = .custom
        titlePosition = .noTitle
        cornerRadius = 10
        borderWidth = 1
        borderColor = NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.09) : NSColor(white: 0, alpha: 0.08) }
        fillColor = NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.05) : NSColor(white: 1, alpha: 0.7) }
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows.topAnchor.constraint(equalTo: topAnchor),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        show(views)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ views: [NSView]) {
        for view in rows.arrangedSubviews { view.removeFromSuperview() }
        for (index, view) in views.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                rows.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -28).isActive = true
                line.leadingAnchor.constraint(equalTo: rows.leadingAnchor, constant: 14).isActive = true
            }
            rows.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
    }
}

private extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

/// The top of the menu: what the camera is doing, with the streaming statistics while it runs.
final class StatusMenuView: NSView {
    private static let width: CGFloat = 300
    private let tile = NSBox()
    private let symbol = NSImageView()
    private let state = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let statistics = NSTextField(wrappingLabelWithString: "")
    private var shown: [String?] = []

    init() {
        super.init(frame: .zero)
        tile.boxType = .custom
        tile.titlePosition = .noTitle
        tile.borderWidth = 0
        tile.cornerRadius = 9
        symbol.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        symbol.contentTintColor = .white
        let name = NSTextField(labelWithString: "DroidDozeCam")
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        state.font = .systemFont(ofSize: 12)
        detail.font = .systemFont(ofSize: 11)
        statistics.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        for field in [detail, statistics] { field.textColor = .secondaryLabelColor }
        for field in [state, detail, statistics] { field.preferredMaxLayoutWidth = Self.width - 72; field.isSelectable = false }
        let text = NSStackView(views: [name, state, detail, statistics])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setCustomSpacing(5, after: detail)
        for view in [tile, symbol, text] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            tile.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            tile.widthAnchor.constraint(equalToConstant: 34),
            tile.heightAnchor.constraint(equalToConstant: 34),
            symbol.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            symbol.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 10),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            bottomAnchor.constraint(greaterThanOrEqualTo: text.bottomAnchor, constant: 8),
            bottomAnchor.constraint(greaterThanOrEqualTo: tile.bottomAnchor, constant: 8)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Returns whether anything changed, so an open menu is only laid out again when it must be.
    func show(symbol name: String, tone: NSColor, state title: String, detail: String?, statistics: String?) -> Bool {
        let next = [name, title, detail, statistics]
        guard next != shown else { return false }
        shown = next
        symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        tile.fillColor = tone
        state.stringValue = title
        self.detail.stringValue = detail ?? ""
        self.detail.isHidden = detail == nil
        self.statistics.stringValue = statistics ?? ""
        self.statistics.isHidden = statistics == nil
        layoutSubtreeIfNeeded()
        setFrameSize(NSSize(width: Self.width, height: fittingSize.height))
        return true
    }
}
