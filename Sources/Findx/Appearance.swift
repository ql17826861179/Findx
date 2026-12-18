import SwiftUI

enum FindxAppearance {
    static let sidebar = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.145, alpha: 1) : NSColor(white: 0.973, alpha: 1)
    })
    static let surface = Color(nsColor: .textBackgroundColor)
    static let dividerNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.212, alpha: 1) : NSColor(white: 0.90, alpha: 1)
    }
    static let divider = Color(nsColor: dividerNSColor)
    static let dividerWidth: CGFloat = 1
    static let icon = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.65, alpha: 1) : NSColor(white: 0.26, alpha: 1)
    })
    static let iconActive = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.88, alpha: 1) : NSColor(white: 0.133, alpha: 1)
    })
    static let iconInactive = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.42, alpha: 1) : NSColor(white: 0.62, alpha: 1)
    })
    static let textInactiveNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.48, alpha: 1) : NSColor(white: 0.54, alpha: 1)
    }
    static let textInactive = Color(nsColor: textInactiveNSColor)
    static let inactiveSelection = Color.primary.opacity(0.08)
    static let mutedText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.62, alpha: 1) : NSColor(white: 0.42, alpha: 1)
    })
    static let hover = Color.primary.opacity(0.06)
    static let feedback = Animation.easeOut(duration: 0.10)
    static let panelDuration = 0.40
    static let panelCurve = UnitCurve.bezier(startControlPoint: .init(x: 0.19, y: 0.86), endControlPoint: .init(x: 0.25, y: 1))
    static let panel = Animation.timingCurve(panelCurve, duration: panelDuration)
}

struct FindxFlatButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }
    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.controlActiveState) private var controlActiveState
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        var body: some View {
            let windowActive = controlActiveState != .inactive
            configuration.label
                .frame(width: 28, height: 28)
                .foregroundStyle(!windowActive ? FindxAppearance.iconInactive : (hovering ? FindxAppearance.iconActive : FindxAppearance.icon))
                .background(Color.primary.opacity(windowActive && enabled && hovering ? 0.065 : 0), in: Circle())
                .padding(.horizontal, 1)
                .opacity(enabled ? 1 : 0.38)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : FindxAppearance.feedback, value: hovering)
        }
    }
}

struct NoPressDimButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

struct TabCloseButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }
    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false
        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? FindxAppearance.iconActive : FindxAppearance.icon)
                .background {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.primary.opacity(hovering ? 0.09 : 0))
                        .frame(width: 18, height: 18)
                }
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : FindxAppearance.feedback, value: hovering)
        }
    }
}

struct SidebarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.controlActiveState) private var controlActiveState
        @State private var hover = false
        var body: some View {
            configuration.label
                .background(Color.primary.opacity(controlActiveState != .inactive && hover ? 0.055 : 0),
                            in: RoundedRectangle(cornerRadius: 8))
                .onHover { hover = $0 }
                .animation(reduced ? nil : FindxAppearance.feedback, value: hover)
        }
    }
}

struct SidebarSection<Content: View>: View {
    let title: String
    var onHeaderDrag: (() -> NSItemProvider)? = nil
    let content: Content
    @State private var expanded = true
    @State private var hoveringHeader = false
    @State private var contentHeight: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        let windowActive = controlActiveState != .inactive
        let headerButton = Button {
            withAnimation(reduced ? nil : FindxAppearance.panel) { expanded.toggle() }
        } label: {
            HStack(spacing: 7) {
                Text(title).font(FinderMetrics.groupTitle).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 16, height: 16)
                    .opacity(windowActive && hoveringHeader ? 1 : 0)
                    .animation(reduced ? nil : FindxAppearance.feedback, value: hoveringHeader)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(windowActive ? FindxAppearance.mutedText : FindxAppearance.iconInactive).padding(.horizontal, 6)
            .frame(height: 25).contentShape(Rectangle())
        }
        .buttonStyle(NoPressDimButtonStyle())
        .onHover { hoveringHeader = $0 }
        .accessibilityValue(expanded ? "已展开" : "已折叠")
        VStack(alignment: .leading, spacing: 0) {
            if let onHeaderDrag {
                headerButton.onDrag(onHeaderDrag)
            } else {
                headerButton
            }
            VStack(alignment: .leading, spacing: 2) { content }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .frame(maxWidth: .infinity, alignment: .top)
                .frame(height: expanded ? contentHeight : 0, alignment: .top)
                .clipped()
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
        }
    }
}

// Fixed Finder snapshot. Sizes use points, independent of display scale.
// Name-only rows use the compact Finder column view in both workspace modes.
// Symbol weights and sidebar metrics are matched against the supplied 2x captures.
enum FinderMetrics {
    static let toolbarHeight: CGFloat = 40
    static let fileRowHeight: CGFloat = 24
    static let columnIcon: CGFloat = 18
    static let columnText: CGFloat = 13
    // The 24 pt row already contributes 5 pt above the visible folder artwork.
    static let fileTopInset: CGFloat = 11
    static let columnWidth: CGFloat = 245
    static let gridIcon: CGFloat = 112
    static let gridText: CGFloat = 12
    static let desktopIcon: CGFloat = 108
    static let desktopText: CGFloat = 12
    static let galleryIcon: CGFloat = 48
    static let caption = Font.system(size: 11, weight: .regular)
    static let groupTitle = Font.system(size: 11, weight: .medium)
    static let sidebarSymbol = Font.system(size: 17, weight: .regular)
    // sRGB samples from the Finder sidebar, including its selected background.
    static let sidebarBlue = Color(.sRGB, red: 0, green: 131.0/255, blue: 242.0/255)
    static let selectedSidebarBlue = Color(.sRGB, red: 0, green: 125.0/255, blue: 235.0/255)
    static func sidebarText(selected: Bool) -> Font {
        .system(size: 13, weight: selected ? .bold : .regular)
    }
}
