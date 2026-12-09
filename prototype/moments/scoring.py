"""Per-detection "nice moment" score from pose, motion, ball proximity and image quality."""

from __future__ import annotations

from bisect import bisect_left, bisect_right
from collections import defaultdict
from dataclasses import dataclass, field

import numpy as np

from . import features as F


@dataclass
class Scored:
    t: float
    track: int
    box: list
    score: float
    action: float
    quality: float
    cues: dict = field(default_factory=dict)  # jump / arms / speed / ball, each 0..1


def _window_median(ts: list[float], vals: list[float | None], i: int, half: float) -> float | None:
    """Median over a window centred on i with the SAME number of samples on each side (at most
    +-half seconds). An asymmetric window shifts the median, which turns steady motion toward or
    away from the camera into a fake 'jump' near a track's start or end."""
    lo, hi = bisect_left(ts, ts[i] - half - 1e-9), bisect_right(ts, ts[i] + half + 1e-9)
    k = min(i - lo, hi - 1 - i)
    if k < 2:
        return None
    v = [x for x in vals[i - k:i + k + 1] if x is not None]
    return float(np.median(v)) if len(v) >= 5 else None


def score_frames(frames: list[dict], subjects: set[int] | None = None, frame_size: tuple[int, int] | None = None) -> list[Scored]:
    """Score every on-court detection (restricted to `subjects` track ids if given)."""
    tracks: dict[int, list[tuple[dict, dict]]] = defaultdict(list)
    for fr in frames:
        for p in fr["p"]:
            if p["in"] and p["k"] is not None and (subjects is None or p["id"] in subjects):
                tracks[p["id"]].append((fr, p))

    out: list[Scored] = []
    W, H = frame_size or (10**9, 10**9)
    for tid, items in tracks.items():
        ts = [fr["t"] for fr, _ in items]
        kps = [np.array(p["k"]) for _, p in items]
        heights = [p["b"][3] - p["b"][1] for _, p in items]
        ankles = [F.ankle_y(k) for k in kps]
        hips = [F.hip_y(k) for k in kps]
        sharp_med = float(np.median([p["s"] for _, p in items])) or 1.0
        foot = [((p["b"][0] + p["b"][2]) / 2, p["b"][3]) for _, p in items]

        for i, (fr, p) in enumerate(items):
            h = heights[i]
            if h <= 0:
                continue
            k = kps[i]
            # jump: ankles AND hips above their local median, with stable size (not walking toward the camera)
            jump = 0.0
            ma, mh, mz = _window_median(ts, ankles, i, 0.8), _window_median(ts, hips, i, 0.8), _window_median(ts, heights, i, 0.8)
            if ankles[i] is not None and hips[i] is not None and ma is not None and mh is not None and mz:
                rise = min((ma - ankles[i]) / h, (mh - hips[i]) / h + 0.03)
                stable = 1.0 - np.clip(abs(h - mz) / mz / 0.25, 0, 1)
                jump = float(np.clip(rise / 0.12, 0, 1) * stable)
            arms = F.arms_up(k, h)
            # speed in body-heights per second over +-0.3 s
            lo, hi = bisect_left(ts, ts[i] - 0.3), bisect_right(ts, ts[i] + 0.3) - 1
            speed = 0.0
            if hi > lo and ts[hi] > ts[lo]:
                d = np.hypot(foot[hi][0] - foot[lo][0], foot[hi][1] - foot[lo][1]) / h / (ts[hi] - ts[lo])
                speed = float(np.clip((d - 0.8) / 2.0, 0, 1))
            ball = 0.0
            for bx in fr.get("ball", []):
                c = np.array([(bx[0] + bx[2]) / 2, (bx[1] + bx[3]) / 2])
                for w in F.wrists(k):
                    ball = max(ball, float(np.clip(1.0 - (np.linalg.norm(c - w) / h - 0.25) / 0.6, 0, 1)))

            action = 1.0 - (1 - 0.9 * jump) * (1 - 0.7 * arms) * (1 - 0.5 * speed) * (1 - 0.5 * ball)

            others = [q["b"] for q in fr["p"] if q is not p and q["in"]]
            occl = max((F.box_iou(np.array(p["b"]), np.array(o)) for o in others), default=0.0)
            edge = 0.6 if (p["b"][0] < 4 or p["b"][1] < 4 or p["b"][2] > W - 4 or p["b"][3] > H - 4) else 1.0
            kp_conf = float(np.mean(k[:, 2]))
            size = float(np.clip((h - 50) / 150, 0.25, 1.0))
            sharp = float(np.clip(p["s"] / sharp_med, 0.4, 1.4) / 1.4)
            quality = size ** 0.5 * (1 - 0.7 * occl) * edge * (0.5 + 0.5 * kp_conf) * (0.5 + 0.5 * sharp)

            out.append(Scored(fr["t"], tid, p["b"], action * (0.4 + 0.6 * quality), action, quality,
                              {"jump": round(jump, 2), "arms": round(arms, 2), "speed": round(speed, 2), "ball": round(ball, 2)}))
    return out
