"""'Pro photographer' finishing for chosen moments.

1. Frame straight from the source video with proper HDR (HLG/PQ) -> SDR tone mapping.
2. Composition like a sports photographer: subject fills ~80 % of a 4:5 frame, a little headroom,
   lead room in the direction the player faces, ball kept in frame, never cut at a joint.
3. AI super-resolution (Real-ESRGAN general x4v3) to ~2000 px tall.
4. Shallow depth of field: person mask (YOLO seg) keeps the player sharp, the background is blurred
   progressively away from the floor plane at the player's feet (like a 200 mm f/2.8).
5. Grade: local contrast, gentle S-curve, vibrance, slight warmth, soft vignette.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import cv2
import numpy as np

from . import features as F
from .video import FFMPEG, Timeline

WEIGHTS = Path(__file__).resolve().parent.parent / "weights" / "realesr-general-x4v3.pth"
TONEMAP = ("zscale=t=linear:npl=203,format=gbrpf32le,zscale=p=bt709,tonemap=tonemap=hable:desat=0,"
           "zscale=t=bt709:m=bt709:r=pc,format=bgr24")


def is_hdr(path: str) -> bool:
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=color_transfer",
                          "-of", "csv=p=0", path], capture_output=True, text=True).stdout.strip()
    return out in ("arib-std-b67", "smpte2084")


def source_frame(tl: Timeline, t: float) -> np.ndarray:
    """Full-resolution frame at timeline time t, tone-mapped when the source is HDR."""
    for ch in tl.chapters:
        if ch.offset <= t < ch.offset + ch.duration:
            break
    else:
        ch = tl.chapters[-1]
    vf = TONEMAP if is_hdr(ch.path) else "format=bgr24"
    raw = subprocess.run([FFMPEG, "-v", "error", "-ss", f"{t - ch.offset:.3f}", "-i", ch.path, "-frames:v", "1",
                          "-vf", vf, "-f", "rawvideo", "-"], capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.uint8).reshape(tl.height, tl.width, 3).copy()


class Models:
    def __init__(self):
        import torch
        from spandrel import ModelLoader
        from ultralytics import YOLO

        self.torch = torch
        self.seg = YOLO("yolo11m-seg.pt")
        self.pose = YOLO("yolo11m-pose.pt")
        self.det = YOLO("yolo11m.pt")
        self.sr = ModelLoader().load_from_file(str(WEIGHTS)).cuda().eval().half()

    def upscale(self, img: np.ndarray) -> np.ndarray:
        t = self.torch.from_numpy(img[:, :, ::-1].copy()).permute(2, 0, 1).unsqueeze(0).cuda().half() / 255
        with self.torch.no_grad():
            out = self.sr(t)
        return (out.squeeze(0).permute(1, 2, 0).float().clamp(0, 1).cpu().numpy()[:, :, ::-1] * 255).round().astype(np.uint8)


def _shirt_lab(frame: np.ndarray, mask: np.ndarray, box: np.ndarray):
    """Median Lab of the saturated half of the mask pixels in the torso band of the box."""
    x1, y1, x2, y2 = box.astype(int)
    h = y2 - y1
    band = (slice(max(0, y1 + int(0.2 * h)), max(0, y1 + int(0.55 * h))), slice(max(0, x1), max(0, x2)))
    px = frame[band][mask[band] > 0]
    if len(px) < 20:
        return None
    lab8 = cv2.cvtColor(px.reshape(-1, 1, 3), cv2.COLOR_BGR2LAB).reshape(-1, 3).astype(float)
    lab = np.column_stack([lab8[:, 0] * 100 / 255, lab8[:, 1] - 128, lab8[:, 2] - 128])
    c = np.hypot(lab[:, 1], lab[:, 2])
    return np.median(lab[c >= np.median(c)], axis=0)


def _subject(models: Models, frame: np.ndarray, box: list, team: np.ndarray | None = None):
    """Mask, tight box, facing direction (-1 left, 0 unknown, +1 right) and ball box of the moment's player.
    The player is the person overlapping the moment's box whose shirt matches `team` (overlapping players
    are common: a defender, a referee)."""
    target = np.array(box, float)
    res = models.seg.predict(frame, imgsz=1280, classes=[0], conf=0.25, verbose=False, retina_masks=True)[0]
    mask = None
    if res.masks is not None and len(res.boxes):
        best, best_score = None, 0.0
        for j, b in enumerate(res.boxes.xyxy.cpu().numpy()):
            iou = F.box_iou(target, b)
            if iou < 0.1:
                continue
            m = (res.masks.data[j].cpu().numpy() > 0.5).astype(np.uint8)
            if m.shape != frame.shape[:2]:
                m = cv2.resize(m, (frame.shape[1], frame.shape[0]), interpolation=cv2.INTER_NEAREST)
            score = iou
            if team is not None:
                lab = _shirt_lab(frame, m, b)
                score *= 1.0 if lab is not None and F.team_distance(lab, team) <= 22 else 0.15
            if score > best_score:
                best, best_score = m, score
        if best is not None and best_score > 0.08:
            mask = best
    if mask is None:
        mask = np.zeros(frame.shape[:2], np.uint8)
        x1, y1, x2, y2 = target.astype(int)
        cv2.ellipse(mask, ((x1 + x2) // 2, (y1 + y2) // 2), ((x2 - x1) // 2, (y2 - y1) // 2), 0, 0, 360, 1, -1)
    ys, xs = np.nonzero(mask)
    tight = np.array([xs.min(), ys.min(), xs.max(), ys.max()], float) if len(xs) else target

    facing = 0
    pres = models.pose.predict(frame, imgsz=1280, classes=[0], conf=0.25, verbose=False)[0]
    if pres.keypoints is not None and len(pres.boxes):
        ious = [F.box_iou(tight, b) for b in pres.boxes.xyxy.cpu().numpy()]
        j = int(np.argmax(ious))
        if ious[j] > 0.3:
            k = pres.keypoints.data[j].cpu().numpy()
            if k[F.NOSE, 2] > 0.5 and k[F.L_SHO, 2] > 0.5 and k[F.R_SHO, 2] > 0.5:
                d = k[F.NOSE, 0] - (k[F.L_SHO, 0] + k[F.R_SHO, 0]) / 2
                w = abs(k[F.L_SHO, 0] - k[F.R_SHO, 0]) + 1
                facing = int(np.sign(d)) if abs(d) > 0.25 * w else 0

    ball = None
    dres = models.det.predict(frame, imgsz=1280, classes=[32], conf=0.2, verbose=False)[0]
    h = tight[3] - tight[1]
    for b in dres.boxes.xyxy.cpu().numpy():
        c = np.array([(b[0] + b[2]) / 2, (b[1] + b[3]) / 2])
        if tight[0] - 0.5 * h < c[0] < tight[2] + 0.5 * h and tight[1] - 0.6 * h < c[1] < tight[3]:
            ball = b
            cv2.circle(mask, tuple(c.astype(int)), int((b[2] - b[0]) / 2 + 2), 1, -1)
            break
    return mask, tight, facing, ball


def compose(frame_shape, tight: np.ndarray, facing: int, ball, aspect: float = 4 / 5, fill: float = 0.80):
    """4:5 crop: subject (+ ball) fills `fill` of the height, 7 % headroom, lead room toward `facing`."""
    H, W = frame_shape[:2]
    x1, y1, x2, y2 = tight
    if ball is not None:
        x1, y1, x2, y2 = min(x1, ball[0]), min(y1, ball[1]), max(x2, ball[2]), max(y2, ball[3])
    sh, sw = y2 - y1, x2 - x1
    ch = sh / fill
    cw = ch * aspect
    if sw / cw > 0.85:                      # wide pose (arms out, lay-up): fit width instead
        cw = sw / 0.85
        ch = cw / aspect
    ch, cw = min(ch, H), min(cw, W)
    if cw / ch > aspect:
        cw = ch * aspect
    else:
        ch = cw / aspect
    top = y1 - 0.07 * ch
    if top + ch < y2 + 0.03 * ch:           # feet must stay in
        top = y2 + 0.03 * ch - ch
    cx = (x1 + x2) / 2
    left = cx - cw * (0.5 - 0.12 * facing)  # facing right -> subject left of centre, room ahead
    left = float(np.clip(left, 0, W - cw))
    top = float(np.clip(top, 0, H - ch))
    return int(round(left)), int(round(top)), int(round(cw)), int(round(ch))


def depth_of_field(img: np.ndarray, mask: np.ndarray, feet_y: float) -> np.ndarray:
    H, W = img.shape[:2]
    m = cv2.dilate(mask.astype(np.float32), np.ones((5, 5), np.uint8))
    m = cv2.GaussianBlur(m, (0, 0), max(1.5, H * 0.004))
    blur = cv2.GaussianBlur(img, (0, 0), H * 0.012)
    rows = np.abs(np.arange(H, dtype=np.float32) - feet_y) / (0.35 * H)
    strength = np.clip(rows, 0.3, 1.0)[:, None, None]   # floor at the player's feet stays sharper
    bg = img * (1 - strength) + blur * strength
    out = img * m[:, :, None] + bg * (1 - m[:, :, None])
    return out.clip(0, 255).astype(np.uint8)


def grade(img: np.ndarray) -> np.ndarray:
    lab = cv2.cvtColor(img, cv2.COLOR_BGR2LAB)
    l, a, b = cv2.split(lab)
    clahe = cv2.createCLAHE(clipLimit=1.6, tileGridSize=(8, 8)).apply(l)
    l = cv2.addWeighted(l, 0.5, clahe, 0.5, 0)
    x = l.astype(np.float32) / 255
    curve = np.clip(0.5 + (x - 0.5) * 1.08 + 0.06 * np.sin((x - 0.5) * np.pi), 0, 1)  # gentle S-curve
    l = (curve * 255).astype(np.uint8)
    out = cv2.cvtColor(cv2.merge([l, a, b]), cv2.COLOR_LAB2BGR)
    hsv = cv2.cvtColor(out, cv2.COLOR_BGR2HSV).astype(np.float32)
    s = hsv[:, :, 1] / 255
    hsv[:, :, 1] = np.clip(s + 0.35 * s * (1 - s), 0, 1) * 255     # vibrance: lifts muted colours most
    out = cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR).astype(np.float32)
    out[:, :, 2] *= 1.02                                             # a touch warmer
    out[:, :, 0] *= 0.98
    H, W = out.shape[:2]
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    r = np.sqrt(((xx - W / 2) / (W / 2)) ** 2 + ((yy - H / 2) / (H / 2)) ** 2)
    out *= (1 - 0.18 * np.clip(r - 0.55, 0, 1) ** 1.5)[:, :, None]    # soft vignette
    return out.clip(0, 255).astype(np.uint8)


def unsharp(img: np.ndarray, amount: float = 0.35) -> np.ndarray:
    blur = cv2.GaussianBlur(img, (0, 0), 1.2)
    return cv2.addWeighted(img, 1 + amount, blur, -amount, 0)


def finish(models: Models, tl: Timeline, rec: dict, team: np.ndarray | None = None,
           target_height: int = 2000, max_upscale: float = 4.0) -> tuple[np.ndarray, dict]:
    frame = source_frame(tl, rec["t"])
    mask, tight, facing, ball = _subject(models, frame, rec["box"], team)
    # small players: wider frame instead of inventing detail (AI upscale beyond ~4x looks painted)
    sh = tight[3] - tight[1]
    fill = 0.80 if sh * max_upscale / 0.80 >= target_height else max(0.45, sh * max_upscale / target_height)
    left, top, cw, ch = compose(frame.shape, tight, facing, ball, fill=fill)
    crop = frame[top:top + ch, left:left + cw]
    mcrop = mask[top:top + ch, left:left + cw]
    up = models.upscale(crop)
    target_height = int(min(target_height, ch * max_upscale))
    up = cv2.resize(up, (int(cw * target_height / ch), target_height),
                    interpolation=cv2.INTER_AREA if up.shape[0] > target_height else cv2.INTER_CUBIC)
    m = cv2.resize(mcrop.astype(np.float32), (up.shape[1], up.shape[0]), interpolation=cv2.INTER_LINEAR)
    feet = (tight[3] - top) / ch * up.shape[0]
    out = grade(depth_of_field(unsharp(up), m, feet))
    info = {"crop": [left, top, cw, ch], "facing": facing, "fill": round(fill, 2), "ball": ball is not None,
            "source_px": int(tight[3] - tight[1]), "out": [out.shape[1], out.shape[0]]}
    return out, info


def _write(path: Path, img: np.ndarray, q: int = 95):
    ok, buf = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, q])
    buf.tofile(str(path))


def run(out_dir: Path, numbers: list[int], name: str = "pro", team_color: str | None = None, log=print) -> Path:
    from .analyze import load

    meta, _ = load(out_dir)
    tl = Timeline.from_json(meta["timeline"])
    moments_dir = out_dir / "moments"
    recs = {r["n"]: r for r in json.loads((moments_dir / "moments.json").read_text(encoding="utf-8"))}
    dest = out_dir / name
    dest.mkdir(exist_ok=True)
    models = Models()
    team = F.hex_to_lab(team_color) if team_color else None
    done = []
    for n in numbers:
        r = recs[n]
        img, info = finish(models, tl, r, team)
        _write(dest / f"{r['stem']}_pro.jpg", img)
        before = cv2.imdecode(np.fromfile(str(moments_dir / "crops" / f"{r['stem']}.jpg"), np.uint8), 1)
        _write(dest / f"{r['stem']}_before.jpg", before)
        done.append({"n": n, "stem": r["stem"], **info})
        log(f"  {n}: {info}")
    (dest / "pro.json").write_text(json.dumps(done, indent=2), encoding="utf-8")
    page = dest / "compare.html"
    cards = "\n".join(
        f'<figure><div class="pair"><img src="{d["stem"]}_before.jpg" alt="לפני"><img src="{d["stem"]}_pro.jpg" alt="אחרי"></div>'
        f'<figcaption>רגע {d["n"]}: לפני (שמאל) / אחרי (ימין)</figcaption></figure>' for d in done)
    page.write_text(f"""<!DOCTYPE html><html lang="he" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>לפני / אחרי</title>
<style>body{{margin:0;padding:1rem;font-family:system-ui,"Segoe UI",sans-serif;background:#111;color:#eee}}
h1{{font-size:1.2rem}} figure{{margin:0 0 2rem}} .pair{{display:flex;gap:.5rem;direction:ltr}}
.pair img{{flex:1;min-width:0;height:80vh;object-fit:contain;background:#000;cursor:zoom-in}}
figcaption{{margin-top:.4rem;opacity:.8}}</style></head><body><h1>עיבוד מקצועי: לפני / אחרי</h1>{cards}
<script>document.querySelectorAll('.pair img').forEach(i=>i.onclick=()=>window.open(i.src))</script></body></html>""",
                    encoding="utf-8")
    return page
