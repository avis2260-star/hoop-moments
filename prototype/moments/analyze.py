"""Pass 1 (the only GPU-heavy step): person pose + tracking (+ optional ball) at a reduced rate.

Writes <out>/detections.jsonl.gz — one line per analysed frame — so scoring and selection
can be re-run in seconds with different settings.
"""

from __future__ import annotations

import gzip
import json
import time
from pathlib import Path

import numpy as np

from . import features as F
from .video import Timeline, iter_frames

SPORTS_BALL = 32  # COCO class id


def _load_models(pose_model: str, ball_model: str | None):
    from ultralytics import YOLO  # imported lazily: heavy

    pose = YOLO(pose_model)
    ball = YOLO(ball_model) if ball_model else None
    return pose, ball


def analyze(tl: Timeline, out_dir: Path, *, fps: float = 10.0, start: float = 0.0, duration: float | None = None,
            court: np.ndarray | None = None, pose_model: str = "yolo11m-pose.pt", ball_model: str | None = "yolo11m.pt",
            imgsz: int = 1280, analysis_width: int = 1920, min_height: int = 40, log=print) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    pose, ball = _load_models(pose_model, ball_model)
    scale = tl.width / min(analysis_width, tl.width)  # analysis px -> source px
    path = out_dir / "detections.jsonl.gz"
    meta = {"timeline": tl.to_json(), "fps": fps, "start": start, "duration": duration, "court": None if court is None else court.tolist(),
            "pose_model": pose_model, "ball_model": ball_model, "imgsz": imgsz}
    (out_dir / "analysis.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")

    t_start, n = time.time(), 0
    with gzip.open(path, "wt", encoding="utf-8") as fh:
        for frame, t in iter_frames(tl, fps, start, duration, width=min(analysis_width, tl.width)):
            res = pose.track(frame, persist=True, imgsz=imgsz, conf=0.25, classes=[0], tracker="bytetrack.yaml",
                             verbose=False, half=True)[0]
            people = []
            if res.boxes is not None and res.boxes.id is not None:
                boxes = res.boxes.xyxy.cpu().numpy()
                ids = res.boxes.id.cpu().numpy().astype(int)
                confs = res.boxes.conf.cpu().numpy()
                kpts = res.keypoints.data.cpu().numpy() if res.keypoints is not None else None
                for i in range(len(ids)):
                    b = boxes[i]
                    if b[3] - b[1] < min_height / scale:
                        continue
                    k = kpts[i] if kpts is not None else None
                    foot = ((b[0] + b[2]) / 2 * scale, b[3] * scale)
                    lab = F.jersey_lab(frame, b, k)
                    people.append({
                        "id": int(ids[i]),
                        "b": [round(float(v) * scale, 1) for v in b],
                        "c": round(float(confs[i]), 3),
                        "k": None if k is None else [[round(float(x) * scale, 1), round(float(y) * scale, 1), round(float(c), 2)] for x, y, c in k],
                        "j": None if lab is None else [round(float(v), 1) for v in lab],
                        "s": round(F.sharpness(frame, b), 1),
                        "in": F.point_in_polygon(foot, court),
                    })
            balls = []
            if ball is not None:
                bres = ball.predict(frame, imgsz=imgsz, conf=0.15, classes=[SPORTS_BALL], verbose=False, half=True)[0]
                for bb, cc in zip(bres.boxes.xyxy.cpu().numpy(), bres.boxes.conf.cpu().numpy()):
                    balls.append([round(float(v) * scale, 1) for v in bb] + [round(float(cc), 3)])
            fh.write(json.dumps({"t": round(t, 3), "p": people, "ball": balls}, separators=(",", ":")) + "\n")
            n += 1
            if n % 200 == 0:
                el = time.time() - t_start
                log(f"  analysed {n} frames (t={t / 60:.1f} min) - {n / el:.1f} frames/s")
    log(f"analysis done: {n} frames in {time.time() - t_start:.0f}s -> {path}")
    return path


def load(out_dir: Path) -> tuple[dict, list[dict]]:
    meta = json.loads((out_dir / "analysis.json").read_text(encoding="utf-8"))
    with gzip.open(out_dir / "detections.jsonl.gz", "rt", encoding="utf-8") as fh:
        frames = [json.loads(line) for line in fh]
    return meta, frames
