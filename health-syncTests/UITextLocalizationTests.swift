import Foundation
import Testing
@testable import health_sync

/// Translations that UI tests used to read from the screen in a separate
/// launch per language. The UI tests keep one language per screen.
@MainActor
struct UITextLocalizationTests {
    @Test(arguments: [
        // Privacy and support
        ("Privacy policy", "Политика конфиденциальности", "Politika privatnosti"),
        ("Apple Health access", "Доступ к Apple Health", "Pristup aplikaciji Apple Health"),
        ("Server storage & deletion", "Хранение и удаление на сервере", "Čuvanje i brisanje na serveru"),
        ("Setup & support", "Настройка и поддержка", "Podešavanje i podrška"),
        ("Get help safely", "Обращение за помощью", "Bezbedno traženje pomoći"),
        // Metric history
        ("Show latest records", "Показать последние записи", "Prikaži poslednje zapise"),
        ("Current period", "К текущему периоду", "Tekući period"),
        // Trends
        ("Latest value", "Последнее значение", "Poslednja vrednost"),
        ("Unchanged from the start of this range", "Без изменений относительно начала периода", "Bez promene u odnosu na početak perioda"),
        // VoiceOver names on Today, Sleep and section screens
        ("Energy", "Энергия", "Energija"),
        ("Recovery", "Восстановление", "Oporavak"),
        ("Sleep time", "Время сна", "Trajanje sna"),
        // Settings switches
        ("Background sync", "Фоновая синхронизация", "Pozadinska sinhronizacija"),
        ("On", "Включено", "Uključeno"),
        ("Off", "Выключено", "Isključeno"),
    ])
    func titlesAreTranslated(key: String, ru: String, sr: String) throws {
        #expect(try text(key, "ru") == ru)
        #expect(try text(key, "sr") == sr)
    }

    @Test func recordCountsUsePluralRules() throws {
        let ru = try bundle("ru"), sr = try bundle("sr")
        #expect(String(localized: "\(3) records", bundle: ru, locale: Locale(identifier: "ru")) == "3 записи")
        #expect(String(localized: "\(3) records", bundle: sr, locale: Locale(identifier: "sr")) == "3 zapisa")
    }

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private func text(_ key: String, _ language: String) throws -> String {
        try bundle(language).localizedString(forKey: key, value: nil, table: nil)
    }
}
