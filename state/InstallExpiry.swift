import Foundation

/// When a sideloaded install stops opening: the provisioning profile inside the app
/// (`embedded.mobileprovision`, a signed plist) has an ExpirationDate — 7 days for a free Apple ID.
public enum InstallExpiry {
    /// Reads ExpirationDate from the profile's bytes (the plist sits inside the CMS signature).
    public static func expirationDate(profile data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let xml = data[start.lowerBound..<end.upperBound]
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(xml), options: [], format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }

    /// The app's own profile; nil in the simulator / App Store builds.
    public static func current(bundle: Bundle = .main) -> Date? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return expirationDate(profile: data)
    }

    public enum Level: Equatable { case fine, soon, today, expired }

    public struct Notice: Equatable {
        public let level: Level
        public let text: String
    }

    /// Hebrew line for the home screen.
    public static func notice(expires: Date, now: Date = Date(), calendar: Calendar = .current) -> Notice {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "d.M HH:mm"
        let when = f.string(from: expires)
        let hours = expires.timeIntervalSince(now) / 3600
        if hours <= 0 { return Notice(level: .expired, text: "תוקף ההתקנה הסתיים. התקינו מחדש עם Sideloadly.") }
        if hours < 24 {
            return Notice(level: .today, text: "התוקף מסתיים היום ב-\(f.string(from: expires).split(separator: " ").last ?? ""). להתקין מחדש עם Sideloadly לפני משחק.")
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expires)).day ?? 0
        let level: Level = days <= 2 ? .soon : .fine
        let left = days == 1 ? "יום אחד" : "\(days) ימים"
        return Notice(level: level, text: "בתוקף עוד \(left) (עד \(when))" + (level == .soon ? ". כדאי להתקין מחדש בקרוב." : ""))
    }

    /// Will it stop opening before `seconds` from now (e.g. during a game)?
    public static func endsWithin(_ seconds: TimeInterval, expires: Date?, now: Date = Date()) -> Bool {
        guard let expires else { return false }
        return expires.timeIntervalSince(now) < seconds
    }
}
