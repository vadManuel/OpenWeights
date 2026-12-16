import SwiftUI

/// The shared building blocks of every screen. Feature views compose these; they don't draw
/// their own cards, rows, headings or stats. Content is solid (cards on the rubber floor);
/// glass is only for controls (toolbars, the tab bar, `GlassFooter`).
enum Metrics {
    static let cardRadius: CGFloat = 22
    static let cardPadding: CGFloat = 18
    /// Where row text starts inside a card, and where dividers start.
    static let rowInset: CGFloat = 16
    static let rowMinHeight: CGFloat = 52
    /// Space between groups on a screen.
    static let groupSpacing: CGFloat = 24
    /// Space between a group heading and its card.
    static let headingSpacing: CGFloat = 8
}

extension View {
    /// One solid card holding free-form content.
    func card(padding: CGFloat = Metrics.cardPadding, radius: CGFloat = Metrics.cardRadius) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// Rows of a `Form`/`List` section on solid cards, the same as `CardGroup` outside a Form.
    func solidRows() -> some View { listRowBackground(Palette.surface) }
}

/// A group's heading: small and grey over its card, a count or note on the right.
struct GroupHeading: View {
    let text: String
    var trailing: String = ""
    /// Indented to line up with the text inside the card below (off for headings over free content).
    var inset = true
    init(_ text: String, trailing: String = "", inset: Bool = true) { self.text = text; self.trailing = trailing; self.inset = inset }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.headline).foregroundStyle(Palette.secondary).accessibilityAddTraits(.isHeader)
            Spacer()
            if !trailing.isEmpty {
                Text(trailing).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary)
            }
        }
        .padding(.horizontal, inset ? Metrics.cardPadding : 0)
    }
}

/// A card of rows: an optional heading over it, a divider between every two rows (inset like
/// a Form's), an optional footer under it. Rows are any views, usually `CardRow`.
struct CardGroup<Content: View>: View {
    var heading: String? = nil
    var trailing: String = ""
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.headingSpacing) {
            if let heading { GroupHeading(heading, trailing: trailing) }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { k, row in
                        if k > 0 { CardDivider() }
                        row
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(Palette.secondary)
                    .padding(.horizontal, Metrics.cardPadding)
            }
        }
    }
}

/// The line between two rows of a card.
struct CardDivider: View {
    var body: some View {
        Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, Metrics.rowInset)
    }
}

/// One row of a card: something on the left (a date, an icon), a title with an optional line
/// over it and under it, something on the right (a value, a mark, a button), and a chevron
/// when it opens something. Wrap it in a Button or NavigationLink with `.buttonStyle(.plain)`.
/// A single trailing closure is the right side; give a left side as `{ left } trailing: { right }`.
struct CardRow<Leading: View, Trailing: View>: View {
    var overline: String? = nil
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var bold = false
    var dim = false
    var chevron = true
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                if let overline { Text(overline).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary) }
                Text(title).font(.body.weight(bold ? .bold : .semibold))
                    .foregroundStyle(dim ? Palette.secondary : Palette.text)
                    .multilineTextAlignment(.leading)
                if let subtitle { Text(subtitle).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary).multilineTextAlignment(.leading) }
            }
            Spacer(minLength: 8)
            if let value { Text(value).font(.body).foregroundStyle(Palette.secondary).multilineTextAlignment(.trailing) }
            trailing
            if chevron { Chevron() }
        }
        .cardRowPadding()
    }
}

extension View {
    /// A card row's padding and height, for rows that need their own layout inside a
    /// `CardGroup` (an exercise with its sets, a workout with its awards).
    func cardRowPadding(vertical: CGFloat = 10) -> some View {
        self.padding(.horizontal, Metrics.rowInset).padding(.vertical, vertical)
            .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
            .contentShape(Rectangle())
    }
}

extension CardRow where Leading == EmptyView, Trailing == EmptyView {
    init(overline: String? = nil, title: String, subtitle: String? = nil, value: String? = nil, bold: Bool = false, dim: Bool = false, chevron: Bool = true) {
        self.init(overline: overline, title: title, subtitle: subtitle, value: value, bold: bold, dim: dim, chevron: chevron,
                  leading: { EmptyView() }, trailing: { EmptyView() })
    }
}

extension CardRow where Leading == EmptyView {
    init(overline: String? = nil, title: String, subtitle: String? = nil, value: String? = nil, bold: Bool = false, dim: Bool = false, chevron: Bool = true,
         @ViewBuilder trailing: () -> Trailing) {
        self.init(overline: overline, title: title, subtitle: subtitle, value: value, bold: bold, dim: dim, chevron: chevron,
                  leading: { EmptyView() }, trailing: trailing)
    }
}


/// The row chevron.
struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary).accessibilityHidden(true)
    }
}

/// "Copy link": copies the text, then says "Copied" with a cyan tick. Secondary (outlined) by
/// default; `primary` when copying is the screen's main action.
struct CopyButton: View {
    let title: String
    let text: String
    var primary = false
    var height: CGFloat = 48
    @State private var copied = false
    init(_ title: String, text: String, primary: Bool = false, height: CGFloat = 48) {
        self.title = title; self.text = text; self.primary = primary; self.height = height
    }
    var body: some View {
        let button = Button {
            UIPasteboard.general.string = text
            copied = true
        } label: {
            Label {
                Text(copied ? "Copied" : title)
            } icon: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(primary ? Palette.onAccent : copied ? Palette.accentText : Palette.text)
            }
        }
        .sensoryFeedback(.success, trigger: copied)
        if primary { button.buttonStyle(PrimaryButtonStyle(height: height)) } else { button.buttonStyle(SecondaryButtonStyle(height: height, emphasized: true)) }
    }
}

/// "See the exercises ›": a text link with the chevron after it, 44 pt tall.
struct LinkLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack(spacing: 6) {
            Text(text)
            Image(systemName: "chevron.right").font(.footnote.weight(.bold))
        }
        .font(.body.weight(.semibold)).foregroundStyle(Palette.accentText)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

extension View {
    /// Swipe left to delete, the same everywhere (owner, Dec 16): the app's red, words not an
    /// icon, a full swipe does it, and VoiceOver gets the action. Rows in a scroll view need
    /// `swipeContainer()` on it (iOS 27); before that a long press offers it instead.
    @ViewBuilder func swipeToDelete(_ label: String = "Delete", name: String, perform: (() -> Void)?) -> some View {
        if let perform {
            if #available(iOS 27, *) {
                swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(label, role: .destructive, action: perform).tint(Palette.danger)
                }
                .accessibilityAction(named: "\(label) \(name)", perform)
            } else {
                contextMenu { Button(role: .destructive, action: perform) { Label("\(label) \(name)", systemImage: "trash") } }
            }
        } else {
            self
        }
    }

    /// Lets rows inside a scroll view (cards of rows) swipe (iOS 27).
    @ViewBuilder func swipeContainer() -> some View {
        if #available(iOS 27, *) { swipeActionsContainer() } else { self }
    }
}
