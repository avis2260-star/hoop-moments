"""Shared test helpers: small synthetic frames + configs with a known ROI."""

from __future__ import annotations

import numpy as np

from trigger import BoundingBox, Detection, load_config

W, H = 320, 180
BG = 80

# ROI "hoop" = right-top quarter: x 160..320, y 0..90 (at 320x180)
ROI_OVERRIDES = {"rois": [{"name": "hoop", "x": 0.5, "y": 0.0, "width": 0.5, "height": 0.5}]}


def make_config(**overrides):
    merged = dict(ROI_OVERRIDES)
    for key, value in overrides.items():
        merged[key] = value
    return load_config(overrides=merged)


def blank(value: int = BG, w: int = W, h: int = H) -> np.ndarray:
    return np.full((h, w, 3), value, np.uint8)


def with_square(x: int, y: int, size: int = 20, value: int = 255, base: np.ndarray | None = None) -> np.ndarray:
    frame = blank() if base is None else base.copy()
    frame[y:y + size, x:x + size] = value
    return frame


def small_motion_frames(n: int):
    """Square jumping between two spots inside the ROI -> moderate (non-strong) ROI motion."""
    return [with_square(200 if i % 2 else 240, 30) for i in range(n)]


def strong_motion_frames(n: int, seed: int = 0):
    """Coarse random blocks redrawn every frame inside the ROI -> strong ROI motion."""
    rng = np.random.default_rng(seed)
    frames = []
    for _ in range(n):
        f = blank()
        blocks = rng.integers(0, 2, size=(8, 10), dtype=np.uint8) * 255
        f[5:85, 180:300] = np.repeat(np.repeat(blocks, 10, axis=0), 12, axis=1)[:, :, None]
        frames.append(f)
    return frames


def ball_at_center(confidence: float = 0.9, label: str = "ball"):
    """Detector callback: always reports one object in the middle of whatever crop it gets."""
    def fn(image):
        h, w = image.shape[:2]
        return [Detection(label, BoundingBox(w / 2 - 5, h / 2 - 5, 10, 10), confidence)]
    return fn


def nothing(_image):
    return []
