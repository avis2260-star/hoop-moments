"""Pass 3: for each chosen moment, find the best full-rate frame and write photo, crop and clip."""

from __future__ import annotations

import json
from pathlib import Path

import cv2
import numpy as np

from . import features as F
from .picking import Moment
from .video import Timeline, cut_clip, read_window


def _imwrite(path: Path, img: np.ndarray, quality: int = 95) -> None:
    ok, buf = cv2.imencode(path.suffix, img, [cv2.IMWRITE_JPEG_QUALITY, quality])
    if not ok:
        raise IOError(path)
    buf.tofile(str(path))  # works with non-ASCII paths


def _portrait_crop(frame: np.ndarray, box: list) -> np.ndarray:
    H, W = frame.shape[:2]
    x1, y1, x2, y2 = box
    bh = y2 - y1
    ch = int(min(H, max(2.3 * bh, 360)))
    cw = int(min(W, ch * 4 / 5))
    cx, cy = (x1 + x2) / 2, y1 + 0.45 * bh
    left = int(np.clip(cx - cw / 2, 0, W - cw))
    top = int(np.clip(cy - ch / 2, 0, H - ch))
    return frame[top:top + ch, left:left + cw]


def _refine(pose, frames: list[tuple[np.ndarray, float]], box: list) -> tuple[np.ndarray, float, list]:
    """Pick the frame where the subject is highest / most extended and sharpest."""
    target = np.array(box, float)
    best = None
    imgs = [f for f, _ in frames]
    results = pose.predict(imgs, imgsz=1280, conf=0.25, classes=[0], verbose=False, half=True) if pose else [None] * len(imgs)
    cands = []
    for (frame, t), res in zip(frames, results):
        b, k = target, None
        if res is not None and res.boxes is not None and len(res.boxes):
            boxes = res.boxes.xyxy.cpu().numpy()
            ious = [F.box_iou(target, bb) for bb in boxes]
            j = int(np.argmax(ious))
            if ious[j] > 0.2:
                b = boxes[j]
                k = res.keypoints.data.cpu().numpy()[j] if res.keypoints is not None else None
        h = max(b[3] - b[1], 1)
        cands.append((frame, t, b, k, h))
    ankles = [F.ankle_y(k) for *_, k, _ in cands if k is not None]
    floor = max((a for a in ankles if a is not None), default=None)
    for frame, t, b, k, h in cands:
        lift = 0.0
        if k is not None:
            a = F.ankle_y(k)
            if a is not None and floor is not None:
                lift = (floor - a) / h
            lift += 0.5 * F.arms_up(k, h)
        value = F.sharpness(frame, b) * (1 + 3 * lift)
        if best is None or value > best[0]:
            best = (value, frame, t, b)
    _, frame, t, b = best
    return frame, t, [float(v) for v in b]


def export_moments(tl: Timeline, moments: list[Moment], out_dir: Path, *, clips: bool = True, refine: bool = True,
                   clip_before: float = 3.0, clip_after: float = 2.0, log=print) -> Path:
    pose = None
    if refine:
        from ultralytics import YOLO
        pose = YOLO("yolo11m-pose.pt")
    dirs = {name: out_dir / name for name in ("photos", "crops", "thumbs", "clips")}
    for d in dirs.values():
        d.mkdir(parents=True, exist_ok=True)

    records = []
    for n, m in enumerate(moments, 1):
        window = read_window(tl, m.t - 0.25, m.t + 0.25)
        if not window:
            continue
        frame, t, box = _refine(pose, window, m.box) if refine else (window[len(window) // 2][0], m.t, m.box)
        stem = f"{n:03d}_{int(t // 60):02d}m{int(t % 60):02d}s"
        _imwrite(dirs["photos"] / f"{stem}.jpg", frame)
        crop = _portrait_crop(frame, box)
        _imwrite(dirs["crops"] / f"{stem}.jpg", crop)
        thumb = cv2.resize(crop, (int(crop.shape[1] * 400 / crop.shape[0]), 400), interpolation=cv2.INTER_AREA)
        _imwrite(dirs["thumbs"] / f"{stem}.jpg", thumb, 85)
        clip = None
        if clips:
            clip = cut_clip(tl, t - clip_before, t + clip_after, dirs["clips"] / f"{stem}.mp4").name
        records.append({"n": n, "t": round(t, 3), "stem": stem, "track": m.track, "score": round(m.score, 3),
                        "tags": m.tags, "cues": m.cues, "box": [round(v, 1) for v in box], "clip": clip,
                        "crop_size": [crop.shape[1], crop.shape[0]]})
        if n % 10 == 0:
            log(f"  exported {n}/{len(moments)}")
    path = out_dir / "moments.json"
    path.write_text(json.dumps(records, indent=2, ensure_ascii=False), encoding="utf-8")
    return path
