import Foundation

nonisolated enum ScoreDetail {
    struct Day: Decodable, Sendable, Equatable {
        let date, label: String
        let points: [Sample]

        /// Break the line at long gaps. Missing intervals never contribute samples.
        var marks: [Mark] {
            var result: [Mark] = []
            for point in points {
                guard let minute = point.minute, (0...100).contains(point.value) else { continue }
                let previous = result.last
                if let previous, minute <= previous.minute { continue }
                let segment = previous.map { $0.segment + (minute - $0.minute > 90 ? 1 : 0) } ?? 0
                result.append(Mark(minute: minute, segment: segment, sample: point))
            }
            return result
        }
    }
    struct Mark: Identifiable, Sendable {
        let minute, segment: Int
        let sample: Sample
        var id: Int { minute }
    }
    struct Sample: Decodable, Sendable, Equatable {
        let time: String
        let value: Double
        var minute: Int? {
            let parts = time.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
                  let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
            return 60 * hour + minute
        }
    }
}
