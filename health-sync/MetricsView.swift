import SwiftUI
import UIKit

extension MetricSummary {
    func refreshed(in catalog: [MetricSummary]) -> MetricSummary? {
        catalog.first { $0.name == name }
    }
}

struct MetricsView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.tabBarPlacement) private var placement
    @State private var chosen: MetricSummary?
    @State private var metrics: [MetricSummary] = []
    @State private var search: String = ""
    @State private var isLoading = false
    @State private var loadError: DashboardError?
    @State private var lastLoadedAt: Date?
    @State private var reads = RefreshGate()

    // Navigation identity stays stable when a new summary changes count or units.
    private var chosenName: Binding<String?> {
        Binding(get: { chosen?.name }, set: { name in
            chosen = metrics.first { $0.name == name }
        })
    }

    private var filtered: [MetricSummary] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return metrics }
        return metrics.filter {
            $0.name.localizedStandardContains(q)
                || ($0.displayName?.localizedStandardContains(q) ?? false)
        }
    }

    private var orderedMetrics: [MetricSummary] {
        filtered.sorted {
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
    }

    private var collidingNames: Set<String> {
        let groups = Dictionary(grouping: metrics) { $0.title.folding(options: .caseInsensitive, locale: .current) }
        return Set(groups.filter { $0.value.count > 1 }.keys)
    }

    var body: some View {
        GeometryReader { proxy in
            let page = DashboardLayout(viewport: proxy.size.width, typeSize: typeSize)
            if page.twoColumns {
                let pad = UIDevice.current.userInterfaceIdiom == .pad
                HStack(spacing: 0) {
                    Group {
                        if pad {
                            // In a stack of its own: a tab built after launch gives the
                            // inset of the top bar only to navigation stacks.
                            NavigationStack {
                                catalog(wide: true, inlineSearch: true)
                                    .background { Color.dsHorizonBackground.ignoresSafeArea() }
                                    .toolbar(.hidden, for: .navigationBar)
                            }
                        } else {
                            NavigationStack { drawerCatalog(wide: true) }
                        }
                    }
                    .frame(width: page.metricListWidth)
                    if !pad { Divider() }
                    NavigationStack {
                        Group {
                            if let chosen {
                                VStack(spacing: 0) {
                                    if pad {
                                        // The tab bar covers the navigation bar title on iPad.
                                        DomainPageHeader(title: chosen.title)
                                            .accessibilityIdentifier("metric-title")
                                            .frame(maxWidth: 700)
                                            .padding(.horizontal, .dsSpacing)
                                    }
                                    detail(chosen).id(chosen.name)
                                }
                                // Empty principal item: the system title must not repeat the header.
                                .toolbar { if pad { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) } } }
                            } else {
                                Text("Choose a metric to see its chart.")
                                    .foregroundStyle(Color.dsHorizonTextSecondary)
                                    .accessibilityIdentifier("metrics-hint")
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { if pad { Color.dsHorizonBackground.ignoresSafeArea() } }
                        .toolbarBackground(pad ? .hidden : .automatic, for: .navigationBar)
                    }
                }
                .frame(width: page.available + 2 * .dsSpacing)
                .frame(maxWidth: .infinity)
                .background { if pad { Color.dsHorizonBackground.ignoresSafeArea() } }
            } else {
                NavigationStack {
                    drawerCatalog(wide: false)
                        .navigationDestination(item: chosenName) { name in
                            if let chosen, chosen.name == name { detail(chosen) }
                        }
                }
            }
        }
        .task { await load() }
    }

    private func drawerCatalog(wide: Bool) -> some View {
        catalog(wide: wide, inlineSearch: false)
            .navigationTitle(wide || placement == .topBar ? "" : String(localized: "Metrics"))
            .toolbarTitleDisplayMode(.inlineLarge)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
    }

    private func catalog(wide: Bool, inlineSearch: Bool) -> some View {
        let collisions = collidingNames
        return VStack(spacing: 0) {
            if inlineSearch {
                DomainPageHeader(title: String(localized: "Metrics"))
                    .padding([.top, .horizontal], .dsSpacing)
                MetricSearchBar(text: $search)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, .dsSpacingSm)
            } else if wide || placement == .topBar {
                DomainPageHeader(title: String(localized: "Metrics")).padding(.horizontal, .dsSpacing)
            }
            ZStack {
                if !inlineSearch {
                    LinearGradient(
                        colors: [Color.dsHorizonAccent.opacity(0.10), Color.dsHorizonBackground],
                        startPoint: .top,
                        endPoint: .center
                    )
                    .ignoresSafeArea()
                }

                if isLoading && metrics.isEmpty {
                    DashboardLoadingBlock().frame(maxHeight: .infinity)
                } else if let err = loadError, filtered.isEmpty {
                    if err.kind == .missingConfig {
                        DashboardNotConfiguredBlock(message: "Connect your server to browse metrics.",
                                                    connectIdentifier: "metrics-connect-server")
                            .padding(.dsSpacing)
                    } else {
                        DashboardErrorBlock(error: err, retryIdentifier: "metrics-retry") { Task { await load() } }
                            .padding(.dsSpacing)
                    }
                } else if filtered.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: .dsSpacingLg) {
                            Text("Browse all available health data")
                                .font(.dsBodySm)
                                .foregroundStyle(Color.dsHorizonTextSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let loadError {
                                SyncRefreshBanner(message: loadError.message, detail: loadError.detail, lastLoadedAt: lastLoadedAt, needsSettings: loadError.needsSettings) {
                                    Task { await load() }
                                }
                            }
                            VStack(spacing: 0) {
                                ForEach(Array(orderedMetrics.enumerated()), id: \.element.id) { index, metric in
                                    if index > 0 { Divider().padding(.leading, 70) }
                                    metricRow(metric, wide: wide, hasNameCollision: collisions.contains(metric.title.folding(options: .caseInsensitive, locale: .current)))
                                }
                            }
                            .dsDetailCard()
                        }
                        .padding(.horizontal, .dsSpacing)
                        .padding(.top, .dsSpacingSm)
                        .dsTabBarPadding()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .refreshAfterSync(manual: { await load() }) { await load(quiet: true) }
    }

    private var emptyState: some View {
        DashboardEmptyBlock(message: metrics.isEmpty ? "No metrics yet." : "No matching metrics.",
                            symbol: metrics.isEmpty ? "waveform.path.ecg" : "magnifyingglass")
            .frame(maxHeight: .infinity)
    }

    private func detail(_ metric: MetricSummary) -> some View {
        let hasNameCollision = collidingNames.contains(metric.title.folding(options: .caseInsensitive, locale: .current))
        return MetricDetailView(
            metric: metric.name,
            displayName: metric.displayName,
            // Already in the content language when the server names it.
            unit: metric.unitMetadata.displayUnit ?? metric.units,
            unitStatus: metric.unitStatus,
            variantLabel: metric.variantDescription(hasNameCollision: hasNameCollision),
            catalogAxis: DashboardChartScale.AxisHint(min: metric.axisMin, max: metric.axisMax).nonEmpty
        )
    }

    private func metricRow(_ metric: MetricSummary, wide: Bool, hasNameCollision: Bool) -> some View {
        let selected = wide && chosen?.name == metric.name
        return Button { chosen = metric } label: {
            HStack(spacing: .dsSpacing) {
                Image(systemName: MetricSymbol.name(for: metric.name))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.dsAccent)
                    .frame(width: 38, height: 38)
                    .background(Color.dsAccent.opacity(0.10), in: Circle())

                VStack(alignment: .leading, spacing: 4) {
                    Text(metric.title)
                        .font(.dsBody.weight(.semibold))
                        .foregroundStyle(Color.dsHorizonText)
                    if let variant = metric.variantDescription(hasNameCollision: hasNameCollision) {
                        Text(verbatim: variant)
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let date = MetricDateWindow.date(metric.max) {
                        Text("Last record: \(DisplayFormat.day(date))")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: metric.unitMetadata.displayUnit ?? metric.unitMetadata.notice ?? "")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                        Text("\(metric.count) records")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark" : "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
            .padding(.horizontal, .dsSpacing)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("metric-row-\(metric.name)")
    }

    /// `.task` and `.refreshable` can overlap; only the newest request may
    /// publish results or clear the spinner.
    private func load(quiet: Bool = false) async {
        guard let generation = await reads.begin(automatic: quiet) else { return }
        if !quiet {
            isLoading = true
            loadError = nil
        }
        defer {
            if generation == reads.current { isLoading = false }
            reads.finish(generation)
        }
        do {
            let owner = ServerClient.shared.screenAccountKey()
            let context = await ServerClient.shared.metricCatalogContext()
            guard generation == reads.current, !Task.isCancelled, owner == ServerClient.shared.screenAccountKey() else { return }
            if quiet { PostSyncFixture.automaticRead("metrics") }
            let loaded = try await ServerClient.shared.listMetrics()
            guard generation == reads.current, !Task.isCancelled, owner == ServerClient.shared.screenAccountKey() else { return }
            loadError = nil
            metrics = loaded
            chosen = chosen?.refreshed(in: loaded)
            MetricNameStore.shared.update(loaded, context: context)
            lastLoadedAt = Date()
        } catch {
            guard generation == reads.current, !Task.isCancelled,
                  DashboardError.shouldPublish(error, quiet: quiet, hasData: !filtered.isEmpty),
                  let mapped = DashboardError.make(error) else { return }
            loadError = mapped
        }
    }
}

// Keep search in the catalog column without a navigation bar drawer.
private struct MetricSearchBar: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.searchBarStyle = .minimal
        bar.placeholder = String(localized: "Search metrics")
        bar.autocapitalizationType = .none
        bar.autocorrectionType = .no
        bar.delegate = context.coordinator
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        if bar.text != text { bar.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        @Binding var text: String

        init(text: Binding<String>) { _text = text }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            text = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
        }
    }
}

#Preview {
    MetricsView()
}
