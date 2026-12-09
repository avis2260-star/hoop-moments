"""Deterministic synthetic "fixed camera" clip with known ground truth.

Lets the validator (and the tests) exercise every path without real footage:

  t (s)        what happens                                     expected (combined mode)
  0.0 - 4.0    quiet break (sensor noise only)                  nothing
  ~5   - 6.0   shot A: ball arcs into the hoop ROI (event 6.0)  object capture
  8.0 - 14.0   break: a person walks through the hoop ROI       nothing (no ball)
  14.5 - 15.5  shot B (event 15.5)                              object capture
  15.9 - 16.3  tip-in right after B (event 16.3)                held back by cooldown
  22.0 - 24.0  scramble under the hoop, ball hidden (event 23)  strong-motion fallback
  25.0 - 31.5  break: lights switch on (28.0) + person walking  nothing (lighting jump ignored)
  32.0 - 33.0  shot C (event 33.0)                              object capture
  35.5 - 38.0  quiet break                                      nothing
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterator

import cv2
import numpy as np

from .frame_sources import write_image
from .ground_truth import GroundTruth

WIDTH, HEIGHT = 640, 360
RIM = (520, 120)
BALL_RADIUS = 9
BALL_BGR = (0, 120, 240)      # orange
PERSON_BGR = (120, 220, 120)  # light green (not orange, contrasts with the wall)
HOOP_ROI = {"name": "hoop", "x": 0.62, "y": 0.05, "width": 0.33, "height": 0.5}


@dataclass(frozen=True)
class Shot:
    start: float
    origin: tuple[float, float]
    duration: float
    arc: float
    dribble: bool = True

    @property
    def rim_time(self) -> float:
        return self.start + self.duration


@dataclass(frozen=True)
class Walker:
    start: float
    end: float
    x_from: float
    x_to: float


@dataclass(frozen=True)
class SyntheticScenario:
    fps: float = 15.0
    duration: float = 38.0
    shots: tuple[Shot, ...] = (
        Shot(5.0, (180, 250), 1.0, 120),
        Shot(14.5, (200, 240), 1.0, 110),
        Shot(15.9, (470, 205), 0.4, 40, dribble=False),
        Shot(32.0, (250, 240), 1.0, 120),
    )
    walkers: tuple[Walker, ...] = (Walker(8.0, 14.0, 360, 620), Walker(29.0, 31.0, 620, 400))
    scramble: tuple[float, float] = (22.0, 24.0)
    lights_on_at: float = 28.0
    events: tuple[float, ...] = (6.0, 15.5, 16.3, 23.0, 33.0)
    breaks: tuple[tuple[float, float], ...] = ((0.0, 4.0), (8.0, 14.0), (18.5, 21.5), (25.0, 31.5), (35.5, 38.0))
    seed: int = 7
    config_overrides: dict = field(default_factory=lambda: {"rois": [dict(HOOP_ROI)]})

    # ------------------------------------------------------------------ public API

    @property
    def frame_count(self) -> int:
        return int(round(self.duration * self.fps))

    def ground_truth(self) -> GroundTruth:
        return GroundTruth(events=self.events, breaks=self.breaks, tolerance_before=1.5, tolerance_after=1.0)

    def frames(self) -> Iterator[tuple[np.ndarray, float]]:
        rng = np.random.default_rng(self.seed)
        background = _background()
        noise = [rng.integers(-3, 4, size=(HEIGHT, WIDTH, 3), dtype=np.int16) for _ in range(6)]
        textures = [_texture(rng, 45, 130) for _ in range(3)]
        for i in range(self.frame_count):
            t = i / self.fps
            yield self.render(t, background, noise[i % len(noise)], textures), t

    def export(self, directory: str | Path) -> Path:
        """Write frames as PNGs + events.json, e.g. to test the frame-folder path of the CLI."""
        directory = Path(directory)
        directory.mkdir(parents=True, exist_ok=True)
        for i, (frame, _) in enumerate(self.frames()):
            write_image(directory / f"frame_{i:05d}.png", frame)
        import json
        (directory / "events.json").write_text(json.dumps(self.ground_truth().to_dict(), indent=2), encoding="utf-8")
        return directory

    # ------------------------------------------------------------------ rendering

    def render(self, t: float, background: np.ndarray, noise: np.ndarray, textures: list[np.ndarray]) -> np.ndarray:
        frame = background.copy()

        for shot in self.shots:  # shooter, outside the ROI
            if shot.dribble and shot.start - 1.5 <= t < shot.start + 0.5:
                ox, oy = shot.origin
                cv2.rectangle(frame, (int(ox - 20), int(oy - 20)), (int(ox + 20), int(oy + 80)), PERSON_BGR, -1)

        for w in self.walkers:
            if w.start <= t < w.end:
                x = w.x_from + (w.x_to - w.x_from) * (t - w.start) / (w.end - w.start)
                cv2.rectangle(frame, (int(x), 130), (int(x) + 40, 280), PERSON_BGR, -1)

        hidden_ball = self.scramble[0] <= t < self.scramble[1]
        if hidden_ball:
            for k, tex in enumerate(textures):
                x = int(430 + 50 * k + 25 * math.sin(2 * math.pi * 1.5 * t + k))
                y = int(60 + 20 * math.sin(2 * math.pi * 2.0 * t + 2 * k))
                _paste(frame, tex, x, y)

        ball = None if hidden_ball else self.ball_position(t)
        if ball is not None:
            cv2.circle(frame, (int(round(ball[0])), int(round(ball[1]))), BALL_RADIUS, BALL_BGR, -1, cv2.LINE_AA)

        out = frame.astype(np.int16) + noise
        if t >= self.lights_on_at:
            out += 40
        return np.clip(out, 0, 255).astype(np.uint8)

    def ball_position(self, t: float) -> tuple[float, float] | None:
        active = [s for s in self.shots if (s.start - (0.5 if s.dribble else 0.0)) <= t < s.rim_time + 2.0]
        if not active:
            return None
        shot = max(active, key=lambda s: s.start)
        ox, oy = shot.origin
        rx, ry = RIM
        if t < shot.start:  # dribbling
            return ox, oy + 30 * abs(math.sin(2 * math.pi * 2 * t))
        if t < shot.rim_time:  # flight
            s = (t - shot.start) / shot.duration
            return ox + (rx - ox) * s, oy + (ry - oy) * s - shot.arc * 4 * s * (1 - s)
        if t < shot.rim_time + 0.4:  # through the net
            s = (t - shot.rim_time) / 0.4
            return rx, ry + 100 * s
        return rx - 60 * (t - shot.rim_time - 0.4), 300.0  # rolling away on the floor


def _background() -> np.ndarray:
    img = np.zeros((HEIGHT, WIDTH, 3), np.uint8)
    img[:230] = (90, 80, 70)       # wall (desaturated, not orange)
    img[230:] = (110, 100, 95)     # floor
    cv2.line(img, (0, 300), (WIDTH, 300), (230, 230, 230), 2)
    cv2.rectangle(img, (495, 70), (545, 115), (230, 230, 230), -1)  # backboard
    cv2.rectangle(img, (510, 92), (530, 115), (40, 40, 200), 2)
    cv2.line(img, (498, RIM[1]), (542, RIM[1]), (0, 0, 220), 3)       # red rim
    for k in range(5):                                                   # net
        cv2.line(img, (500 + 10 * k, RIM[1] + 2), (505 + 7 * k, RIM[1] + 35), (200, 200, 200), 1)
    return img


def _texture(rng: np.random.Generator, w: int, h: int) -> np.ndarray:
    # Blue-ish jersey with coarse light/dark blocks (limbs, folds, numbers) — survives downscaling.
    base = np.array((200, 110, 60), np.int16)
    blocks = rng.integers(-90, 51, size=(h // 10 + 1, w // 10 + 1, 1), dtype=np.int16)
    shade = np.repeat(np.repeat(blocks, 10, axis=0), 10, axis=1)[:h, :w]
    return np.clip(base + shade, 0, 255).astype(np.uint8)


def _paste(frame: np.ndarray, tex: np.ndarray, x: int, y: int) -> None:
    h, w = tex.shape[:2]
    x1, y1 = max(0, x), max(0, y)
    x2, y2 = min(frame.shape[1], x + w), min(frame.shape[0], y + h)
    if x2 > x1 and y2 > y1:
        frame[y1:y2, x1:x2] = tex[y1 - y:y2 - y, x1 - x:x2 - x]


def default_scenario() -> SyntheticScenario:
    return SyntheticScenario()
