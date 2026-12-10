import Foundation

/// A count of minutes or hours as VoiceOver reads it ("1 minute", "6 minutes"), for the inbox's
/// row times and the Board's cards alike. Foundation's unit formatting picks the singular or the
/// plural for the person's language, so no caller writes "1 minutes".
public enum SpokenTime {
    public static func minutes(_ count: Int, locale: Locale = .autoupdatingCurrent) -> String {
        spoken(.seconds(count * 60), unit: .minutes, locale: locale)
    }

    public static func hours(_ count: Int, locale: Locale = .autoupdatingCurrent) -> String {
        spoken(.seconds(count * 3600), unit: .hours, locale: locale)
    }

    private static func spoken(_ duration: Duration, unit: Duration.UnitsFormatStyle.Unit, locale: Locale) -> String {
        duration.formatted(Duration.UnitsFormatStyle(allowedUnits: [unit], width: .wide).locale(locale))
    }
}
