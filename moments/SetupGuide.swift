import Foundation

/// The "how to set up the phone" message shown before a game: an opening screen the first time, then
/// a short reminder on the start screen. Pure content (Hebrew), adapted to the chosen settings, so
/// the UI layer only renders it.
public struct SetupGuide: Equatable, Sendable {
    public struct Tip: Equatable, Sendable, Identifiable {
        public let id: String
        /// SF Symbol name.
        public let symbol: String
        public let title: String
        public let body: String
    }

    public let title: String
    public let intro: String
    public let tips: [Tip]
    /// Quick checks right before pressing start.
    public let checklist: [String]
    /// One line for the start-screen banner.
    public let reminder: String
    public let startButton: String
    public let dontShowAgain: String

    public init(settings: MomentSettings) {
        title = "איך מצלמים כמו צלם מקצועי"
        intro = "האפליקציה תבחר לבד את הרגעים הטובים. מה שקובע את איכות התמונות זה איפה ואיך מניחים את האייפון. כמה דקות של הכנה לפני המשחק עושות את כל ההבדל."

        var tips: [Tip] = [
            Tip(id: "place", symbol: "mappin.and.ellipse", title: "מקום: בפינת החצי שבו משחקים",
                body: "הציבו את החצובה בפינת המגרש, בצד שבו מתרכז המשחק, ולא באמצע האולם. ככה השחקנים גדולים בפריים ולא רצפה ויציע ריקים."),
            Tip(id: "height", symbol: "arrow.up.to.line", title: "גובה: כמה שיותר גבוה",
                body: "שני מטרים ומעלה. מלמעלה השחקנים מסתירים פחות זה את זה, ורואים את הקפיצות ואת הסל."),
            Self.lensTip(settings.lens),
            Tip(id: "frame", symbol: "viewfinder", title: "מסגור: כל אזור המשחק, בלי היציע",
                body: "ודאו שכל החצי (כולל הסל) נכנס לפריים, והשאירו מעט מקום מעל הסל לקפיצות. הטלפון לרוחב."),
            Tip(id: "stable", symbol: "lock", title: "יציבות: לא לגעת אחרי ההתחלה",
                body: "חצובה יציבה, רחוק ממעבר אנשים. האפליקציה נועלת פוקוס, חשיפה וצמצם מהיר נגד טשטוש, וכל נגיעה בטלפון מקלקלת את הנעילה."),
        ]
        if case let .player(_, number) = settings.subject {
            tips.append(Tip(id: "number", symbol: "number", title: "שחקן בודד: המספר צריך להיראות",
                            body: "האפליקציה מזהה את השחקן לפי צבע החולצה והמספר \(number). זווית שבה רואים את גב או חזית החולצה עוזרת לזהות אותו מהר יותר."))
        }
        tips.append(Tip(id: "power", symbol: "battery.100.bolt", title: "סוללה, מקום וחום",
                        body: settings.output.wantsClips
                            ? "משחק שלם מוקלט ב-4K, כ-4 ג'יגה לשעה. מומלץ סוללה מלאה או מטען נייד, לפחות 10 ג'יגה פנויים, ולא להניח את הטלפון בשמש או ליד חימום."
                            : "מומלץ סוללה מלאה או מטען נייד, ולא להניח את הטלפון בשמש או ליד חימום."))
        self.tips = tips

        checklist = [
            "החצובה בפינת החצי שבו משחקים, בגובה",
            "זום \(settings.lens.rawValue), כל אזור המשחק בפריים",
            "מצב טיסה או 'נא לא להפריע', כדי ששיחה לא תעצור את הצילום",
            "סוללה ומקום פנוי",
        ]
        reminder = "טיפ: פינת החצי שבו משחקים, גבוה, זום \(settings.lens.rawValue)."
        startButton = "הבנתי, בוא נתחיל"
        dontShowAgain = "אל תציג שוב"
    }

    static func lensTip(_ lens: MomentSettings.Lens) -> Tip {
        switch lens {
        case .x2:
            return Tip(id: "lens", symbol: "plus.magnifyingglass", title: "זום 2x: המומלץ",
                       body: "מהפינה, זום 2x מקרב את השחקנים פי שניים בלי לאבד איכות. המצלמה הראשית של האייפון חותכת מתוך חיישן של 48 מגה-פיקסל.")
        case .x4:
            return Tip(id: "lens", symbol: "plus.magnifyingglass", title: "זום 4x: כשהחצובה רחוקה",
                       body: "עדשת הטלה מתאימה כשאי אפשר להתקרב למגרש, למשל מהיציע. ודאו שכל אזור המשחק עדיין בפריים. העדשה הארוכה גם מטשטשת מעט את הרקע באופן טבעי.")
        case .wide:
            return Tip(id: "lens", symbol: "minus.magnifyingglass", title: "זום 1x: רק כשממש קרובים",
                       body: "מתאים כשהחצובה צמודה למגרש קטן. מרחוק השחקנים ייצאו קטנים, ועדיף לעבור ל-2x.")
        }
    }
}
