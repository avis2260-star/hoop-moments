"""Static RTL gallery to pick the photos/clips to keep (opens from disk, no server)."""

from __future__ import annotations

import html
import json
from pathlib import Path

TAG_HE = {"jump": "קפיצה", "arms_up": "ידיים למעלה", "speed": "מהירות", "ball": "כדור"}

PAGE = """<!DOCTYPE html>
<html lang="he" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<style>
:root {{ color-scheme: light dark; --accent:#e8590c; }}
* {{ box-sizing: border-box; }}
body {{ margin:0; font-family: system-ui, "Segoe UI", Arial, sans-serif; background:Canvas; color:CanvasText; }}
header {{ position:sticky; top:0; z-index:2; display:flex; flex-wrap:wrap; gap:.75rem; align-items:center;
  padding:.75rem 1rem; background:Canvas; border-block-end:1px solid color-mix(in srgb, CanvasText 15%, transparent); }}
header h1 {{ font-size:1.1rem; margin:0; margin-inline-end:auto; }}
button {{ font:inherit; padding:.45rem .9rem; border-radius:.5rem; border:1px solid color-mix(in srgb, CanvasText 25%, transparent);
  background:transparent; color:inherit; cursor:pointer; }}
button.primary {{ background:var(--accent); border-color:var(--accent); color:white; }}
main {{ display:grid; grid-template-columns:repeat(auto-fill, minmax(180px, 1fr)); gap:.75rem; padding:1rem; }}
.card {{ position:relative; border-radius:.6rem; overflow:hidden; outline:3px solid transparent;
  background:color-mix(in srgb, CanvasText 6%, transparent); }}
.card.sel {{ outline-color:var(--accent); }}
.card img {{ display:block; inline-size:100%; aspect-ratio:4/5; object-fit:cover; cursor:zoom-in; }}
.meta {{ display:flex; flex-wrap:wrap; gap:.3rem; align-items:center; padding:.45rem .55rem; font-size:.8rem; }}
.meta time {{ font-variant-numeric:tabular-nums; font-weight:600; margin-inline-end:auto; }}
.tag {{ padding:.05rem .4rem; border-radius:1rem; background:color-mix(in srgb, var(--accent) 18%, transparent); }}
.pick {{ position:absolute; inset-block-start:.4rem; inset-inline-start:.4rem; inline-size:1.6rem; block-size:1.6rem; accent-color:var(--accent); }}
.links {{ display:flex; gap:.6rem; padding:0 .55rem .5rem; font-size:.8rem; }}
.links a {{ color:inherit; }}
dialog {{ max-inline-size:95vw; max-block-size:95vh; padding:0; border:0; background:black; }}
dialog img, dialog video {{ display:block; max-inline-size:95vw; max-block-size:90vh; }}
</style></head><body>
<header><h1>{title}</h1><span id="count">0 נבחרו</span>
<button onclick="setAll(true)">בחר הכל</button><button onclick="setAll(false)">נקה</button>
<button class="primary" onclick="download()">שמור בחירה (selection.json)</button></header>
<main>{cards}</main>
<dialog id="dlg" onclick="this.close()"></dialog>
<script>
const KEY = "moments-selection:" + location.pathname;
const saved = new Set(JSON.parse(localStorage.getItem(KEY) || "[]"));
const boxes = [...document.querySelectorAll(".pick")];
function sync() {{
  const sel = boxes.filter(b => b.checked).map(b => b.value);
  boxes.forEach(b => b.closest(".card").classList.toggle("sel", b.checked));
  document.getElementById("count").textContent = sel.length + " נבחרו";
  localStorage.setItem(KEY, JSON.stringify(sel));
  return sel;
}}
boxes.forEach(b => {{ b.checked = saved.has(b.value); b.addEventListener("change", sync); }});
function setAll(v) {{ boxes.forEach(b => b.checked = v); sync(); }}
function download() {{
  const blob = new Blob([JSON.stringify(sync(), null, 2)], {{type: "application/json"}});
  const a = Object.assign(document.createElement("a"), {{href: URL.createObjectURL(blob), download: "selection.json"}});
  a.click();
}}
function show(src, video) {{
  const d = document.getElementById("dlg");
  d.innerHTML = video ? `<video src="${{src}}" controls autoplay></video>` : `<img src="${{src}}" alt="">`;
  d.showModal();
}}
sync();
</script></body></html>
"""


def write_gallery(out_dir: Path, title: str = "רגעים נבחרים") -> Path:
    records = json.loads((out_dir / "moments.json").read_text(encoding="utf-8"))
    cards = []
    for r in records:
        stem = html.escape(r["stem"])
        mm, ss = divmod(int(r["t"]), 60)
        tags = "".join(f'<span class="tag">{TAG_HE.get(t, t)}</span>' for t in r["tags"])
        clip = f'<a href="#" onclick="show(\'clips/{stem}.mp4\', true); return false">קליפ</a>' if r.get("clip") else ""
        cards.append(
            f'<div class="card"><input class="pick" type="checkbox" value="{stem}" aria-label="בחר {stem}">'
            f'<img loading="lazy" src="thumbs/{stem}.jpg" alt="רגע {r["n"]}" onclick="show(\'crops/{stem}.jpg\')">'
            f'<div class="meta"><time>{mm:02d}:{ss:02d}</time>{tags}</div>'
            f'<div class="links"><a href="#" onclick="show(\'photos/{stem}.jpg\'); return false">פריים מלא</a>{clip}</div></div>'
        )
    path = out_dir / "gallery.html"
    path.write_text(PAGE.format(title=html.escape(f"{title} ({len(records)})"), cards="\n".join(cards)), encoding="utf-8")
    return path


def collect(out_dir: Path, selection: Path, dest: Path) -> int:
    """Copy the chosen photos, crops and clips into `dest`."""
    import shutil

    stems = json.loads(selection.read_text(encoding="utf-8"))
    n = 0
    for sub in ("photos", "crops", "clips"):
        (dest / sub).mkdir(parents=True, exist_ok=True)
        for stem in stems:
            for ext in (".jpg", ".mp4"):
                src = out_dir / sub / f"{stem}{ext}"
                if src.exists():
                    shutil.copy2(src, dest / sub / src.name)
                    n += 1
    return n
