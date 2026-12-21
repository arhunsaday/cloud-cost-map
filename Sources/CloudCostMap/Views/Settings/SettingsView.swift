import CloudCostCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            MenuBarSettings().tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }
            AlertSettings().tabItem { Label("Alerts", systemImage: "bell.badge") }
            AccountsSettings().tabItem { Label("Accounts", systemImage: "person.2") }
            ProjectSettings().tabItem { Label("Projects", systemImage: "folder") }
            EnvironmentSettings().tabItem { Label("Environments", systemImage: "square.stack.3d.up") }
            PricingSettings().tabItem { Label("Pricing", systemImage: "tag") }
        }
        .frame(width: 600, height: 470)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Picker("Display currency", selection: Binding(get: { preferences.displayCurrency }, set: { model.setDisplayCurrency($0) })) {
                    ForEach(model.availableCurrencies, id: \.self) { Text($0).tag($0) }
                }
                Picker("Forecast pace", selection: $preferences.forecastPaceDays) {
                    Text("Whole month so far").tag(0)
                    Text("Last 3 days").tag(3)
                    Text("Last 7 days").tag(7)
                    Text("Last 14 days").tag(14)
                }
            } header: {
                Text("Money")
            } footer: {
                Text(currencyFooter).font(.caption).foregroundStyle(.secondary)
            }
            Section("Data") {
                Stepper("History: \(preferences.monthsToLoad) months", value: $preferences.monthsToLoad, in: 1...12)
                Picker("Refresh automatically", selection: $preferences.refreshIntervalHours) {
                    Text("Never").tag(0)
                    Text("Every hour").tag(1)
                    Text("Every 6 hours").tag(6)
                    Text("Every day").tag(24)
                }
            }
            Section("Display") {
                Stepper("Sunburst rings: \(preferences.sunburstRings)", value: $preferences.sunburstRings, in: 2...5)
                Picker("Default chart", selection: $preferences.chartStyle) {
                    ForEach(ChartStyle.allCases) { Text($0.title).tag($0) }
                }
            }
            Section {
                LabeledContent("Data folder") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Storage.shared.directory]) }
                }
            } footer: {
                Text("Reports are cached there so the app opens instantly and works offline. Secrets stay in the Keychain or your CLI config.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private extension GeneralSettings {
    var currencyFooter: String {
        let rates = model.rates.map { "ECB reference rates of \($0.date)." } ?? "Exchange rates load on the next refresh."
        return "Every amount is converted, and budgets are typed, in the display currency. \(rates) The pace applies to providers that report daily costs; the others use the whole month."
    }
}

private struct MenuBarSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Toggle("Show spend in the menu bar", isOn: $preferences.showsMenuBarExtra)
            Group {
                Section {
                    Picker("Icon", selection: $preferences.menuBarIcon) {
                        ForEach(MenuBarIcon.allCases) { icon in
                            if let symbol = icon.symbol {
                                Label(icon.title, systemImage: symbol).tag(icon)
                            } else {
                                Text(icon.title).tag(icon)
                            }
                        }
                    }
                    Picker("Value", selection: $preferences.menuBarValue) {
                        ForEach(MenuBarValue.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Covering", selection: $preferences.menuBarScope) {
                        Text("All accounts").tag("all")
                        if !model.accounts.isEmpty {
                            Section("Accounts") {
                                ForEach(model.accounts) { Text($0.name).tag("account:\($0.id.uuidString)") }
                            }
                        }
                        if !model.projects.isEmpty {
                            Section("Projects") {
                                ForEach(model.projects) { Text($0.name).tag("project:\($0.id)") }
                            }
                        }
                    }
                    LabeledContent("Now showing") {
                        Text(model.menuBarText(preferences.menuBarValue, scope: model.menuBarScope) ?? "Icon only")
                            .monospacedDigit()
                    }
                } footer: {
                    Text("Today and Yesterday need daily costs (OpenAI, Vercel, Cloudflare, Upstash) and are not available for projects. With nothing to show, the menu bar shows the icon alone (the pie chart if the icon is None).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Picker("List", selection: $preferences.menuBarListsProjects) {
                        Text("Accounts").tag(false)
                        Text("Projects").tag(true)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Window")
                }
            }
            .disabled(!preferences.showsMenuBarExtra)
        }
        .formStyle(.grouped)
    }
}

private struct AlertSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Toggle("Notify me", isOn: Binding(get: { preferences.alertsEnabled },
                                                  set: { on in Task { await model.setAlertsEnabled(on) } }))
                    .disabled(!model.canNotify)
            } footer: {
                Text(model.canNotify
                     ? "Checked after every refresh, while the app runs. Each alert is sent once. Set budgets on accounts and projects."
                     : "Notifications need the bundled app (make run); they are off when running with swift run.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Budgets") {
                ForEach([50, 80, 90, 100], id: \.self) { threshold in
                    Toggle("\(threshold) % spent", isOn: Binding(
                        get: { preferences.alertRules.budgetThresholds.contains(threshold) },
                        set: { on in
                            preferences.alertRules.budgetThresholds.removeAll { $0 == threshold }
                            if on { preferences.alertRules.budgetThresholds.append(threshold) }
                        }))
                }
                Toggle("Forecast goes over budget", isOn: $preferences.alertRules.forecastOverBudget)
            }
            Section {
                Picker("A day costs", selection: $preferences.alertRules.spikeMultiplier) {
                    Text("Off").tag(0.0)
                    Text("2× the usual").tag(2.0)
                    Text("3× the usual").tag(3.0)
                    Text("5× the usual").tag(5.0)
                }
                TextField("And at least (\(model.displayCurrency))", value: $preferences.alertRules.spikeMinimum, format: .number)
                Stepper("Usual: median of \(preferences.alertRules.spikeLookbackDays) days", value: $preferences.alertRules.spikeLookbackDays, in: 7...30)
            } header: {
                Text("Spikes")
            } footer: {
                Text("For accounts that report daily costs (OpenAI, Vercel, Cloudflare, Upstash), once a day is complete.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: preferences.alertRules) { model.evaluateAlerts() }
    }
}

private struct ProjectSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var editing: SideProject?

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(model.projects) { project in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(project.name)
                            Text(project.keywords.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let budget = model.budget(project) {
                            Text("Budget \(budget.money(model.displayCurrency))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(project.id)
                }
                .onMove { model.moveProjects(from: $0, to: $1) }
            }
            Divider()
            HStack(spacing: 0) {
                Button { editing = SideProject(name: "") } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                Button { if let selection { model.removeProject(selection) } } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .disabled(selection == nil)
                Spacer()
                Button("Edit…") { editing = model.projects.first { $0.id == selection } }
                    .disabled(selection == nil)
            }
            .buttonStyle(.borderless)
            .padding(8)
            Text("A provider project joins the first project whose keywords it contains, unless it was assigned by hand in the Projects view.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .sheet(item: $editing) { ProjectEditor(project: $0) }
    }
}

private struct PricingSettings: View {
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                price("vCPU per month", $preferences.pricing.railway.vcpuPerMonth)
                price("Memory, GB per month", $preferences.pricing.railway.memoryGBPerMonth)
                price("Volume, GB per month", $preferences.pricing.railway.volumeGBPerMonth)
                price("Backups, GB per month", $preferences.pricing.railway.backupGBPerMonth)
                price("Egress per GB", $preferences.pricing.railway.egressPerGB)
                price("Hobby plan", $preferences.pricing.railway.hobbyPlan)
                price("Pro plan", $preferences.pricing.railway.proPlan)
            } header: {
                Text("Railway")
            } footer: {
                Text("Railway reports usage, not cost. Plans include the same amount of usage as their fee.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                price("Pro plan", $preferences.pricing.supabase.proPlan)
                price("Team plan", $preferences.pricing.supabase.teamPlan)
                price("Compute credit", $preferences.pricing.supabase.computeCredit)
                price("Micro compute per hour", $preferences.pricing.supabase.microComputeHourly)
            } header: {
                Text("Supabase")
            } footer: {
                Text("Add-ons report their own prices. Changes apply on the next refresh.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                price("Compute per CU-hour, Launch", $preferences.pricing.neon.launchComputePerCUHour)
                price("Compute per CU-hour, Scale", $preferences.pricing.neon.scaleComputePerCUHour)
                price("Storage, GB per month", $preferences.pricing.neon.storagePerGBMonth)
                price("Instant restore, GB per month", $preferences.pricing.neon.instantRestorePerGBMonth)
                price("Snapshots, GB per month", $preferences.pricing.neon.snapshotsPerGBMonth)
                price("Public transfer per GB", $preferences.pricing.neon.publicTransferPerGB)
                price("Private transfer per GB", $preferences.pricing.neon.privateTransferPerGB)
                price("Extra branch per month", $preferences.pricing.neon.extraBranchPerMonth)
            } header: {
                Text("Neon")
            } footer: {
                Text("Neon reports usage, not cost. The first 500 GB of public transfer per project are free.").font(.caption).foregroundStyle(.secondary)
            }
            Button("Restore Defaults") { preferences.pricing = .default }
        }
        .formStyle(.grouped)
    }

    private func price(_ label: String, _ value: Binding<Double>) -> some View {
        TextField("\(label) (USD)", value: value, format: .number.precision(.fractionLength(0...5)))
    }
}

private struct AccountsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(model.accounts) { account in
                    HStack(spacing: 10) {
                        ProviderBadge(kind: account.provider, size: 22)
                        VStack(alignment: .leading) {
                            Text(account.name)
                            Text(account.credentialSource.label).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let budget = model.budget(account) {
                            Text("Budget \(budget.money(model.displayCurrency))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(account.id)
                }
                .onMove { model.moveAccounts(from: $0, to: $1) }
            }
            Divider()
            HStack(spacing: 0) {
                Button { model.isAddingAccount = true } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                Button { if let selection { model.remove(selection) } } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .disabled(selection == nil)
                Spacer()
                Button("Edit…") { model.editingAccount = selection.flatMap(model.account) }
                    .disabled(selection == nil)
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
        .padding()
    }
}

private struct EnvironmentSettings: View {
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        VStack(alignment: .leading, spacing: 10) {
            Text("Resources are put in the first environment whose keyword appears as a whole word in their name or tags (api-**dev**-1). Production is checked last.")
                .font(.callout).foregroundStyle(.secondary)
            Table($preferences.environments.environments) {
                TableColumn("Name") { $env in TextField("Name", text: $env.name).labelsHidden() }
                    .width(120)
                TableColumn("Keywords") { $env in
                    TextField("Keywords", text: Binding(get: { env.keywords.joined(separator: ", ") },
                                                        set: { env.keywords = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }))
                        .labelsHidden()
                }
                TableColumn("Production") { $env in Toggle("", isOn: $env.isProduction).labelsHidden() }
                    .width(76)
            }
            HStack {
                Button("Add Environment") {
                    preferences.environments.environments.append(.init(id: UUID().uuidString.prefix(8).lowercased(), name: "New", keywords: []))
                }
                Button("Remove Last") { _ = preferences.environments.environments.popLast() }
                    .disabled(preferences.environments.environments.isEmpty)
                Spacer()
                Button("Restore Defaults") { preferences.environments = .default }
            }
            Text("Changes apply on the next refresh.").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
    }
}
