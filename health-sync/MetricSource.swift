import Foundation
import HealthKit

// MARK: - Device type of a source

/// Which kind of device stands behind a source name, so the server does not
/// have to guess from a name the user can change. Sent once per upload; the
/// points keep their `source` name as the key. Servers that do not know the
/// list ignore it.
nonisolated struct MetricSource: Encodable, Hashable, Sendable {
    let source: String
    let bundle: String?
    let productType: String?

    enum CodingKeys: String, CodingKey {
        case source
        case bundle = "source_bundle"
        case productType = "source_product_type"
    }

    /// Nil when there is nothing to add to the name.
    init?(source: String, bundle: String?, productType: String?) {
        // Apple's own bundles end in a per-device identifier: leave it out.
        let bundle = bundle.map { SleepCandidateCapture.isFirstPartyBundle($0) ? "com.apple.health" : $0 }
        self.source = source
        self.bundle = Self.clean(bundle)
        self.productType = Self.clean(productType)
        if source.isEmpty || (self.bundle == nil && self.productType == nil) { return nil }
    }

    init?(_ revision: HKSourceRevision) {
        self.init(source: revision.source.name, bundle: revision.source.bundleIdentifier,
                  productType: revision.productType)
    }

    private static func clean(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              text.utf8.count <= 128,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return text
    }

    /// The sources behind the points of an upload, in a stable order so a
    /// repeated request is identical.
    static func list(_ metrics: [MetricData]) -> [MetricSource] {
        var found: Set<MetricSource> = []
        for metric in metrics where !metric.sources.isEmpty {
            let names = Set(metric.data.map(\.source))
            found.formUnion(metric.sources.filter { names.contains($0.source) })
        }
        return found.sorted {
            ($0.source, $0.bundle ?? "", $0.productType ?? "") < ($1.source, $1.bundle ?? "", $1.productType ?? "")
        }
    }
}
