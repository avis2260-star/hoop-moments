# צילום אוטומטי בכדורסל – שלבים 1–3 (טריגר, מצלמה, אפליקציה) – Swift Package

לוגיקה טהורה: פריימים (`ImageFrame`) וחותמות זמן נכנסים, והחלטות צילום (`TriggerDecision`) יוצאות.
אין session של מצלמה, אין שמירה ואין UI (אלה שלבים 2–3), ואין שימוש ב-UIKit או SwiftUI בשום מקום בחבילה.

## מבנה

| נתיב | Target / תפקיד |
|---|---|
| `config/trigger_defaults.json` | קונפיג משותף: `cooldown`, ספי תנועה וגיבוי, `confidence_threshold`, תדירות המודל, `rois`, רזולוציות עיבוד |
| `models/` | מודל CoreML (`HoopBall.mlpackage`). ראו `models/README.md` |
| `trigger/Core/` | **`Trigger`**: Swift + Foundation בלבד. נבנה ונבדק על iOS, macOS, Linux ו-Windows |
| `trigger/Apple/` | **`TriggerApple`**: מתאמים ל-CoreVideo, CoreML/Vision ו-AVFoundation (רק בפלטפורמות Apple) |
| `tools/replay_validator/Kit` | **`ReplayValidatorKit`**: replay, דוח השוואה, קליפ סינתטי, מקורות פריימים |
| `tools/replay_validator/CLI` | **`replay-validator`**: ממשק שורת פקודה |
| `tests/` | **XCTest**: `TriggerTests` ו-`ReplayValidatorTests` |
| `reference/python/` | מימוש הייחוס מהסבב הקודם (Python/OpenCV), עדיין רץ (`python -m unittest discover -s tests`) |

### טיפוסים עיקריים (`Trigger`)

- `TriggerConfig`: נטען מ-JSON, דוחה מפתחות לא מוכרים ומאמת ערכים. `TriggerConfig.default` זהה לקובץ (בדיקה אוטומטית מוודאת את זה).
- `ROI` (מנורמל 0..1), `BoundingBox` (פיקסלים, ראשית למעלה-שמאל).
- `ImageFrame`: `.bgra8` (תואם `kCVPixelFormatType_32BGRA`) או `.gray8` (מישור ה-luma של 420).
- `MotionDetector` → `MotionResult`: שומר הסף, הפרש פריימים ב-320×180.
- `protocol ObjectDetector`: ה-backend מממש רק את `detectRaw(in:)`. החיתוך ל-ROI, ההקטנה, מיפוי הקואורדינטות והסינון קורים ב-`detect(in:roi:maxSide:)`.
- `HoopBallDetector` (חזית: מודל או צבע), `ColorBallDetector`, `YOLOOutputParser`, `CallbackDetector`.
- `TriggerEngine` → `TriggerDecision` / `EngineStats`. `TriggerMode`: `.motionOnly`, `.objects`, `.combined`.

### מתאמי iOS (`TriggerApple`)

- `ImageFrame(pixelBuffer:)` / `makePixelBuffer()`: המרה בין `CVPixelBuffer` ל-`ImageFrame`.
- `CoreMLObjectDetector`: `MLModel` + `VNCoreMLRequest` (`.scaleFit`). תומך גם במודל עם NMS וגם בטנזור גולמי.
- `HoopBallDetector.makeForDevice(config:)`, `TriggerEngine.makeForDevice(config:)`.
- `SampleBufferTrigger`: גשר ל-`AVCaptureVideoDataOutputSampleBufferDelegate`, עם `recommendedVideoSettings` (BGRA).

```swift
import Trigger
import TriggerApple

let config = try TriggerConfig.load(contentsOf: Bundle.main.url(forResource: "trigger_defaults", withExtension: "json")!)
let trigger = SampleBufferTrigger(engine: try TriggerEngine.makeForDevice(config: config))

// בתוך captureOutput(_:didOutput:from:) על תור ה-delegate הסדרתי:
if let decision = try trigger.process(sampleBuffer), decision.shouldCapture {
    // שלב 2: לשמור או לסמן קליפ סביב decision.timestamp
}
```

`TriggerEngine` אינו thread-safe. יש להפעיל כל מנוע מתור סדרתי אחד.

## לוגיקת ההחלטה (`combined`)

1. תנועה ב-ROI מעל `min_motion_ratio` פותחת את השער. בלי תנועה המודל לא רץ בכלל.
2. המודל רץ על חיתוך ה-ROI (מורחב ב-`roi_margin`) כל `run_every_n_frames` פריימים.
3. זיהוי של `trigger_labels` מעל `confidence_threshold` → צילום מסוג `object_detection`.
4. **גיבוי:** כשאין זיהוי ויש תנועה חזקה (`strong_motion_ratio`) במשך `strong_motion_consecutive_frames` פריימים רצופים → `strong_motion_fallback`.
5. **Cooldown:** בין צילומים נדרשות `cooldown_seconds` שניות, ולצילום גיבוי `fallback_cooldown_seconds`. בזמן ה-cooldown המודל לא רץ.
6. שינוי של רוב הפריים בבת אחת (מעל `global_change_ignore_ratio`, כמו הדלקת אורות) מסומן כ"קפיצת תאורה" ולא נחשב תנועה.

## שלב 2: מצלמה, צילום ושמירה

| מודול | תיקייה | תלוי ב- | נבדק על Windows |
|---|---|---|---|
| `Capture` | `capture/` | Foundation + `Trigger` | כן, 46 בדיקות |
| `Camera` | `camera/` | AVFoundation, CoreImage (iOS בלבד) | לא, דורש Mac או iPhone |

### `Capture` (לוגיקה טהורה)

| קובץ | תפקיד |
|---|---|
| `MomentSource.swift` | ממשק כללי למקור רגעים (`MomentSource`). `TriggerMomentSource` עוטף את `TriggerEngine` משלב 1, ומנוע הרגעים לפי שחקנים יתחבר אחר כך באותו ממשק |
| `CaptureManager.swift` | מקבל או דוחה כל רגע: לא רץ / צילום קודם עדיין מצולם או נשמר (`busy`) / `cooldown` / תקרת תמונות / אין מקום. צילום או שמירה שנכשלו משחררים את המקום ומחזירים את ה-cooldown |
| `StorageService.swift` | תיקייה לכל משחק, שמות קבצים עם חותמת זמן (`0001_20261209-184103-512.heic`), קובץ `moments.json` שמתעדכן אחרי כל שמירה, בדיקת מקום פנוי עם רזרבה, וכתיבה אטומית |
| `FrameRingBuffer.swift` | 2.5 השניות האחרונות ברזולוציה מלאה, ובחירת הפריים החד ביותר סביב הרגע |
| `StillCapturer.swift` | `BufferedFrameCapturer`: ממתין 0.3 שניות אחרי הטריגר ובוחר מתוך חלון של ‎-0.6 עד ‎+0.3 שניות |
| `FramePipeline.swift` | הקטנה מהירה של פריים מהמצלמה בלי העתקה מקדימה, ו-`AnalysisPacer` שמוריד את קצב הניתוח כשהטלפון מתחמם |

### `Camera` (iOS)

| קובץ | תפקיד |
|---|---|
| `CameraController.swift` | `AVCaptureSession` עם מצלמה אחורית רחבה ב-4K או 1080p. נעילת פוקוס, איזון לבן וצמצם מהיר (1/500 כברירת מחדל, עם ISO מפוצה כדי לשמור על אותה בהירות) או מצב נגד הבהוב (1/100). טיפול בהרשאות, הפרעות, שגיאות ריצה (חידוש אוטומטי), חום ועומס מערכת (הורדת קצב פריימים) |
| `FrameExtractor.swift` | פריים מוקטן לניתוח (luma ב-CPU או BGRA ב-GPU) וחיתוכי ROI ברזולוציה גבוהה יותר. מדלג על פריים אם הניתוח הקודם עדיין רץ, ומעתיק פריימים למאגר פרטי כדי לא לרוקן את מאגר המצלמה |
| `PhotoStillCapturer.swift` | מצב `.photo`: סטילס מלא מ-`AVCapturePhotoOutput` (HEIC, ‏zero shutter lag ב-iOS 17) |
| `GameRecorder.swift` | הקלטת המשחק כולו ב-HEVC עם fragments כל 10 שניות, כך שהקובץ שמיש גם אם האפליקציה נסגרה. נעצרת לבד כשהמקום נגמר |
| `AutoCaptureSession.swift` | מחבר את כל החלקים: מצלמה, ניתוח, מקור רגעים, צילום, שמירה והקלטה |

**שכבת האפליקציה (שלב 3) צריכה בנוסף:**
- `UIApplication.shared.isIdleTimerDisabled = true`, כדי שהמסך לא יכבה.
- `NSCameraUsageDescription` ב-Info.plist.

## מצב משחק: האפליקציה בוחרת לבד לפי ההגדרות (`Moments`)

לפני המשחק בוחרים הגדרות (`MomentSettings`). מכאן הכל אוטומטי:

```json
{"subject": {"team": {"color": "#f05121"}}, "photo_count": 100, "output": "both",
 "kinds": ["jump", "arms_up", "speed"], "opponent_color": "#1f4fa0"}
```

שחקן בודד: `"subject": {"player": {"color": "#f05121", "number": 13}}`.

1. **במהלך המשחק (`PlayerMomentEngine`):**
   - Vision מזהה אנשים ותנוחות, ו-`PersonTracker` עוקב אחריהם בין פריימים.
   - צבע החולצה נדגם מהחצי הרווי של אזור הגו ומושווה לפי **גוון**: המצלמה מציגה את אותה חולצה כהה או בהירה יותר מהצבע המקורי.
   - בשחקן בודד, מספר החולצה נקרא ב-Vision OCR ומוכרע ברוב קולות.
   - ציון לכל רגע: קפיצה (קרסוליים ומותניים מעל הבסיס, בלי שינוי גודל), ידיים מעל הכתפיים, מהירות. ניקוד נמוך יותר לשחקן קטן, מוסתר או חתוך.
   - מועמד אחד לכל פעולה, בשיא שלה. הקצב מותאם לתקציב המועמדים כדי שלא ייגמר ברבע הראשון.
2. **בסוף המשחק (`AutoCaptureSession.finishGame`, `GameCurator`):**
   - נבחרים `photo_count` הרגעים הטובים: לפחות 2.5 שניות זה מזה, מפוזרים לאורך המשחק, ובמצב קבוצה מגוונים בין שחקנים.
   - קליפים נחתכים מהקלטת המשחק.
   - השאר נמחק, ונכתב קובץ `selection.json`.

```swift
let session = try AutoCaptureSession(game: settings)
session.start { _ in }                         // לפני המשחק
session.finishGame { result in /* GameResult: photos, clips */ }   // בסוף
```

## שלב 3: האפליקציה (מסכים, מצב, עומס)

### `AppState` (`state/`, Swift טהור, נבדק על Windows)
- **`SessionTelemetry`:** זמן לכל שלב לפי שם (`motion_ms`, `inference_ms`, `pose_ms`, `color_score_ms`) עם ממוצע ו-p95, קצב ניתוח, פריימים שנזרקו, הפעלות מודל מול תמונות, תוצאות צילום ודחיות, חום, סוללה ומקום פנוי. בטוח לשימוש מכמה תהליכונים.
- **`LoadController`:** מדיניות עומס **אחת** שמחליטה לפי זמן עיבוד, חום, סוללה, Low Power Mode ומתג החיסכון. המדרגות:
  1. רגיל
  2. חיסכון: חצי קצב, והזיהוי בשלב 1 רץ בתדירות נמוכה פי שניים
  3. חיסכון מרבי: תמונת ניתוח קטנה יותר
  4. ניתוח מושהה: רק בחום קריטי, וההקלטה ממשיכה

  אין מעבר ל"תנועה בלבד". ההסלמה דורשת רצף של קריאות איטיות, והחזרה דורשת 30 שניות של שקט.
- **`FramingAdvisor`:** מד איכות בזמן ההצבה. מודד גודל שחקנים בפיקסלים, ממליץ על זום, ומתריע אם השחקנים מחוץ למגרש המסומן.
- **`GameFlow` ו-`AppError`:** מעברי המסכים הכנה → משחק → סיום → תוצאות. לכל שגיאה הודעה בעברית ופעולת התאוששות: פתיחת ההגדרות, ניסיון חוזר או פינוי מקום. שגיאה שאפשר להתאושש ממנה מציגה באנר, והמשחק ממשיך.
- **`SettingsStore`:** שומר את הגדרות המשחק. ערכי שלב 1 נשמרים **כשינויים בלבד** מעל `config/trigger_defaults.json`, כך ש"איפוס" רק מוחק אותם.

### רשימת שחקנים ואלבומים אישיים (`Moments`)
- `roster` בהגדרות: מספר חולצה ושם מלא, עד 30 שחקנים. השמות נשמרים רק בטלפון.
- כשיש רשימה, במצב קבוצה המנוע קורא את מספרי כל השחקנים ומתייג כל רגע (`number:13`).
- בבחירה הסופית כל שחקן ברשימה מקבל מינימום של רגעים, ורק אחר כך השאר נבחרים לפי ציון.
- `PlayerAlbum` בונה אלבום לכל שחקן: תמונות וקליפים, שמירה ושיתוף.
- `CourtArea`: מסמנים את המגרש, ומי שהרגליים שלו מחוץ למגרש (ספסל, קהל) לא נבחר.

### סרטון אישי ושליחה להורים
- `HighlightPlanner` (Moments, נבדק): בונה סרטון של עד 60 שניות לכל שחקן.
  - הקליפים מסודרים לפי סדר המשחק, וכל קליף נחתך סביב הרגע.
  - אם יש יותר מדי קליפים, נשארים הטובים ביותר.
  - בפתיחה מופיעים השם, המספר, שם המשחק והתאריך.
- `HighlightComposer` (camera, iOS): מחבר את הקטעים, מוסיף את הכותרת ומייצא קובץ MP4 ב-1080p.
- `ParentMessage` (Moments, נבדק): ההודעה להורה כוללת טקסט בעברית, את הסרטון האישי ועד 10 התמונות הטובות. אם הוזן טלפון תקין של הורה, נפתחת אפליקציית ההודעות עם הנמען, הטקסט והקבצים, ונשאר רק ללחוץ "שלח". אחרת נפתח תפריט השיתוף (וואטסאפ, מייל ועוד).
- בהגדרות: טלפון הורה לכל שחקן (לא חובה) ושם המשחק. הכול נשמר רק בטלפון.

### סל, לוח תוצאות ומגרש (סימון בהצבה)
- **סל (`HoopMark`):** לוחצים על מרכז הטבעת, ו-+/− משנים את גודלה.
  - `NetMotionDetector` מזהה "כדור עבר ברשת": תנועה מעל הטבעת ואז תנועה ברשת, כשבצדדים אין תנועה (כלומר אין מאבק על ריבאונד).
  - רגעים ליד הסל מקבלים עדיפות של 15%.
- **לוח תוצאות (`ScoreboardMark`):** גוררים מלבן סביב הניקוד שלנו ואחר כך סביב הניקוד של היריבה, ובזמן ההצבה מוצגת קריאה חיה.
  - במשחק הלוח נקרא פעם בשנייה עם `VNRecognizeTextRequest`.
  - `ScoreTracker` מסנן קריאות שגויות: שינוי נספר רק אחרי 2 קריאות זהות, ותיקון הוא שינוי לא סביר שמתקבל רק אחרי 4 קריאות.
- **`BasketLinker`:** משייך כל שינוי בניקוד לאירוע הרשת שקדם לו, כדי לקבל את הזמן המדויק. בלי אירוע רשת הוא מניח שהסל נקלע 2 שניות לפני העדכון בלוח.
  - לכל סל **שלנו** הוא מסמן את הרגע הטוב ביותר ב-2.5 השניות שלפניו. הרגע מקבל את התגית `basket`, וציונו עולה ב-1.
  - האוצר שומר את הסלים קודם, עד חצי מהכמות.
  - האירועים נשמרים ב-`events.json`.
- **מגרש:** 4 פינות (`CourtArea`), ומי שהרגליים שלו מחוץ למגרש לא נבחר. הסימון נגיש מהגדרות או ישירות ממסך ההצבה.

### משחקים קודמים
- כל משחק שהסתיים נשמר בתיקייה משלו. התיקייה מכילה:
  - את התמונות והקליפים;
  - `selection.json`, שבו כל הרגעים שנבחרו (גם כשבחרו רק קליפים);
  - `summary.json`, עם הכותרת, התאריך, רשימת השחקנים והסלים.
- `GameArchive` קורא את המשחקים, מהחדש לישן. משחק שלא הסתיים לא מוצג, וגם לא קבצים שנמחקו.
- במסך הבית יש כפתור **"משחקים קודמים"**. לחיצה על משחק פותחת אותו במסך התוצאות, עם אלבומים, סרטונים אישיים, שליחה להורים ושמירה בתמונות.
- החלקה על משחק מוחקת אותו מהאפליקציה, אחרי אישור. מה שכבר נשמר באפליקציית תמונות לא נמחק.

### יום משחק: אבחון, עמידות ובדיקה
- **`diagnostics.json`:** קובץ שנשמר לכל משחק, בלי תמונות, בלי שמות ובלי טלפונים.
  - מה הוא כולל:
    - מונים ותגיות של הרגעים שנשמרו;
    - זמני עיבוד;
    - חום, סוללה ו-fps, דגימה כל 30 שניות;
    - הפרעות;
    - אירועי רשת וניקוד.
  - איך מקבלים אותו: "שלח קובץ אבחון" במסך התוצאות.
- **הפרעות:**
  - כשהאפליקציה חוזרת לחזית, המצלמה מופעלת מחדש אם נעצרה (`resumeIfNeeded`), ומוצגת ההודעה "הצילום חזר".
  - במסך ההצבה יש תזכורת להפעיל מצב טיסה.
- **משחק שלא הסתיים:** במסך הבית מוצע לשחזר את התמונות הטובות שלו, או למחוק אותו.
- **"בדיקה של 2 דק׳":** צילום קצר שמסתיים לבד.

### סרטון אישי, מגרש ושלט
- **סרטון אישי:**
  - מוזיקה שנוצרת בקוד (`MusicSynth`, בלי רישיון): קצבית, רגועה או בלי מוזיקה. קול המשחק נשמע מתחתיה.
  - סלים מוצגים בהילוך איטי פי 2.
  - בסוף יש כרטיס סיום, למשל "2 סלים · 9 רגעים 🏀".
- **"הצע אוטומטית" בסימון המגרש:** `CourtSuggester` מוצא את צבע הרצפה סביב רגלי השחקנים ומתאים טרפז. זה קורה לבד בסימון הראשון.
- **שלט רחוק:**
  - בטלפון שני עם האפליקציה: מסך הבית ← "שלט רחוק". החיבור הוא ברשת המקומית (MultipeerConnectivity), עם קוד של 4 ספרות שמוצג במסך הצילום.
  - מה אפשר לעשות מהשלט: לסמן רגע (הרגע נשמר תמיד), לעשות הפסקה או להמשיך, ולסיים את המשחק. השלט מציג גם מונה, זמן, סוללה וחום.
  - בטלפון שמצלם: לחצן Bluetooth של מצלמה או כפתור הווליום מסמנים רגע (iOS 17.2 ומעלה).
- **שלט בדפדפן, לכל טלפון (גם אנדרואיד):**
  - האייפון שמצלם מריץ שרת HTTP קטן ברשת המקומית (`WebRemoteServer` / `WebRemoteLogic`). במסך הצילום, לחיצה על "שלט" מציגה קוד QR.
  - הדף מציג את התמונה החיה, בערך 2.5 תמונות בשנייה בגודל 640 פיקסלים, וזה קורה רק כשמישהו צופה. מעליה מצויר סימון המגרש והסל.
  - בדף יש מונה, זמן, סוללה וחום, וכפתורים: סמן רגע, הפסקה או המשך, וסיום.
  - כל בקשה צריכה את הקוד. אחרי 10 ניסיונות עם קוד שגוי השלט ננעל לדקה.
  - שני הטלפונים צריכים להיות באותה רשת. ההמלצה: נקודה חמה מהטלפון השני, והאייפון במצב טיסה עם Wi-Fi דלוק.

### `AppUI` (`ui/`, SwiftUI, iOS בלבד)
- **`RootView` (הכנה):** תצוגה חיה, מסגרות סביב השחקנים, מד איכות, לחיצה על שחקן לבחירת צבע החולצה, ופתיח עם המלצות ההצבה.
- **`LivePreviewScreen`:** תצוגה חיה וסימון המגרש או ה-ROI. מציג:
  - מונה תמונות, מצב הטריגר וה-cooldown
  - חום, סוללה ומצב חיסכון
  - באנרים ומסך שגיאה

  אחרי דקה בלי נגיעה המסך מתעמעם (מצב משחק).
- **`SettingsScreen`:** מי ומה מצלמים, רשימת שחקנים, זום, סימון מגרש, מתג חיסכון. בתוך "מתקדם": ספי שלב 1, cooldown, תדירות זיהוי, ROI ואיפוס.
- **`ResultsScreen`:** גלריה, אלבומים אישיים, שמירה לתמונות (הרשאת הוספה בלבד) ושיתוף.
- **`GameViewModel`:** מחבר את הכול: מצלמת הכנה, `AutoCaptureSession`, טלמטריה ומדיניות העומס כל 2 שניות.

### האפליקציה ובנייה בענן
- `app/project.yml` (XcodeGen): `brew install xcodegen && cd app && xcodegen`. יוצר פרויקט Xcode עם הרשאות מצלמה ותמונות, ותצוגה לרוחב בלבד.
- `.github/workflows/ios.yml`: בכל push נבנים על Mac בענן של GitHub החבילה, הבדיקות והאפליקציה, בלי חתימה. כך הקוד של האייפון עובר קימפול גם בלי Mac.

## בנייה ובדיקות

```bash
swift build
swift test                 # XCTest; גם מ-Xcode: File > Open > Package.swift
```

## Replay validator

```bash
swift run replay-validator --synthetic
swift run replay-validator --frames recorded/ --fps 30 --events events.json --modes combined,motion_only
swift run replay-validator --video game.mov --events events.json      # AVFoundation (macOS)
swift run replay-validator --export-synthetic out/frames             # PPM + events.json
```

הפורמט של `events.json` מתועד ב-`tools/replay_validator/Kit/GroundTruth.swift`, והוא זהה לגרסת ה-Python.
על הקליפ הסינתטי, Swift ו-Python מפיקות דוח זהה: מצב משולב 5/5 אירועים, 0 צילומים בהפסקות ו-44 ריצות מודל.

## הערות ומגבלות

- ה-ROI בקונפיג הוא דוגמה בלבד, וצריך לכייל אותו לכל התקנה.
- `ColorBallDetector` מיועד לבדיקות בלבד. לשימוש אמיתי צריך מודל CoreML מאומן ב-`models/`.
- הקוד ב-`trigger/Apple` וחלקי ה-AVFoundation/ImageIO ב-Kit עטופים ב-`#if canImport(...)`, ולכן נבנים רק על macOS/iOS.
