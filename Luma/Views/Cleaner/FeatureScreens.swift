import SwiftUI
import LumaApps
import LumaCleanup
import LumaCore
import LumaSupport
import LumaStartup
import LumaUI

struct CleanerView: View {
    @Bindable var model: CleanerViewModel
    var developerMode: Bool = false
    @State private var searchText = ""

    private var accent: Color { developerMode ? LumaTheme.cpu : LumaTheme.storage }
    private var headerSymbol: String {
        developerMode ? "chevron.left.forwardslash.chevron.right" : "trash"
    }

    private var displayedRules: [any CleanupRule] {
        model.rules
    }

    private var filteredRules: [any CleanupRule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return displayedRules }
        return displayedRules.filter {
            LumaL10n.string($0.title).localizedStandardContains(query)
                || LumaL10n.string($0.explanation).localizedStandardContains(query)
                || LumaL10n.string($0.category).localizedStandardContains(query)
        }
    }

    private var ruleSections: [RuleSection] {
        let order = ["General", "Browsers", "Developer"]
        let grouped = Dictionary(grouping: filteredRules, by: \.category)
        var seen = Set<String>()
        var sections: [RuleSection] = []
        for category in order + grouped.keys.sorted() {
            guard seen.insert(category).inserted, let rules = grouped[category], !rules.isEmpty else { continue }
            sections.append(RuleSection(title: category, symbol: sectionSymbol(category), rules: rules))
        }
        return sections
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                searchField
                if ruleSections.isEmpty {
                    ContentUnavailableView(
                        LumaL10n.string("No matching rules"),
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    ForEach(ruleSections) { section in
                        ruleSection(section)
                    }
                }
                if !model.results.isEmpty {
                    resultsSection
                }
            }
            .padding(20)
            .frame(maxWidth: 920)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(developerMode ? LumaL10n.string("Developer") : LumaL10n.string("Cleaner"))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionBar
        }
        .confirmationDialog(
            LumaL10n.string("Move selected items to Trash?"),
            isPresented: $model.showConfirm,
            titleVisibility: .visible
        ) {
            Button(LumaL10n.string("Move to Trash"), role: .destructive) {
                Task { await model.run(mode: .trash) }
            }
            Button(LumaL10n.string("Cancel"), role: .cancel) {}
        } message: {
            let totals = model.selectedTotals
            if model.didEstimate, totals.rulesWithEstimate > 0 {
                Text(LumaL10n.format(
                    "About to free %@ · %@",
                    ByteFormatters.string(for: totals.bytes),
                    LumaL10n.itemCountLabel(totals.items)
                ))
            } else {
                Text(LumaL10n.string("You can restore from Trash. Permanent delete is not used by default."))
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: headerSymbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(width: 44, height: 44)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(developerMode ? LumaL10n.string("Developer") : LumaL10n.string("Cleaner"))
                        .font(.title3.weight(.semibold))
                    Text(developerMode
                         ? LumaL10n.string("Each developer cache is optional. Preview with Dry Run before moving to Trash.")
                         : LumaL10n.string("Allowlisted cleanups only. Default action moves to Trash so you can Undo from Finder."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                allToggle
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { summaryBadges }
                VStack(alignment: .leading, spacing: 8) { summaryBadges }
            }
        }
        .padding(18)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius)
                .strokeBorder(accent.opacity(0.18), lineWidth: 1)
        }
    }

    private var availableRuleIDs: [String] {
        displayedRules.filter(\.isAvailable).map(\.id)
    }

    private var allRulesOn: Bool {
        let ids = availableRuleIDs
        return !ids.isEmpty && ids.allSatisfy { model.selected.contains($0) }
    }

    private var allToggle: some View {
        HStack(spacing: 8) {
            if model.isWorking {
                ProgressView().controlSize(.small)
            }
            Text(LumaL10n.string(allRulesOn ? "Turn all off" : "Turn all on"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Toggle(LumaL10n.string(allRulesOn ? "Turn all off" : "Turn all on"), isOn: Binding(
                get: { allRulesOn },
                set: { on in
                    if on {
                        model.selected.formUnion(availableRuleIDs)
                    } else {
                        model.selected.subtract(availableRuleIDs)
                    }
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(accent)
            .labelsHidden()
            .disabled(availableRuleIDs.isEmpty || model.isWorking)
            .accessibilityIdentifier(developerMode ? "developer.selectAll" : "cleaner.selectAll")
        }
    }

    @ViewBuilder private var summaryBadges: some View {
        badge(LumaL10n.format("%lld selected", Int64(model.selected.count)), color: accent)
        let totals = model.selectedTotals
        if totals.rulesWithEstimate > 0 {
            badge(ByteFormatters.string(for: totals.bytes), color: LumaTheme.storage)
        }
        badge(LumaL10n.itemCountLabel(displayedRules.count), color: .secondary)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(LumaL10n.string("Search rules"), text: $searchText)
                .textFieldStyle(.plain)
                .accessibilityIdentifier(developerMode ? "developer.search" : "cleaner.search")
            if !searchText.isEmpty {
                Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(LumaL10n.string("Clear search"))
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func ruleSection(_ section: RuleSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(LumaL10n.string(section.title), systemImage: section.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(String(section.rules.count))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            VStack(spacing: 0) {
                ForEach(Array(section.rules.enumerated()), id: \.element.id) { index, rule in
                    ruleRow(rule)
                    if index < section.rules.count - 1 {
                        Divider().padding(.leading, 62)
                    }
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius)
                    .strokeBorder(.primary.opacity(0.06), lineWidth: 1)
            }
        }
    }

    private func ruleRow(_ rule: any CleanupRule) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: ruleSymbol(rule))
                .font(.title3)
                .foregroundStyle(rule.isAvailable ? accent : .secondary)
                .frame(width: 32, height: 32)
                .background((rule.isAvailable ? accent : Color.secondary).opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
                Text(LumaL10n.string(rule.title))
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                Text(LumaL10n.string(rule.explanation))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let reason = rule.unavailableReason, !rule.isAvailable {
                    Text(LumaL10n.string(reason))
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                if let estimate = model.estimates[rule.id] {
                    Text(LumaL10n.format(
                        "~%@ · %@",
                        ByteFormatters.string(for: estimate.estimatedBytes),
                        LumaL10n.itemCountLabel(estimate.itemCount)
                    ))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 8) {
                if rule.isAvailable {
                    badge(LumaL10n.string(rule.riskLevel.rawValue), color: riskColor(rule.riskLevel))
                } else {
                    badge(LumaL10n.string("Unavailable"), color: .secondary)
                }
                Toggle(LumaL10n.string(rule.title), isOn: Binding(
                    get: { model.selected.contains(rule.id) },
                    set: { on in
                        if on { model.selected.insert(rule.id) } else { model.selected.remove(rule.id) }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(accent)
                .labelsHidden()
                .disabled(!rule.isAvailable || model.isWorking)
                .accessibilityIdentifier("cleaner.toggle.\(rule.id)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .opacity(rule.isAvailable ? 1 : 0.72)
    }

    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(LumaL10n.string("Last results"), systemImage: "checkmark.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(Array(model.results.enumerated()), id: \.offset) { index, result in
                    resultRow(result)
                    if index < model.results.count - 1 {
                        Divider().padding(.leading, 62)
                    }
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius)
                    .strokeBorder(.primary.opacity(0.06), lineWidth: 1)
            }
        }
    }

    private func resultRow(_ result: CleanupResult) -> some View {
        let title = model.rules.first { $0.id == result.ruleID }?.title ?? result.ruleID
        return HStack(spacing: 14) {
            Image(systemName: result.failedPaths.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.title3)
                .foregroundStyle(result.failedPaths.isEmpty ? LumaTheme.network : .orange)
                .frame(width: 32, height: 32)
                .background((result.failedPaths.isEmpty ? LumaTheme.network : Color.orange).opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                Text(LumaL10n.string(title))
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(LumaL10n.format(
                    "Estimated %@ → recovered %@",
                    ByteFormatters.string(for: result.estimatedBytes),
                    ByteFormatters.string(for: result.recoveredBytes)
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                if let failure = result.failedPaths.first {
                    Text(LumaL10n.string(failure))
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            badge(modeTitle(result.mode), color: modeColor(result.mode))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var actionBar: some View {
        let totals = model.selectedTotals
        let missing = model.selected.count - totals.rulesWithEstimate
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(LumaL10n.string("Selected total"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(LumaL10n.format("%lld selected", Int64(model.selected.count)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if totals.rulesWithEstimate > 0 {
                Text(LumaL10n.format(
                    "Will free about %@ · %@",
                    ByteFormatters.string(for: totals.bytes),
                    LumaL10n.itemCountLabel(totals.items)
                ))
                .font(.title3.monospacedDigit().weight(.semibold))
                if missing > 0 {
                    Text(LumaL10n.format("Run Estimate for %lld more selected rule(s).", Int64(missing)))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else if model.selected.isEmpty {
                Text(LumaL10n.string("Select rules, then tap Estimate."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(LumaL10n.string("Tap Estimate to calculate how much space the selection can free."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = model.errorMessage {
                Text(LumaL10n.string(error)).font(.caption).foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                Button(LumaL10n.string("Dry Run")) {
                    Task { await model.run(mode: .dryRun) }
                }
                .buttonStyle(.bordered)
                .disabled(model.selected.isEmpty || model.isWorking)
                Button(LumaL10n.string("Estimate")) {
                    Task { await model.estimateSelected() }
                }
                .buttonStyle(.bordered)
                .disabled(model.selected.isEmpty || model.isWorking)
                Spacer(minLength: 8)
                if model.isWorking {
                    ProgressView().controlSize(.small)
                }
                Button(LumaL10n.string("Move to Trash…")) {
                    model.pendingMode = .trash
                    model.showConfirm = true
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .disabled(model.selected.isEmpty || model.isWorking)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary)
        .overlay(alignment: .top) {
            Rectangle().fill(accent.opacity(0.22)).frame(height: 1)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.10), in: Capsule())
    }

    private func sectionSymbol(_ category: String) -> String {
        switch category {
        case "Browsers": "globe"
        case "Developer": "chevron.left.forwardslash.chevron.right"
        default: "tray.full"
        }
    }

    private func ruleSymbol(_ rule: any CleanupRule) -> String {
        let title = rule.title.lowercased()
        if title.contains("xcode") { return "hammer" }
        if title.contains("simulator") || title.contains("devicesupport") { return "iphone" }
        if title.contains("safari") || title.contains("chrome") || title.contains("firefox") { return "globe" }
        if title.contains("npm") || title.contains("pnpm") || title.contains("yarn") || title.contains("bun") { return "shippingbox" }
        if title.contains("homebrew") { return "mug" }
        if title.contains("gradle") || title.contains("android") { return "square.stack.3d.up" }
        if title.contains("swift") { return "swift" }
        if title.contains("cocoapods") { return "cube.box" }
        if title.contains("flutter") || title.contains("pub") { return "wind" }
        if title.contains("metro") || title.contains("watchman") { return "bolt.horizontal" }
        if title.contains("composer") || title.contains("laravel") { return "server.rack" }
        if title.contains("log") || title.contains("crash") { return "doc.text" }
        if title.contains("download") || title.contains("installer") { return "arrow.down.circle" }
        if title.contains("version") { return "square.stack" }
        if title.contains("cache") || title.contains("temporary") { return "internaldrive" }
        return sectionSymbol(rule.category)
    }

    private func modeTitle(_ mode: CleanupExecutionMode) -> String {
        switch mode {
        case .dryRun: LumaL10n.string("Dry Run")
        case .trash: LumaL10n.string("Move to Trash")
        case .delete: LumaL10n.string("Delete")
        }
    }

    private func modeColor(_ mode: CleanupExecutionMode) -> Color {
        switch mode {
        case .dryRun: .secondary
        case .trash: LumaTheme.storage
        case .delete: .red
        }
    }

    private func riskColor(_ level: CleanupRiskLevel) -> Color {
        switch level {
        case .safe: LumaTheme.network
        case .caution: LumaTheme.battery
        case .advanced: .red
        }
    }

    private struct RuleSection: Identifiable {
        var id: String { title }
        var title: String
        var symbol: String
        var rules: [any CleanupRule]
    }
}

struct AppsView: View {
    @Bindable var model: AppsViewModel
    @State private var confirm = false
    @State private var search = ""

    private var filteredApps: [InstalledApp] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return model.apps }
        return model.apps.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || ($0.bundleIdentifier?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        // Avoid nesting NavigationSplitView inside the main sidebar split — macOS often
        // collapses the inner list to empty width.
        HStack(spacing: 0) {
            appList
                .frame(minWidth: 260, idealWidth: 300, maxWidth: 360)
            Divider()
            appDetail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Apps")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.load() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(model.isLoading)
            }
        }
        .task { await model.load() }
    }

    @ViewBuilder
    private var appList: some View {
        VStack(spacing: 0) {
            TextField("Search apps", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(10)

            if model.isLoading && model.apps.isEmpty {
                ProgressView("Loading apps…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.errorMessage, model.apps.isEmpty {
                ContentUnavailableView {
                    Label("Couldn’t load apps", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { Task { await model.load() } }
                }
            } else if filteredApps.isEmpty {
                ContentUnavailableView(
                    "No apps found",
                    systemImage: "app.badge",
                    description: Text("Checked /Applications, ~/Applications, and /System/Applications.")
                )
            } else {
                if model.isMeasuringSizes || model.measuredAppsTotalBytes > 0 {
                    HStack {
                        if model.isMeasuringSizes {
                            ProgressView()
                                .controlSize(.small)
                            Text("Measuring app sizes…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.measuredAppsTotalBytes > 0 {
                            Text(LumaL10n.format(
                                "Measured %@",
                                ByteFormatters.string(for: model.measuredAppsTotalBytes)
                            ))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }

                List(filteredApps, selection: Binding(
                    get: { model.selected?.id },
                    set: { id in
                        if let app = model.apps.first(where: { $0.id == id }) {
                            Task { await model.select(app) }
                        }
                    }
                )) { app in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name)
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            Text(app.bundleIdentifier ?? app.bundleURL.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        appSizeLabel(for: app)
                    }
                    .tag(app.id)
                    .padding(.vertical, 2)
                }
                .listStyle(.sidebar)
            }
        }
    }

    @ViewBuilder
    private func appSizeLabel(for app: InstalledApp) -> some View {
        if let bytes = app.byteCount {
            Text(ByteFormatters.string(for: bytes))
                .font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
        } else if model.isMeasuringSizes {
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
        } else {
            Text("—")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private var appDetail: some View {
        if model.isLoading, model.selected != nil, model.report == nil {
            ProgressView("Scanning related files…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let report = model.report {
            let totals = model.selectedResidueTotals
            VStack(spacing: 0) {
                selectedResidueSummary(totals: totals, appName: report.app.name)

                List {
                    Section {
                        LabeledContent("App", value: report.app.name)
                        if let version = report.app.version {
                            LabeledContent("Version", value: version)
                        }
                        if let bid = report.app.bundleIdentifier {
                            LabeledContent("Bundle ID", value: bid)
                        }
                        if let bytes = report.app.byteCount {
                            LabeledContent("App size") {
                                Text(ByteFormatters.string(for: bytes))
                                    .monospacedDigit()
                            }
                        }
                        LabeledContent("Path", value: report.app.bundleURL.path)
                    }
                    Section("Related files — select what to remove") {
                        ForEach(report.items) { item in
                            Toggle(isOn: Binding(
                                get: { model.selectedResidue.contains(item.id) },
                                set: { on in
                                    if on { model.selectedResidue.insert(item.id) }
                                    else { model.selectedResidue.remove(item.id) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                                        Text(LocalizedStringKey(item.kind))
                                        Text(":")
                                        Text(item.url.lastPathComponent)
                                    }
                                    Text(item.url.path).font(.caption2).foregroundStyle(.secondary)
                                    Text(ByteFormatters.string(for: item.byteCount)).font(.caption.monospacedDigit())
                                }
                            }
                        }
                    }
                }
                HStack {
                    Button("Dry Run") {
                        Task { await model.performUninstall(mode: .dryRun) }
                    }
                    .disabled(model.selectedResidue.isEmpty)
                    Spacer()
                    Button("Move Selected to Trash…", role: .destructive) {
                        confirm = true
                    }
                    .disabled(model.selectedResidue.isEmpty)
                }
                .padding()
                if let error = model.errorMessage {
                    Text(LumaL10n.string(error))
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                }
                if let result = model.lastResult {
                    Text(LumaL10n.format(
                        "Last: recovered %@ (%@)",
                        ByteFormatters.string(for: result.recoveredBytes),
                        result.mode.rawValue
                    ))
                    .font(.caption)
                    .padding(.bottom)
                }
            }
            .confirmationDialog("Uninstall selected items?", isPresented: $confirm) {
                Button("Move to Trash", role: .destructive) {
                    Task { await model.performUninstall(mode: .trash) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(LumaL10n.format(
                    "About to free %@ · %@",
                    ByteFormatters.string(for: totals.bytes),
                    LumaL10n.itemCountLabel(totals.count)
                ))
            }
        } else {
            ContentUnavailableView(
                "Select an app",
                systemImage: "app.badge",
                description: Text("Review related files before removing anything.")
            )
        }
    }

    private func selectedResidueSummary(totals: (bytes: UInt64, count: Int), appName: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Selected total")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(appName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if totals.count > 0 {
                Text(LumaL10n.format(
                    "Will free about %@ · %@",
                    ByteFormatters.string(for: totals.bytes),
                    LumaL10n.itemCountLabel(totals.count)
                ))
                .font(.title3.monospacedDigit().weight(.semibold))
            } else {
                Text("Select related files to see how much will be removed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.background.secondary)
    }
}

struct StartupView: View {
    @Bindable var model: StartupViewModel
    @State private var searchText = ""
    @State private var pendingItem: StartupItem?
    @State private var pendingEnabled = false

    private var userItems: [StartupItem] { model.items.filter(\.isMutable) }
    private var systemItems: [StartupItem] { model.items.filter { !$0.isMutable && $0.kind != "LoginItem" } }
    private var isBusy: Bool { model.isLoading || model.updatingID != nil }

    private func matching(_ items: [StartupItem]) -> [StartupItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? items : items.filter { $0.label.localizedStandardContains(query) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(LumaL10n.string("Search startup items"), text: $searchText)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("startup.search")
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel(LumaL10n.string("Clear search"))
                            .accessibilityIdentifier("startup.clearSearch")
                    }
                }
                .padding(12)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))

                if !model.hasLoaded {
                    ProgressView().frame(maxWidth: .infinity).padding(32)
                } else if matching(userItems).isEmpty && matching(systemItems).isEmpty {
                    ContentUnavailableView(
                        LumaL10n.string(searchText.isEmpty ? "No startup items found" : "No matching startup items"),
                        systemImage: "power"
                    )
                    .accessibilityIdentifier("startup.empty")
                } else {
                    if !matching(userItems).isEmpty {
                        itemSection(title: "User startup items", symbol: "person.crop.circle", items: matching(userItems))
                    }
                    if !matching(systemItems).isEmpty {
                        itemSection(title: "System services", symbol: "lock.shield", items: matching(systemItems))
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Startup")
        .task { await model.load() }
        .confirmationDialog(
            pendingEnabled
                ? LumaL10n.format("Enable %@ at login?", pendingItem?.label ?? "")
                : LumaL10n.format("Disable %@ at login?", pendingItem?.label ?? ""),
            isPresented: Binding(get: { pendingItem != nil }, set: { if !$0 { pendingItem = nil } }),
            titleVisibility: .visible
        ) {
            Button(LumaL10n.string(pendingEnabled ? "Enable" : "Disable"), role: pendingEnabled ? nil : .destructive) {
                guard let item = pendingItem else { return }
                let enabled = pendingEnabled
                pendingItem = nil
                Task { await model.toggle(item, enabled: enabled) }
            }
            Button(LumaL10n.string("Cancel"), role: .cancel) { pendingItem = nil }
        } message: {
            Text(LumaL10n.string("Changes whether this item starts at login. Turning it off may stop its background service."))
        }
        .alert(LumaL10n.string("Could not update startup items"), isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "power")
                    .font(.title2.weight(.semibold)).foregroundStyle(LumaTheme.memory)
                    .frame(width: 44, height: 44)
                    .background(LumaTheme.memory.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(LumaL10n.string("Manage what starts with your Mac."))
                        .font(.title3.weight(.semibold))
                    Text(LumaL10n.string("User items can be switched on or off. System services are view-only."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if isBusy { ProgressView().controlSize(.small) }
                Button { Task { await model.load() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).font(.body.weight(.medium))
                    .help(LumaL10n.string("Refresh")).disabled(isBusy)
                    .accessibilityLabel(LumaL10n.string("Refresh"))
                    .accessibilityIdentifier("startup.refresh")
            }
            if model.hasLoaded {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { summaryBadges }
                    VStack(alignment: .leading, spacing: 8) { summaryBadges }
                }
            }
            if let loginItem = model.items.first(where: { $0.kind == "LoginItem" }) {
                HStack(spacing: 10) {
                    Text(LumaL10n.string("Manage other login items in System Settings."))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(LumaL10n.string("Open Settings")) {
                        if let url = URL(string: loginItem.path) { NSWorkspace.shared.open(url) }
                    }
                    .controlSize(.small).accessibilityIdentifier("startup.openSettings")
                }
            }
        }
        .padding(18)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius)
                .strokeBorder(LumaTheme.memory.opacity(0.18), lineWidth: 1)
        }
    }

    @ViewBuilder private var summaryBadges: some View {
        badge(LumaL10n.format("%ld enabled", userItems.filter(\.isEnabled).count), color: LumaTheme.storage)
        badge(LumaL10n.format("%ld disabled", userItems.filter { !$0.isEnabled }.count), color: .secondary)
        badge(LumaL10n.format("%ld system services", systemItems.count), color: LumaTheme.memory)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text).font(.caption.weight(.medium)).monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(color.opacity(0.10), in: Capsule())
    }

    private func itemSection(title: String, symbol: String, items: [StartupItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(LumaL10n.string(title), systemImage: symbol)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text(String(items.count)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    startupRow(item)
                    if index < items.count - 1 { Divider().padding(.leading, 62) }
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: LumaTheme.cardCornerRadius)
                    .strokeBorder(.primary.opacity(0.06), lineWidth: 1)
            }
        }
    }

    private func startupRow(_ item: StartupItem) -> some View {
        HStack(spacing: 14) {
            Image(systemName: item.isMutable ? "bolt.circle" : "lock.shield")
                .font(.title3).foregroundStyle(item.isMutable ? LumaTheme.memory : .secondary)
                .frame(width: 32, height: 32)
                .background((item.isMutable ? LumaTheme.memory : Color.secondary).opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
                Text(item.label).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .help(item.label)
                Text(LumaL10n.string(item.kind))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if item.isMutable {
                badge(LumaL10n.string(item.isEnabled ? "Enabled" : "Disabled"), color: item.isEnabled ? LumaTheme.storage : .secondary)
                Toggle(LumaL10n.format("Enable %@ at login", item.label), isOn: Binding(
                    get: { item.isEnabled },
                    set: { enabled in
                        pendingEnabled = enabled
                        pendingItem = item
                    }
                ))
                .toggleStyle(.switch).controlSize(.small).tint(LumaTheme.storage).labelsHidden()
                .disabled(isBusy).accessibilityIdentifier("startup.toggle.\(item.label)")
            } else {
                badge(LumaL10n.string("Read-only"), color: .secondary)
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .help(LumaL10n.string("Reveal in Finder"))
                .accessibilityLabel(LumaL10n.format("Reveal %@ in Finder", item.label))
                .accessibilityIdentifier("startup.reveal.\(item.label)")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("startup.item.\(item.label)")
    }
}

import AppKit
