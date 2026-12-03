import SwiftUI

struct RuleView: View {
    @ObservedObject var model: AppModel
    @FocusState private var codeFocused: Bool
    @State private var code = ""
    @State private var incoming: [GroupRule]?
    @State private var editing = false
    @State private var group = ""
    @State private var domain = ""
    @State private var selected = Set<String>()

    var body: some View {
        PageScroll(title: L.t("rules.title"), id: "rules.title", model: model) {
            Text(L.t("rules.hint")).font(.subheadline).foregroundStyle(Theme.muted)
            if self.model.state.rules.isEmpty {
                Text(L.t("rules.empty")).font(.subheadline).foregroundStyle(Theme.muted)
            }
            ForEach(self.model.state.rules, id: \.domain) { rule in
                MenuRow(title: Theme.title(rule.group), subtitle: rule.domain,
                        icon: self.selected.contains(rule.domain) ? "checkmark.circle.fill" : "circle",
                        id: "rules.select." + rule.domain) {
                    if self.selected.contains(rule.domain) { self.selected.remove(rule.domain) }
                    else { self.selected.insert(rule.domain) }
                }
            }
            self.exportRules
            ActionButton(title: L.t("rules.create"), icon: "plus", id: "rules.create") {
                if self.model.gate(.customGroup) { self.editing.toggle() }
            }
            if self.editing { self.editor }
            Divider().padding(.vertical, 2)
            SectionHeading(title: L.t("rules.import"))
            TextField("REV1:", text: self.$code)
                .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                .textInputAutocapitalization(.never).autocorrectionDisabled().focused(self.$codeFocused)
                .accessibilityLabel(L.t("rules.code")).accessibilityIdentifier("rules.code")
            HStack {
                PasteButton(payloadType: String.self) { values in
                    self.code = values.first ?? ""
                    self.incoming = nil
                }.tint(Theme.ink).frame(minHeight: 44).accessibilityIdentifier("rules.paste")
                ActionButton(title: L.t("rules.preview"), icon: "eye", id: "rules.preview", compact: true, filled: true) {
                    self.preview()
                }.disabled(self.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let incoming = self.incoming { self.incomingPanel(incoming) }
        }
        .onChange(of: code) { _, _ in self.incoming = nil }
    }

    @ViewBuilder private var exportRules: some View {
        let rules = model.state.rules.filter { self.selected.contains($0.domain) }
        if !rules.isEmpty {
            if let value = try? RuleCode.encode(rules) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L.t("rules.outgoing")).font(.headline)
                    Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .accessibilityIdentifier("rules.outgoing")
                    ShareLink(item: value, message: Text(ShareText.caption)) {
                        Label(L.t("rules.share"), systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                            .background(Theme.apricot.opacity(0.2), in: RoundedRectangle(cornerRadius: 13))
                            .contentShape(Rectangle())
                    }.accessibilityIdentifier("rules.share")
                }
            } else {
                Text(L.t("rules.tooLong")).font(.footnote).foregroundStyle(Theme.muted)
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L.t("rules.groupName"), text: $group).textFieldStyle(.roundedBorder).accessibilityIdentifier("rules.name")
            TextField(L.t("rules.optionalDomain"), text: $domain).textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("rules.domain")
            ActionButton(title: L.t("action.save"), icon: "checkmark", id: "rules.save", compact: true, filled: true) {
                let name = self.group.trimmingCharacters(in: .whitespacesAndNewlines)
                let host = self.domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard RuleCode.nameValid(name), BuiltIn(rawValue: name) == nil,
                      host.isEmpty || RuleCode.domainValid(host) else {
                    self.model.notice = RevisitError.invalidCode.message
                    return
                }
                if host.isEmpty {
                    if self.model.createGroup(name) { self.editing = false }
                } else {
                    self.incoming = [GroupRule(group: name, domain: host)]
                    self.editing = false
                }
            }
        }
    }

    private func preview() {
        codeFocused = false
        do { incoming = try RuleCode.decode(code) }
        catch { incoming = nil; model.notice = RevisitError.invalidCode.message }
    }

    private func incomingPanel(_ rules: [GroupRule]) -> some View {
        let conflicts = rules.contains { candidate in
            self.model.state.rules.contains { $0.domain == candidate.domain && $0.group != candidate.group }
        }
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: L.t("rules.preview"))
            ForEach(rules, id: \.domain) { rule in
                Text(Theme.title(rule.group) + " · " + rule.domain).font(.subheadline)
            }
            if conflicts {
                Text(L.t("rules.conflict")).font(.footnote).foregroundStyle(Theme.muted)
                ActionButton(title: L.t("rules.keep"), icon: "folder", id: "rules.keep", compact: true) {
                    self.apply(rules, replace: false)
                }
            }
            ActionButton(title: L.t(conflicts ? "rules.replace" : "rules.apply"), icon: "checkmark",
                         id: "rules.apply", compact: true, filled: true) {
                self.apply(rules, replace: true)
            }
            ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "rules.cancel", compact: true) {
                self.incoming = nil
            }
        }
        .padding(12).paperCard().accessibilityElement(children: .contain).accessibilityIdentifier("rules.previewPanel")
    }

    private func apply(_ rules: [GroupRule], replace: Bool) {
        let changes = replace ? rules : rules.filter { rule in !self.model.state.rules.contains { $0.domain == rule.domain } }
        if model.saveRules(changes, replace: replace) {
            incoming = nil
            code = ""
            model.notice = L.t("rules.applied")
        } else if model.modal == nil && model.notice == nil {
            model.notice = L.t("transfer.noChanges")
        }
    }
}
