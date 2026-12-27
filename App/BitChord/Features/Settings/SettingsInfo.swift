import Foundation

// The ⓘ beside each Settings row: what the setting does in a line, then what someone who has
// never used the app needs to know to choose (what it changes, what it costs, a sensible choice).

extension SettingsRowID {
    /// The row's explanation, or nil for a row that hasn't been given one. Read from the strings
    /// `settings_info_<row>` and `settings_info_<row>_more` (the row's name in snake case).
    var info: SettingsInfo? {
        let key = "settings_info_" + Self.snakeCase(rawValue)
        let summary = L10n.tr(key)
        guard summary != key else { return nil }
        let more = L10n.tr(key + "_more")
        let tip = L10n.tr(key + "_tip")
        return SettingsInfo(summary: summary, details: more == key + "_more" ? nil : more,
                            tip: tip == key + "_tip" ? nil : tip)
    }

    /// "onMobileData" → "on_mobile_data".
    static func snakeCase(_ name: String) -> String {
        var result = ""
        for character in name {
            if character.isUppercase {
                result += "_" + character.lowercased()
            } else {
                result.append(character)
            }
        }
        return result
    }
}
