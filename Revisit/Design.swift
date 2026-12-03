import SwiftUI

enum Theme {
    static let apricot = Color(red: 244/255, green: 162/255, blue: 97/255)
    static let ink = Color(red: 38/255, green: 70/255, blue: 83/255)
    static let sage = Color(red: 138/255, green: 177/255, blue: 125/255)
    static let coral = Color(red: 231/255, green: 111/255, blue: 81/255)
    static let paper = Color(red: 251/255, green: 247/255, blue: 242/255)
    static let muted = Color(red: 81/255, green: 103/255, blue: 108/255)

    static func tone(_ key: String) -> Color {
        switch BuiltIn(rawValue: key) {
        case .recipe, .idea: sage
        case .article, .place: ink
        case .video: coral
        case .shopping: apricot
        case .other, nil: ink
        }
    }

    static func title(_ group: String) -> String { BuiltIn(rawValue: group)?.title ?? group }
    static func symbol(_ group: String) -> String { BuiltIn(rawValue: group)?.icon ?? "folder" }
}

extension View {
    func paperCard(radius: CGFloat = 20) -> some View {
        self.background(.white, in: RoundedRectangle(cornerRadius: radius))
            .shadow(color: Theme.ink.opacity(0.07), radius: 12, x: 0, y: 4)
    }
}

struct Pill: View {
    let title: String
    var tone: Color = Theme.ink
    var body: some View {
        Text(title).font(.caption.weight(.semibold)).padding(.horizontal, 9).padding(.vertical, 4)
            .foregroundStyle(Theme.ink).background(tone.opacity(0.13), in: Capsule())
    }
}

struct Glyph: View {
    let symbol: String
    var tone: Color = Theme.ink
    var body: some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
            .frame(width: 38, height: 38)
            .foregroundStyle(Theme.ink).background(tone.opacity(0.18), in: RoundedRectangle(cornerRadius: 11))
            .accessibilityHidden(true)
    }
}

struct ActionButton: View {
    let title: String
    let icon: String
    let id: String
    var tone: Color = Theme.apricot
    var compact = false
    var filled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: compact ? 44 : 52)
                .background(filled ? tone : tone.opacity(0.16), in: RoundedRectangle(cornerRadius: compact ? 22 : 14))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Theme.ink).accessibilityIdentifier(id)
    }
}

struct IconButton: View {
    let title: String
    let icon: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                .frame(width: 46, height: 46)
                .background(.white, in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Theme.ink)
        .accessibilityLabel(title).accessibilityIdentifier(id)
    }
}

struct SectionHeading: View {
    let title: String
    var hint: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let hint { Text(hint).font(.caption).foregroundStyle(Theme.muted).multilineTextAlignment(.trailing) }
        }
    }
}

struct EmptyPanel: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image("EmptyBookmark").resizable().scaledToFit().frame(height: 100).accessibilityHidden(true)
            Text(title).font(.headline).multilineTextAlignment(.center)
            Text(detail).font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .padding(20).frame(maxWidth: .infinity).paperCard()
    }
}

struct MenuRow: View {
    let title: String
    var subtitle: String? = nil
    let icon: String
    let id: String
    var tone = Theme.ink
    var raised = true
    let action: () -> Void

    @ViewBuilder var body: some View {
        if raised { row.paperCard(radius: 15) }
        else { row }
    }

    private var row: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Glyph(symbol: icon, tone: tone)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold))
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Theme.muted) }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
            }
            .padding(12).frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier(id)
    }
}
