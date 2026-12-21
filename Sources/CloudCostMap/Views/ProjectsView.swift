import Charts
import CloudCostCore
import SwiftUI

/// Side projects across every provider: what each costs, and which provider
/// projects make it up.
struct ProjectsView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: SideProject?
    @State private var hoveredID: String?

    private struct Point: Identifiable {
        var id: String { project + period.code }
        let project: String
        let period: BillingPeriod
        let amount: Double
    }

    var body: some View {
        let rollup = model.rollup()
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                stats(rollup)
                if rollup.root.cost > 0 {
                    card("Where it goes") {
                        TreemapView(focus: rollup.root, total: rollup.root.cost, currency: model.displayCurrency, selectedID: nil,
                                    highlighted: [], hoveredID: $hoveredID, onActivate: { _ in })
                            .frame(height: 260)
                    }
                    card("Monthly spend by project") {
                        Chart(history) { p in
                            BarMark(x: .value("Month", p.period.start(), unit: .month), y: .value("Cost", p.amount))
                                .foregroundStyle(by: .value("Project", p.project))
                                .cornerRadius(2)
                        }
                        .chartXAxis { AxisMarks(values: .stride(by: .month)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated)) } }
                        .chartLegend(position: .bottom, alignment: .leading)
                        .frame(height: 200)
                    }
                }
                if model.projects.isEmpty {
                    ContentUnavailableView {
                        Label("No side projects yet", systemImage: "folder.badge.plus")
                    } description: {
                        Text("A project gathers the Vercel, Railway, Supabase, OpenAI… projects whose name contains its keywords.")
                    } actions: {
                        Button("New Project…") { editing = SideProject(name: "") }
                    }
                }
                ForEach(model.projects) { project in
                    ProjectCard(project: project, rollup: rollup, onEdit: { editing = project })
                }
                let loose = rollup.items(in: nil)
                if !loose.isEmpty {
                    ProjectCard(project: nil, rollup: rollup, onEdit: {})
                }
                if !model.unconvertedAccounts().isEmpty {
                    Text("Left out until exchange rates load: \(model.unconvertedAccounts().map(\.name).joined(separator: ", ")).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .navigationTitle("Projects")
        .navigationSubtitle(model.period.title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                @Bindable var model = model
                Picker("Month", selection: $model.period) {
                    ForEach(model.periods.reversed()) { p in Text(p.title).tag(p) }
                }
                .pickerStyle(.menu)
                .frame(minWidth: 160)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { editing = SideProject(name: "") } label: { Label("New Project", systemImage: "plus") }
            }
        }
        .sheet(item: $editing) { project in ProjectEditor(project: project) }
    }

    private func stats(_ rollup: ProjectRollup) -> some View {
        let currency = model.displayCurrency
        let forecast = model.period.isCurrent()
            ? (model.projects.map(\.id) + [ProjectRollup.unassigned]).reduce(0.0) { $0 + (model.forecast(of: $1, in: rollup) ?? rollup.cost(of: $1)) }
            : nil
        return HStack(spacing: 12) {
            StatCard(title: model.period.isCurrent() ? "To date" : "Spent", value: rollup.root.cost.money(currency), footnote: model.period.title)
            if let forecast { StatCard(title: "Forecast", value: forecast.money(currency), footnote: "end of \(model.period.shortTitle)") }
            StatCard(title: "Projects", value: "\(model.projects.count)",
                     footnote: "\(rollup.items.filter { $0.projectID != nil }.count) provider projects")
            StatCard(title: "Unassigned", value: rollup.cost(of: ProjectRollup.unassigned).money(currency),
                     footnote: "\(rollup.items(in: nil).count) provider projects")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var history: [Point] {
        model.periods.flatMap { period in
            let rollup = model.rollup(period)
            return rollup.root.children.map { Point(project: $0.name, period: period, amount: $0.cost) }
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content()
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// One side project, or the unassigned provider projects when `project` is nil.
private struct ProjectCard: View {
    @Environment(AppModel.self) private var model
    let project: SideProject?
    let rollup: ProjectRollup
    let onEdit: () -> Void
    @State private var removing = false

    var body: some View {
        let id = project?.id ?? ProjectRollup.unassigned
        let items = rollup.items(in: project?.id)
        let cost = rollup.cost(of: id)
        let currency = model.displayCurrency
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(project?.name ?? "Unassigned").font(.headline)
                if let project, !project.keywords.isEmpty {
                    Text(project.keywords.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let project, let budget = model.budget(project) {
                    let projected = model.period.isCurrent() ? model.forecast(of: id, in: rollup) ?? cost : cost
                    Gauge(value: min(cost / budget, 1)) { EmptyView() }
                        .gaugeStyle(.accessoryCircularCapacity)
                        .tint(projected > budget ? .red : .accentColor)
                        .scaleEffect(0.5)
                        .frame(width: 26, height: 26)
                        .help("\(Int(cost / budget * 100))% of \(budget.money(currency)) budget")
                }
                VStack(alignment: .trailing, spacing: 1) {
                    Text(cost.money(currency)).font(.body.monospacedDigit().weight(.semibold))
                    if model.period.isCurrent(), let forecast = model.forecast(of: id, in: rollup) {
                        Text("→ \(forecast.money(currency))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if project != nil {
                    Menu {
                        Button("Edit…", action: onEdit)
                        Button("Show in Menu Bar") {
                            model.preferences.menuBarScope = "project:\(id)"
                        }
                        Divider()
                        Button("Delete…", role: .destructive) { removing = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            if items.isEmpty {
                Text("Nothing matches yet. Add keywords, or assign provider projects from Unassigned.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                HStack(spacing: 10) {
                    ProviderBadge(kind: item.account.provider, size: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.node.name).lineLimit(1)
                        Text(item.account.name + (item.isAssigned ? " · assigned" : "")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShareBar(value: cost > 0 ? item.node.cost / cost : 0, color: Palette.provider(item.account.provider))
                        .frame(width: 110)
                    Text(item.node.cost.money(currency)).monospacedDigit().frame(width: 90, alignment: .trailing)
                    Menu {
                        ForEach(model.projects.filter { $0.id != project?.id }) { p in
                            Button(p.name) { model.assign(item.key, to: p.id) }
                        }
                        if item.isAssigned {
                            Divider()
                            Button("Match by Keywords Again") { model.assign(item.key, to: nil) }
                        }
                    } label: {
                        Image(systemName: "arrow.right.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(model.projects.filter { $0.id != project?.id }.isEmpty && !item.isAssigned)
                    .help(project == nil ? "Assign to a project" : "Move to another project")
                }
                .contentShape(Rectangle())
                .onTapGesture { model.selection = .account(item.account.id) }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .confirmationDialog("Delete “\(project?.name ?? "")”?", isPresented: $removing) {
            Button("Delete Project", role: .destructive) { if let id = project?.id { model.removeProject(id) } }
        } message: {
            Text("Its provider projects go back to Unassigned. Accounts and costs are untouched.")
        }
    }
}

/// Name, keywords and budget of a side project.
struct ProjectEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let project: SideProject

    @State private var name = ""
    @State private var keywords = ""
    @State private var budget = ""
    @State private var accounts: Set<UUID> = []

    var body: some View {
        let isNew = !model.projects.contains { $0.id == project.id }
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $name, prompt: Text("e.g. My SaaS"))
                    .onChange(of: name) { old, new in
                        if keywords.isEmpty || keywords == old.lowercased() { keywords = new.lowercased() }
                    }
                Section {
                    TextField("Keywords", text: $keywords, prompt: Text("saas, mysaas"))
                } footer: {
                    Text(matchSummary).font(.caption).foregroundStyle(.secondary)
                }
                TextField("Monthly budget (\(model.displayCurrency))", text: $budget, prompt: Text("Optional"))
                Section("Whole accounts") {
                    ForEach(model.accounts) { account in
                        Toggle(isOn: Binding(get: { accounts.contains(account.id) },
                                             set: { if $0 { accounts.insert(account.id) } else { accounts.remove(account.id) } })) {
                            HStack(spacing: 8) {
                                ProviderBadge(kind: account.provider, size: 18)
                                Text(account.name)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 440)
        .onAppear {
            name = project.name
            keywords = project.keywords.joined(separator: ", ")
            budget = project.monthlyBudget.map { String(Int($0.amount)) } ?? ""
            accounts = Set(model.accounts.map(\.id).filter { project.items.contains($0.uuidString) })
        }
    }

    private var draft: SideProject {
        var p = project
        p.name = name.trimmingCharacters(in: .whitespaces)
        p.keywords = keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        p.monthlyBudget = Double(budget.replacingOccurrences(of: ",", with: ".").filter { $0.isNumber || $0 == "." })
            .map { Money($0, model.displayCurrency) }
        let accountKeys = Set(model.accounts.map(\.id.uuidString))
        p.items = p.items.filter { !accountKeys.contains($0) } + accounts.map(\.uuidString).sorted()
        return p
    }

    private var matchSummary: String {
        let others = model.projects.filter { $0.id != project.id }
        let rollup = ProjectRollup(projects: others + [draft], reports: model.accounts.compactMap { a in model.report(a.id).map { (a, $0) } })
        let names = rollup.items(in: project.id).map(\.node.name)
        return names.isEmpty
            ? "Provider projects whose name contains one of these words, as a whole word, join this project."
            : "Matches \(names.prefix(6).joined(separator: ", "))\(names.count > 6 ? "…" : "")."
    }

    private func save() {
        model.save(draft)
        dismiss()
    }
}
