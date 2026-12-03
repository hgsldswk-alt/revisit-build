import SwiftUI
import UIKit

struct TodayView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Date.now, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                            .font(.subheadline).foregroundStyle(Theme.muted)
                        Text(L.t("tab.today")).font(.largeTitle.bold()).accessibilityIdentifier("today.title")
                    }
                    Spacer(minLength: 6)
                    IconButton(title: L.t("core.add"), icon: "plus", id: "today.add") { model.pages.append(.add) }
                }
                hero
                if model.startedToday.isEmpty {
                    if model.state.activeItems.isEmpty {
                        EmptyPanel(title: L.t("today.empty"), detail: L.t("today.emptyDetail"))
                        ActionButton(title: L.t("help.title"), icon: "square.and.arrow.up", id: "today.help") {
                            self.model.pages.append(.help)
                        }
                    } else {
                        EmptyPanel(title: L.t("today.noReady"), detail: L.t("today.noReadyHint"))
                        ActionButton(title: L.t("tab.inbox"), icon: "tray", id: "today.inbox") {
                            self.model.select(.inbox)
                        }
                    }
                } else {
                    SectionHeading(title: L.t("today.saves"), hint: L.t("today.order"))
                    ForEach(model.startedToday) { item in
                        TodayRow(model: model, item: item)
                    }
                    if model.fourthAvailable {
                        ActionButton(title: L.t("today.fourth"), icon: "plus", id: "today.fourth") { self.model.start() }
                    }
                }
                if let milestone = model.pendingMilestone, model.undoInfo == nil {
                    MenuRow(title: L.t("milestone.unlocked"), subtitle: L.t("milestone." + milestone.rawValue),
                            icon: "seal", id: "today.milestone", tone: Theme.sage) {
                        self.model.acknowledge(milestone)
                        self.model.modal = .share(milestone)
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("today.scroll")
    }

    private var hero: some View {
        let count = model.startedToday.count
        let done = model.state.queue?.decisions.count ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            Text(count == 0 ? L.t("today.smallSteps") : L.f("today.count", count))
                .font(.title2.weight(.bold))
            HStack(spacing: 14) {
                if count == 0 {
                    Image("BookmarkSun").resizable().scaledToFit().frame(height: 117)
                        .frame(maxWidth: .infinity).accessibilityHidden(true)
                } else {
                    TodayStack(model: model, items: Array(model.startedToday.prefix(3)))
                        .frame(maxWidth: .infinity).frame(height: 117)
                }
                VStack(spacing: 8) {
                    self.progress(done: done, count: count)
                    if !model.openToday.isEmpty {
                        ActionButton(title: L.t(done == 0 ? "today.start" : "today.continue"), icon: "arrow.right",
                                     id: "today.start", tone: .white.opacity(0.85), compact: true, filled: true) {
                            self.model.start()
                        }
                    } else if count > 0 {
                        ActionButton(title: L.t("today.finished"), icon: "tray", id: "today.finished",
                                     tone: .white.opacity(0.85), compact: true, filled: true) {
                            self.model.select(.inbox)
                        }
                    }
                }.frame(maxWidth: 156)
            }
        }
        .padding(15)
        .background(LinearGradient(colors: [Theme.apricot.opacity(0.69), Theme.apricot.opacity(0.12)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 23))
        .overlay { RoundedRectangle(cornerRadius: 23).strokeBorder(Theme.apricot.opacity(0.45)).allowsHitTesting(false) }
        .shadow(color: Theme.ink.opacity(0.07), radius: 12, x: 0, y: 4)
    }

    private func progress(done: Int, count: Int) -> some View {
        let percent = count == 0 ? 0 : CGFloat(done) / CGFloat(count)
        return ZStack {
            Circle().fill(.white.opacity(0.63))
            Circle().strokeBorder(Theme.apricot.opacity(0.66), lineWidth: 5)
            Circle().inset(by: 2.5).trim(from: 0, to: percent)
                .stroke(Theme.ink, style: StrokeStyle(lineWidth: 5, lineCap: .butt)).rotationEffect(.degrees(-90))
            VStack(spacing: 1) {
                Text("\(done) / \(count)").font(.system(.title3, design: .rounded).weight(.bold)).minimumScaleFactor(0.7)
                Text(L.t("today.processed")).font(.caption2).lineLimit(1).minimumScaleFactor(0.55)
            }.padding(6)
        }
        .frame(width: 76, height: 76)
        .accessibilityElement(children: .combine).accessibilityIdentifier("today.progress")
    }
}

private struct TodayRow: View {
    @ObservedObject var model: AppModel
    let item: Item

    var body: some View {
        let group = model.state.group(item)
        let tone = Theme.tone(group)
        let decision = model.state.queue?.decisions[item.id]
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if decision == nil { self.model.focus = self.item.id }
                else { self.model.pages.append(.detail(self.item.id)) }
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    if item.kind == .video {
                        Image(Launch.demo ? "BookmarkSun" : "VideoCover").resizable().scaledToFit()
                            .frame(width: 36, height: 36).padding(2)
                            .background(tone.opacity(0.14), in: RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
                    } else {
                        Glyph(symbol: Theme.symbol(group), tone: tone)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(self.item.displayTitle).font(.headline).lineLimit(2)
                        HStack(spacing: 5) {
                            Pill(title: Theme.title(group), tone: tone)
                            Text(L.f("item.savedAge", Library.age(self.item.savedAt, at: .now)))
                                .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("today.item." + item.id.uuidString)
            if let decision {
                Label(L.t("status." + decision.rawValue), systemImage: decision == .done ? "checkmark" :
                        (decision == .archive ? "archivebox" : "clock"))
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 32, alignment: .leading)
            } else {
                HStack(spacing: 8) {
                    ActionButton(title: L.t("action.done"), icon: "checkmark", id: "today.done", tone: tone, compact: true) {
                        self.model.process(self.item, action: .done)
                    }
                    ActionButton(title: L.t("action.later"), icon: "clock", id: "today.later", tone: tone, compact: true) {
                        self.model.process(self.item, action: .later)
                    }
                }
            }
        }
        .padding(12).paperCard(radius: 17)
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(tone.opacity(0.82), lineWidth: 3).allowsHitTesting(false) }
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
            if decision == nil && value.translation.width < -74 && abs(value.translation.width) > 1.45 * abs(value.translation.height) {
                self.model.process(self.item, action: .archive)
            }
        })
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(L.t("action.archive"))) {
            if decision == nil { self.model.process(self.item, action: .archive) }
        }
    }
}

struct FocusView: View {
    @ObservedObject var model: AppModel
    let item: Item

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                ItemContent(model: model, item: item, spotlight: true)
                    .accessibilityElement(children: .contain).accessibilityIdentifier("focus.card")
                    .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                        let offset = value.translation
                        guard abs(offset.width) > 72, abs(offset.width) > 1.45 * abs(offset.height) else { return }
                        self.model.process(self.item, action: offset.width > 0 ? .done : .archive)
                    })
                HStack(spacing: 10) {
                    choice(.archive, icon: "archivebox", hint: "focus.swipeLeft", tone: Theme.coral)
                    choice(.done, icon: "checkmark", hint: "focus.swipeRight", tone: Theme.sage)
                }
                ActionButton(title: L.t("action.later"), icon: "clock", id: "focus.later", filled: true) {
                    self.model.process(self.item, action: .later)
                }
                Text(L.t("focus.laterHint")).font(.caption).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(18).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("focus.scroll")
    }

    private var header: some View {
        let ids = model.state.queue?.ids ?? []
        let position = (ids.firstIndex(of: item.id) ?? 0) + 1
        return HStack(alignment: .top) {
            IconButton(title: L.t("action.back"), icon: "chevron.left", id: "focus.back") { self.model.closeFocus() }
            Spacer(minLength: 8)
            VStack(spacing: 5) {
                Text(L.t("tab.today")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(L.f("focus.position", position, ids.count)).font(.subheadline).foregroundStyle(Theme.muted)
                HStack(spacing: 4) {
                    ForEach(ids, id: \.self) { id in
                        Capsule().fill(id == self.item.id ? Theme.ink :
                            (self.model.state.queue?.decisions[id] == nil ? Theme.apricot.opacity(0.33) : Theme.sage))
                            .frame(width: id == self.item.id ? 18 : 7, height: 7)
                    }
                }.accessibilityHidden(true)
            }
            Spacer(minLength: 8)
            IconButton(title: L.t("detail.title"), icon: "ellipsis.circle", id: "focus.details") {
                self.model.focus = nil
                self.model.pages.append(.detail(self.item.id))
            }
        }
    }

    private func choice(_ action: ReviewAction, icon: String, hint: String, tone: Color) -> some View {
        Button {
            self.model.process(self.item, action: action)
        } label: {
            VStack(spacing: 4) {
                Label(L.t("action." + action.rawValue), systemImage: icon).font(.body.weight(.bold))
                Text(L.t(hint)).font(.caption).foregroundStyle(Theme.muted)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 61)
            .background(tone.opacity(0.20), in: RoundedRectangle(cornerRadius: 15))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("focus." + action.rawValue)
    }
}

struct ItemContent: View {
    @ObservedObject var model: AppModel
    let item: Item
    var spotlight = false
    @State private var expanded = false

    var body: some View {
        let group = model.state.group(item)
        let tone = Theme.tone(group)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Pill(title: Theme.title(group), tone: tone)
                Spacer(minLength: 8)
                Text(L.f("item.savedAge", Library.age(item.savedAt, at: .now))).font(.caption).foregroundStyle(Theme.muted)
            }
            Text(item.displayTitle).font(spotlight ? .title.bold() : .title2.bold()).accessibilityAddTraits(.isHeader)
            Text(item.source).font(.subheadline).foregroundStyle(Theme.muted)
            if item.importedWithoutDate == true {
                Text(L.t("item.importDate")).font(.caption).foregroundStyle(Theme.muted)
            }
            cover(tone)
            if !item.text.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    let summary = item.sourceURL == nil ? nil : LocalContent.summary(item)
                    Text(L.t(summary == nil || expanded ? "focus.excerpt" : "core.summary"))
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    Text(expanded ? item.text : (summary ?? item.text)).font(.subheadline).lineLimit(expanded ? nil : 4)
                    if item.text.count > 115 {
                        Button {
                            self.expanded.toggle()
                        } label: {
                            Text(L.t(expanded ? "action.less" : "action.more"))
                                .font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("focus.expand")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(13).padding(.leading, 3)
                .background(Theme.ink.opacity(0.075), in: RoundedRectangle(cornerRadius: 11))
                .overlay(alignment: .leading) { Rectangle().fill(Theme.ink).frame(width: 3).allowsHitTesting(false) }
            }
            if let url = item.sourceURL {
                Button {
                    self.model.modal = .web(url)
                } label: {
                    Label(L.t("focus.source"), systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 45)
                        .background(Theme.ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
                        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.ink.opacity(0.12)).allowsHitTesting(false) }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("focus.source")
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).paperCard()
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.ink.opacity(0.13)).allowsHitTesting(false) }
    }

    @ViewBuilder private func cover(_ tone: Color) -> some View {
        if let url = model.repository?.attachmentURL(item.attachment),
           let image = UIImage(contentsOfFile: url.path) {
            Button {
                self.model.modal = .photo(url)
            } label: {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity).frame(height: 156)
                    .background(tone.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(L.t("focus.zoom")).accessibilityIdentifier("focus.photo")
        } else if item.attachment != nil {
            Text(L.t("error.invalidImage")).font(.caption).foregroundStyle(Theme.muted)
        } else if spotlight {
            Image(item.kind == .video && !Launch.demo ? "VideoCover" : "BookmarkSun").resizable().scaledToFit()
                .frame(height: 138).frame(maxWidth: .infinity).padding(11)
                .background(LinearGradient(colors: [Theme.sage.opacity(0.25), Theme.apricot.opacity(0.22)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 13)).accessibilityHidden(true)
        }
    }
}

private struct TodayStack: View {
    @ObservedObject var model: AppModel
    let items: [Item]

    var body: some View {
        ZStack {
            ForEach(Array(items.enumerated().reversed()), id: \.element.id) { index, item in
                card(item)
                    .rotationEffect(.degrees(Double(index) * 6 - Double(items.count - 1) * 3))
                    .offset(x: CGFloat(index) * 9, y: CGFloat(index) * -4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(items.map(\.title).filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityIdentifier("today.stack")
    }

    @ViewBuilder private func card(_ item: Item) -> some View {
        let tone = Theme.tone(model.state.group(item))
        if let url = model.repository?.attachmentURL(item.attachment),
           let image = UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 240, height: 240)) {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: 92, height: 108).clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white, lineWidth: 3) }
                .shadow(color: Theme.ink.opacity(0.18), radius: 5, x: 0, y: 3)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Image(systemName: icon(item.kind)).font(.caption2.bold())
                    Text(item.source).font(.caption2.bold()).lineLimit(1)
                }.foregroundStyle(tone)
                Text(item.title.isEmpty ? L.t("kind." + item.kind.rawValue) : item.title)
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(4)
                Spacer(minLength: 0)
                Capsule().fill(tone.opacity(0.55)).frame(width: 34, height: 4)
            }
            .padding(9).frame(width: 92, height: 108, alignment: .topLeading)
            .background(.white, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(tone.opacity(0.35)) }
            .shadow(color: Theme.ink.opacity(0.14), radius: 5, x: 0, y: 3)
        }
    }

    private func icon(_ kind: SaveKind) -> String {
        switch kind {
        case .link: "link"
        case .image: "photo"
        case .text: "text.quote"
        case .video: "play.rectangle"
        case .file: "doc"
        }
    }
}
