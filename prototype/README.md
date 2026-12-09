# prototype/moments: רגעים יפים מסרטון של מצלמה נייחת (גרסת בדיקה ל-PC)

מטרה: לבדוק על צילומים אמיתיים את הרעיון של האפליקציה, לפני שבונים אותה לאייפון. הכלי מקבל סרטון ממצלמה נייחת, מוצא רגעים יפים של שחקן או של קבוצה לפי צבע החולצה, ומפיק כ-100 תמונות וקליפים לבחירה.

הלוגיקה (ציון, בחירה ופיזור) תועבר אחר כך לחבילת ה-Swift. באייפון זיהוי האנשים והתנוחות ייעשה ב-Vision של Apple.

## התקנה (פעם אחת)

```powershell
cd prototype
python -m venv .venv
.venv\Scripts\python -m pip install torch torchvision --index-url https://download.pytorch.org/whl/cu130
.venv\Scripts\python -m pip install ultralytics lap
```

## שימוש

```powershell
# 1. ניתוח (החלק הכבד, רץ על כרטיס המסך). כמה קבצי פרק נקראים כציר זמן אחד
.venv\Scripts\python -m moments analyze game.mov --out out\game1 --court "427,549 1361,418 1866,483 1342,1076 737,1062"

# 2. צבעי החולצות: מפיק out\game1\teams.jpg עם מספר לכל צבע
.venv\Scripts\python -m moments teams out\game1

# 3א. קבוצה שלמה (לפי מספר הצבע מ-teams.jpg, או קוד צבע)
.venv\Scripts\python -m moments pick out\game1 --team 0 --count 100 --exclude 0-120

# 3ב. שחקן בודד: קודם דף שחקנים, ואז בחירת המספרים שלו
.venv\Scripts\python -m moments players out\game1 --team 0
.venv\Scripts\python -m moments pick out\game1 --player 12,57 --name player12

# 4. פתח out\game1\moments\gallery.html, סמן ולחץ "שמור בחירה", ואז:
.venv\Scripts\python -m moments collect out\game1\moments selection.json D:\photos\game1
```

- `--court`: פוליגון של המגרש בפיקסלים של הסרטון. מסנן אנשים על הספסל וביציע.
- `--exclude`: טווחי זמן לדילוג (חימום, מחצית), בשניות.
- `--no-clips` / `--no-refine`: מהיר יותר, בלי קליפים או בלי חיפוש הפריים החד ביותר.

## איך נבחר רגע

- **ציון פעולה:** קפיצה (קרסוליים ומותניים מעל הממוצע המקומי, בלי שינוי גודל שמעיד על תנועה לעומק), ידיים מעל הכתפיים, מהירות, וקרבת כדור לידיים.
- **ציון איכות:** גודל השחקן, חדות, הסתרה על ידי שחקנים אחרים, חיתוך בקצה הפריים.
- **בחירה:** רגע אחד לכל חלון של 2.5 שניות, פיזור לאורך המשחק (תקרה לכל 5 דקות), ותקרה לכל מסלול שחקן.
- **ליטוש:** סביב כל רגע נבחר הפריים החד והגבוה ביותר מתוך הסרטון המלא (60 פריימים בשנייה).

## מגבלות ידועות

- **שחקן בודד:** הזיהוי מבוסס על מעקב. כשהמעקב נשבר הכלי מנסה לחבר אותו מחדש, אבל שחקנים מאותה קבוצה נראים זהים. זיהוי לפי מספר חולצה עוד לא קיים.
- **רזולוציה:** במצלמה רחבה השחקנים קטנים, ולכן התמונות החתוכות ברזולוציה נמוכה. אייפון ב-4K בזום 1x ייתן תוצאה טובה בהרבה.

## בדיקות

```powershell
python -m unittest discover -s tests -t .
```
