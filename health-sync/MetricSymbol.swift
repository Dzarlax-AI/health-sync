import Foundation

/// Decorative list symbol for a metric id. The server sends no symbol, so this
/// is chrome only; an unknown id keeps the neutral trace.
enum MetricSymbol {
    static let fallback = "waveform.path.ecg"

    /// First match wins, so narrower fragments come first.
    private static let rules: [(fragments: [String], symbol: String)] = [
        (["sleep"], "bed.double"),
        (["wrist_temp", "temperature"], "thermometer.medium"),
        (["blood_pressure"], "gauge.with.needle"),
        (["blood_oxygen", "spo2"], "drop"),
        (["blood_glucose", "insulin"], "syringe"),
        (["variability", "hrv"], "waveform.path.ecg"),
        (["heart", "cardio", "pulse"], "heart"),
        (["respiratory", "breathing", "vo2", "lung", "expiratory"], "lungs"),
        (["energy", "calor"], "flame"),
        (["step_count", "walking", "six_min", "stair"], "figure.walk"),
        (["running"], "figure.run"),
        (["cycling"], "figure.outdoor.cycle"),
        (["swimming"], "figure.pool.swim"),
        (["exercise", "effort", "workout"], "figure.mixed.cardio"),
        (["stand"], "figure.stand"),
        (["flights"], "figure.stairs"),
        (["daylight"], "sun.max"),
        (["audio", "headphone", "noise"], "ear"),
        (["mood", "mindful", "valence"], "brain.head.profile"),
        (["alcohol"], "wineglass"),
        (["water"], "waterbottle"),
        (["dietary", "caffeine"], "fork.knife"),
        (["body", "weight", "bmi", "height", "waist"], "figure.arms.open"),
    ]

    static func name(for metric: String) -> String {
        let id = metric.lowercased()
        return rules.first { $0.fragments.contains(where: id.contains) }?.symbol ?? fallback
    }
}
