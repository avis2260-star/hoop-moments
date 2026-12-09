# צילום אוטומטי בכדורסל – שלב 1 (טריגר) ושלב 2 (מצלמה וצילום) – Swift Package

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
