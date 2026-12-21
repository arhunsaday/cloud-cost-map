import CloudCostCore
import SwiftUI

/// The value chosen in Settings → Menu Bar, after the chosen icon.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let symbol = model.preferences.menuBarIcon.symbol
        if let text = model.menuBarText(model.preferences.menuBarValue, scope: model.menuBarScope) {
            if let symbol {
                // The status item centers a Label's symbol apart from its title and drops a symbol
                // inlined in Text, so both are drawn as one template image on a shared baseline.
                Image(nsImage: Self.image(Text("\(Image(systemName: symbol)) \(text)")))
                    .accessibilityLabel(text)
            } else {
                Text(text)
            }
        } else {
            Image(systemName: symbol ?? MenuBarIcon.pie.symbol!)
        }
    }

    private static func image(_ text: Text) -> NSImage {
        let renderer = ImageRenderer(content: text.font(Font(NSFont.menuBarFont(ofSize: 0))))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var preferences = model.preferences
        let current = BillingPeriod.current()
        let currency = model.displayCurrency
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Spend this month").font(.headline)
                Spacer()
                Text(current.title).font(.caption).foregroundStyle(.secondary)
            }
            if let total = model.menuBarText(.monthToDate, scope: .all) {
                HStack(alignment: .firstTextBaseline) {
                    Text(total).font(.title2.weight(.semibold).monospacedDigit())
                    if let forecast = model.menuBarText(.forecast, scope: .all) {
                        Text("→ \(forecast)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let today = model.menuBarText(.today, scope: .all) {
                        Text("today \(today)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            Picker("Show", selection: $preferences.menuBarListsProjects) {
                Text("Accounts").tag(false)
                Text("Projects").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if preferences.menuBarListsProjects {
                projectRows(current: current, currency: currency)
            } else {
                accountRows(current: current, currency: currency)
            }
            Divider()
            HStack {
                Button("Open Cloud Cost Map") { open() }
                Spacer()
                Button {
                    Task { await model.refreshAll() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh all accounts")
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .help("Settings")
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }
                .help("Quit")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 320)
    }

    @ViewBuilder private func accountRows(current: BillingPeriod, currency: String) -> some View {
        if model.accounts.isEmpty {
            Text("No accounts yet.").foregroundStyle(.secondary)
        }
        ForEach(model.accounts) { account in
            let r = model.report(account.id, current)
            row(badge: account.provider, name: account.name,
                detail: r.flatMap { model.forecast($0) }.map { "Forecast \($0.money(r!.currency))" },
                amount: r.map { $0.billed.money($0.currency) },
                over: r.map { (model.forecast($0) ?? $0.billed) > (model.budget(account) ?? .infinity) } ?? false,
                loading: model.status[account.id]?.isLoading == true) {
                model.selection = .account(account.id)
                open()
            }
        }
    }

    @ViewBuilder private func projectRows(current: BillingPeriod, currency: String) -> some View {
        let rollup = model.rollup(current)
        if model.projects.isEmpty {
            Text("No side projects yet. Create them in the Projects view.").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(model.projects.map(\.id) + [ProjectRollup.unassigned], id: \.self) { id in
            let project = model.projects.first { $0.id == id }
            let cost = rollup.cost(of: id)
            if project != nil || cost > 0 {
                let forecast = model.forecast(of: id, in: rollup)
                row(badge: nil, name: project?.name ?? "Unassigned",
                    detail: forecast.map { "Forecast \($0.money(currency))" },
                    amount: cost.money(currency),
                    over: project.flatMap { model.budget($0) }.map { (forecast ?? cost) > $0 } ?? false,
                    loading: false) {
                    model.selection = .projects
                    open()
                }
            }
        }
    }

    private func row(badge: ProviderKind?, name: String, detail: String?, amount: String?, over: Bool, loading: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let badge {
                    ProviderBadge(kind: badge, size: 20)
                } else {
                    Image(systemName: "folder.fill").foregroundStyle(.secondary).frame(width: 20)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).lineLimit(1)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if loading {
                    ProgressView().controlSize(.mini)
                } else if let amount {
                    Text(amount).monospacedDigit().foregroundStyle(over ? .red : .primary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func open() {
        model.period = .current()
        openWindow(id: "main")
        NSApp.activate()
    }
}
