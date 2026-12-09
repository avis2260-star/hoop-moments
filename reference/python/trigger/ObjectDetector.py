"""Uniform object-detector interface.

`ObjectDetector.detect(frame, roi)` takes a full frame (and optionally a pixel ROI), crops and
downscales as needed, calls the backend on the crop and returns detections in *full-frame*
pixel coordinates.  Backends only implement `_detect(image)` in their own image coordinates.
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass
from typing import Callable, Iterable, Sequence

import cv2
import numpy as np

from .geometry import BoundingBox


@dataclass(frozen=True)
class Detection:
    label: str
    bounding_box: BoundingBox
    confidence: float

    def to_dict(self) -> dict:
        return {
            "label": self.label,
            "boundingBox": self.bounding_box.to_dict(),
            "confidence": round(float(self.confidence), 4),
        }


class ObjectDetector(ABC):
    """Base class: ROI cropping, downscaling, coordinate mapping and confidence/label filtering."""

    name = "base"

    def __init__(self, confidence_threshold: float = 0.0, labels: Iterable[str] | None = None) -> None:
        if not 0.0 <= confidence_threshold <= 1.0:
            raise ValueError("confidence_threshold must be in [0, 1]")
        self.confidence_threshold = float(confidence_threshold)
        self.labels = frozenset(labels) if labels is not None else None

    def detect(
        self,
        frame: np.ndarray,
        roi: BoundingBox | None = None,
        max_side: int | None = None,
    ) -> list[Detection]:
        if not isinstance(frame, np.ndarray) or frame.ndim not in (2, 3) or frame.size == 0:
            raise ValueError("frame must be a non-empty numpy image")
        frame_h, frame_w = frame.shape[:2]

        if roi is not None:
            x1, y1, x2, y2 = roi.clipped(frame_w, frame_h).to_int_bounds()
            x2, y2 = min(x2, frame_w), min(y2, frame_h)
            if x2 <= x1 or y2 <= y1:
                return []
            crop = frame[y1:y2, x1:x2]
            off_x, off_y = x1, y1
        else:
            crop, off_x, off_y = frame, 0, 0

        scale = 1.0
        crop_h, crop_w = crop.shape[:2]
        if max_side and max(crop_h, crop_w) > max_side:
            scale = max_side / float(max(crop_h, crop_w))
            new_size = (max(1, round(crop_w * scale)), max(1, round(crop_h * scale)))
            crop = cv2.resize(crop, new_size, interpolation=cv2.INTER_AREA)

        results: list[Detection] = []
        for det in self._detect(crop):
            if det.confidence < self.confidence_threshold:
                continue
            if self.labels is not None and det.label not in self.labels:
                continue
            box = det.bounding_box.scaled(1.0 / scale).translated(off_x, off_y).clipped(frame_w, frame_h)
            if box.area <= 0:
                continue
            results.append(Detection(det.label, box, float(det.confidence)))
        results.sort(key=lambda d: d.confidence, reverse=True)
        return results

    @abstractmethod
    def _detect(self, image: np.ndarray) -> Sequence[Detection]:
        """Run the backend on `image`; return detections in `image` pixel coordinates."""

    def close(self) -> None:  # pragma: no cover - backends with resources override
        pass


class CallbackDetector(ObjectDetector):
    """Wraps a plain function `fn(image) -> iterable[Detection]`. Handy for tests and quick plugs."""

    name = "callback"

    def __init__(
        self,
        fn: Callable[[np.ndarray], Iterable[Detection]],
        confidence_threshold: float = 0.0,
        labels: Iterable[str] | None = None,
    ) -> None:
        super().__init__(confidence_threshold, labels)
        self._fn = fn
        self.calls = 0
        self.last_image_shape: tuple[int, ...] | None = None

    def _detect(self, image: np.ndarray) -> Sequence[Detection]:
        self.calls += 1
        self.last_image_shape = image.shape
        return list(self._fn(image))
