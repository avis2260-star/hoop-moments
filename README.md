# צילום אוטומטי בכדורסל – שלב 1: לוגיקת הטריגר (Swift Package)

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
