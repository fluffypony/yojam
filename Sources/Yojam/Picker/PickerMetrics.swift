import CoreGraphics

/// The picker's dimensions. The view draws with them, and the panel uses them
/// to put the preselected browser under the pointer.
struct PickerMetrics {
    let layout: PickerLayout
    let count: Int

    static let padding: CGFloat = 12
    /// Wide enough for the keyboard legend.
    private static let minimumWidth: CGFloat = 280
    /// The number above each icon in a row, with the gap below it.
    private static let badgeHeight: CGFloat = 15

    /// Auto shows a row until it holds too many browsers. A row that does not
    /// fit on the screen becomes a list in any case.
    static func resolve(
        _ layout: PickerLayout, count: Int, verticalThreshold: Int, screenWidth: CGFloat
    ) -> PickerLayout {
        switch layout {
        case .auto:
            let row = PickerMetrics(layout: .bigHorizontal, count: count)
            return count > verticalThreshold || row.width > screenWidth * 0.8
                ? .bigVertical : .bigHorizontal
        case .smallHorizontal, .bigHorizontal:
            let row = PickerMetrics(layout: layout, count: count)
            guard row.width > screenWidth else { return layout }
            return layout == .smallHorizontal ? .smallVertical : .bigVertical
        case .smallVertical, .bigVertical:
            return layout
        }
    }

    var isSmall: Bool { layout == .smallHorizontal || layout == .smallVertical }

    var iconSize: CGFloat {
        switch layout {
        case .smallHorizontal: 36
        case .bigHorizontal, .auto: 56
        case .smallVertical: 24
        case .bigVertical: 40
        }
    }

    /// The size of one browser along the row or the list.
    var itemLength: CGFloat {
        switch layout {
        case .smallHorizontal: 42
        case .bigHorizontal, .auto: 66
        case .smallVertical: 30
        case .bigVertical: 48
        }
    }

    var spacing: CGFloat {
        switch layout {
        case .smallHorizontal: 6
        case .bigHorizontal, .auto: 10
        case .smallVertical: 1
        case .bigVertical: 2
        }
    }

    /// All browsers together, including those that a list has to scroll to.
    var contentLength: CGFloat {
        CGFloat(count) * (itemLength + spacing) - spacing
    }

    var width: CGFloat {
        layout.isVertical
            ? Self.minimumWidth
            : max(contentLength + 2 * Self.padding, Self.minimumWidth)
    }

    /// The visible part of a list.
    var listHeight: CGFloat {
        min(contentLength, isSmall ? 370 : 470)
    }

    /// The middle of a browser when the picker opens, from the top left corner.
    /// A list opens with the preselected browser as close to its middle as the
    /// ends of the list allow.
    func center(ofPreselected index: Int) -> CGPoint {
        let position = CGFloat(index) * (itemLength + spacing) + itemLength / 2
        guard layout.isVertical else {
            return CGPoint(
                x: (width - contentLength) / 2 + position,
                y: Self.padding + Self.badgeHeight + iconSize / 2)
        }
        let scrolled = max(0, min(position - listHeight / 2, contentLength - listHeight))
        return CGPoint(x: width / 2, y: Self.padding + position - scrolled)
    }
}
