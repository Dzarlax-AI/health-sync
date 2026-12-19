import SwiftUI

struct MetricsView: View {
    @State private var metrics: [MetricSummary] = []
    @State private var search: String = ""
    @State private var isLoading = false
    @State private var loadError: DashboardError?
    @State private var lastLoadedAt: Date?
    @State private var loadGeneration = UUID()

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
        let collisions = collidingNames
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [Color.dsHorizonAccent.opacity(0.10), Color.dsHorizonBackground],
                    startPoint: .top,
                    endPoint: .center
                )
                .ignoresSafeArea()

                if isLoading && metrics.isEmpty {
                    DashboardLoadingBlock().frame(maxHeight: .infinity)
                } else if let err = loadError, metrics.isEmpty {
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
                                SyncRefreshBanner(message: loadError.message, detail: loadError.detail, lastLoadedAt: lastLoadedAt) {
                                    Task { await load() }
                                }
                            }
                            VStack(spacing: 0) {
                                ForEach(Array(orderedMetrics.enumerated()), id: \.element.id) { index, metric in
                                    if index > 0 { Divider().padding(.leading, 70) }
                                    metricRow(metric, hasNameCollision: collisions.contains(metric.title.folding(options: .caseInsensitive, locale: .current)))
                                }
                            }
                            .dsDetailCard()
                        }
                        .padding(.horizontal, .dsSpacing)
                        .padding(.top, .dsSpacingSm)
                        .padding(.bottom, .dsTabBarClearance)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle("Metrics")
            .toolbarTitleDisplayMode(.inlineLarge)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .refreshable { await load() }
            .task { await load() }
        }
    }

    private var emptyState: some View {
        DashboardEmptyBlock(message: metrics.isEmpty ? "No metrics yet." : "No matching metrics.",
                            symbol: metrics.isEmpty ? "waveform.path.ecg" : "magnifyingglass")
            .frame(maxHeight: .infinity)
    }

    private func metricRow(_ metric: MetricSummary, hasNameCollision: Bool) -> some View {
        NavigationLink(destination: MetricDetailView(
            metric: metric.name,
            displayName: metric.displayName,
            // Already in the content language when the server names it.
            unit: metric.unitMetadata.displayUnit ?? metric.units,
            unitStatus: metric.unitStatus,
            variantLabel: metric.variantDescription(hasNameCollision: hasNameCollision),
            catalogAxis: DashboardChartScale.AxisHint(min: metric.axisMin, max: metric.axisMax).nonEmpty
        )) {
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
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
            .padding(.horizontal, .dsSpacing)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("metric-row-\(metric.name)")
    }

    /// `.task` and `.refreshable` can overlap; only the newest request may
    /// publish results or clear the spinner.
    private func load() async {
        let generation = UUID()
        loadGeneration = generation
        isLoading = true
        defer { if generation == loadGeneration { isLoading = false } }
        loadError = nil
        do {
            let context = await ServerClient.shared.metricCatalogContext()
            let loaded = try await ServerClient.shared.listMetrics()
            guard generation == loadGeneration, !Task.isCancelled else { return }
            metrics = loaded
            MetricNameStore.shared.update(loaded, context: context)
            lastLoadedAt = Date()
        } catch {
            guard generation == loadGeneration, let mapped = DashboardError.make(error) else { return }
            loadError = mapped
        }
    }
}

#Preview {
    MetricsView()
}
