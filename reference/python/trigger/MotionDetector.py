"""Cheap frame-difference motion detector — the "gatekeeper" in front of the object detector.

Frames are converted to grey, downscaled to a small fixed processing resolution and blurred;
the absolute difference to the previous frame is thresholded into a motion mask.  The result
reports the fraction of moving pixels for the whole frame and for every ROI.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Mapping, Sequence

import cv2
import numpy as np

from .geometry import ROI

if TYPE_CHECKING:  # pragma: no cover
    from .config import TriggerConfig


@dataclass(frozen=True)
class MotionResult:
    global_ratio: float
    roi_ratios: Mapping[str, float] = field(default_factory=dict)
    warmed_up: bool = True  # False for the very first frame (nothing to compare against)

    def strongest_roi(self) -> tuple[str | None, float]:
        if not self.roi_ratios:
            return None, 0.0
        name = max(self.roi_ratios, key=self.roi_ratios.__getitem__)
        return name, self.roi_ratios[name]

    def rois_above(self, threshold: float) -> list[str]:
        """ROI names whose motion ratio is >= threshold, most active first."""
        hits = [n for n, r in self.roi_ratios.items() if r >= threshold]
        return sorted(hits, key=lambda n: self.roi_ratios[n], reverse=True)

    def to_dict(self) -> dict:
        return {
            "global_ratio": round(self.global_ratio, 5),
            "roi_ratios": {k: round(v, 5) for k, v in self.roi_ratios.items()},
            "warmed_up": self.warmed_up,
        }


class MotionDetector:
    def __init__(
        self,
        rois: Sequence[ROI],
        width: int = 320,
        height: int = 180,
        blur_kernel: int = 5,
        pixel_diff_threshold: int = 25,
    ) -> None:
        if not rois:
            raise ValueError("MotionDetector needs at least one ROI")
        self._rois = tuple(rois)
        self._size = (int(width), int(height))
        self._blur = int(blur_kernel)
        self._threshold = int(pixel_diff_threshold)
        self._slices = {r.name: self._roi_slice(r) for r in self._rois}
        self._prev: np.ndarray | None = None
        self.last_mask: np.ndarray | None = None  # 0/1 mask of the last update (debug/visualisation)

    @classmethod
    def from_config(cls, config: "TriggerConfig") -> "MotionDetector":
        return cls(
            rois=config.rois,
            width=config.processing.motion_width,
            height=config.processing.motion_height,
            blur_kernel=config.motion.blur_kernel,
            pixel_diff_threshold=config.motion.pixel_diff_threshold,
        )

    @property
    def processing_size(self) -> tuple[int, int]:
        return self._size

    def reset(self) -> None:
        self._prev = None
        self.last_mask = None

    def update(self, frame: np.ndarray) -> MotionResult:
        small = self._prepare(frame)
        prev, self._prev = self._prev, small
        if prev is None:
            return MotionResult(0.0, {name: 0.0 for name in self._slices}, warmed_up=False)

        diff = cv2.absdiff(small, prev)
        _, mask = cv2.threshold(diff, self._threshold, 1, cv2.THRESH_BINARY)
        self.last_mask = mask
        roi_ratios = {name: float(mask[sl].mean()) for name, sl in self._slices.items()}
        return MotionResult(float(mask.mean()), roi_ratios, warmed_up=True)

    # ------------------------------------------------------------------ internals

    def _roi_slice(self, roi: ROI) -> tuple[slice, slice]:
        w, h = self._size
        x1, y1, x2, y2 = roi.to_box(w, h).to_int_bounds()
        x1, y1 = max(0, min(x1, w - 1)), max(0, min(y1, h - 1))
        x2, y2 = max(x1 + 1, min(x2, w)), max(y1 + 1, min(y2, h))
        return (slice(y1, y2), slice(x1, x2))

    def _prepare(self, frame: np.ndarray) -> np.ndarray:
        if not isinstance(frame, np.ndarray) or frame.ndim not in (2, 3) or frame.size == 0:
            raise ValueError("frame must be a non-empty HxW or HxWxC numpy array")
        if frame.dtype != np.uint8:
            frame = np.clip(frame, 0, 255).astype(np.uint8)
        if frame.ndim == 3:
            channels = frame.shape[2]
            if channels == 1:
                gray = frame[:, :, 0]
            elif channels == 3:
                gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
            elif channels == 4:
                gray = cv2.cvtColor(frame, cv2.COLOR_BGRA2GRAY)
            else:
                raise ValueError(f"unsupported channel count: {channels}")
        else:
            gray = frame
        small = cv2.resize(gray, self._size, interpolation=cv2.INTER_AREA)
        if self._blur > 1:
            small = cv2.GaussianBlur(small, (self._blur, self._blur), 0)
        return small
