import SwiftUI

struct MetricsView: View {
    var openConnection: () -> Void = {}
    @State private var metrics: [MetricSummary] = []
    @State private var search: String = ""
    @State private var isLoading = false
    @State private var loadError: DashboardError?
    @State private var lastLoadedAt: Date?
    @State private var missingConfiguration = false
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
                    ProgressView().accessibilityLabel("Loading").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let err = loadError, metrics.isEmpty {
                    VStack(spacing: .dsSpacing) {
                        Image(systemName: missingConfiguration ? "server.rack" : "exclamationmark.triangle")
                            .font(.largeTitle).foregroundStyle(Color.dsHorizonTextSecondary)
                        Text(missingConfiguration ? "Connect your server to browse metrics." : "Couldn't load metrics")
                            .font(.dsBody).multilineTextAlignment(.center)
                        if !missingConfiguration {
                            Text(verbatim: err.message).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                                .multilineTextAlignment(.center)
                            if let detail = err.detail {
                                Text(verbatim: detail).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        if missingConfiguration {
                            Button("Connect server", action: openConnection)
                                .buttonStyle(DSSecondaryButtonStyle())
                                .accessibilityIdentifier("metrics-connect-server")
                        } else {
                            Button("Retry") { Task { await load() } }
                                .buttonStyle(DSSecondaryButtonStyle())
                                .accessibilityIdentifier("metrics-retry")
                        }
                    }.padding(.dsSpacing)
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
            .scrollEdgeEffectStyle(.hard, for: .top)
            .navigationTitle("Metrics")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .refreshable { await load() }
            .task { await load() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: .dsSpacingSm) {
            Image(systemName: metrics.isEmpty ? "waveform.path.ecg" : "magnifyingglass")
                .font(.system(size: 40))
                .foregroundStyle(Color.dsHorizonTextSecondary)
            Text(metrics.isEmpty ? "No metrics yet." : "No matching metrics.")
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func metricRow(_ metric: MetricSummary, hasNameCollision: Bool) -> some View {
        NavigationLink(destination: MetricDetailView(
            metric: metric.name,
            displayName: metric.displayName,
            unit: metric.units,
            unitStatus: metric.unitStatus,
            variantLabel: metric.variantDescription(hasNameCollision: hasNameCollision)
        )) {
            HStack(spacing: .dsSpacing) {
                Image(systemName: "waveform.path.ecg")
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
        missingConfiguration = false
        do {
            let loaded = try await ServerClient.shared.listMetrics()
            guard generation == loadGeneration, !Task.isCancelled else { return }
            metrics = loaded
            lastLoadedAt = Date()
        } catch {
            guard generation == loadGeneration, let mapped = DashboardError.make(error) else { return }
            if mapped.kind == .missingConfig { missingConfiguration = true }
            loadError = mapped
        }
    }
}

#Preview {
    MetricsView()
}
