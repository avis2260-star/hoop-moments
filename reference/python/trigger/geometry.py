"""Geometry primitives shared by the trigger modules (no camera / UI dependencies)."""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Any, Mapping


@dataclass(frozen=True)
class BoundingBox:
    """Axis-aligned box in pixel coordinates (x, y = top-left corner)."""

    x: float
    y: float
    width: float
    height: float

    def __post_init__(self) -> None:
        if self.width < 0 or self.height < 0:
            raise ValueError(f"BoundingBox width/height must be >= 0, got {self.width}x{self.height}")

    @classmethod
    def from_xyxy(cls, x1: float, y1: float, x2: float, y2: float) -> "BoundingBox":
        return cls(float(x1), float(y1), max(0.0, float(x2) - float(x1)), max(0.0, float(y2) - float(y1)))

    @property
    def x2(self) -> float:
        return self.x + self.width

    @property
    def y2(self) -> float:
        return self.y + self.height

    @property
    def area(self) -> float:
        return self.width * self.height

    @property
    def center(self) -> tuple[float, float]:
        return (self.x + self.width / 2.0, self.y + self.height / 2.0)

    def intersection_area(self, other: "BoundingBox") -> float:
        w = min(self.x2, other.x2) - max(self.x, other.x)
        h = min(self.y2, other.y2) - max(self.y, other.y)
        return max(0.0, w) * max(0.0, h)

    def iou(self, other: "BoundingBox") -> float:
        inter = self.intersection_area(other)
        union = self.area + other.area - inter
        return inter / union if union > 0 else 0.0

    def contains_point(self, px: float, py: float) -> bool:
        return self.x <= px <= self.x2 and self.y <= py <= self.y2

    def expanded(self, ratio: float) -> "BoundingBox":
        """Grow by `ratio` of width/height on every side."""
        dx = self.width * ratio
        dy = self.height * ratio
        return BoundingBox(self.x - dx, self.y - dy, self.width + 2 * dx, self.height + 2 * dy)

    def clipped(self, max_width: float, max_height: float) -> "BoundingBox":
        x1 = min(max(self.x, 0.0), max_width)
        y1 = min(max(self.y, 0.0), max_height)
        x2 = min(max(self.x2, 0.0), max_width)
        y2 = min(max(self.y2, 0.0), max_height)
        return BoundingBox.from_xyxy(x1, y1, x2, y2)

    def translated(self, dx: float, dy: float) -> "BoundingBox":
        return BoundingBox(self.x + dx, self.y + dy, self.width, self.height)

    def scaled(self, sx: float, sy: float | None = None) -> "BoundingBox":
        sy = sx if sy is None else sy
        return BoundingBox(self.x * sx, self.y * sy, self.width * sx, self.height * sy)

    def to_int_bounds(self) -> tuple[int, int, int, int]:
        """(x1, y1, x2, y2) as ints, rounded outward — suitable for array slicing."""
        return (
            int(math.floor(self.x)),
            int(math.floor(self.y)),
            int(math.ceil(self.x2)),
            int(math.ceil(self.y2)),
        )

    def to_dict(self) -> dict[str, float]:
        return {
            "x": round(self.x, 2),
            "y": round(self.y, 2),
            "width": round(self.width, 2),
            "height": round(self.height, 2),
        }


@dataclass(frozen=True)
class ROI:
    """Region of interest in normalized frame coordinates (0..1), so it is resolution independent."""

    name: str
    x: float
    y: float
    width: float
    height: float

    def __post_init__(self) -> None:
        eps = 1e-6
        if not self.name or not isinstance(self.name, str):
            raise ValueError("ROI name must be a non-empty string")
        if not (0.0 <= self.x < 1.0 and 0.0 <= self.y < 1.0):
            raise ValueError(f"ROI '{self.name}': x/y must be in [0, 1), got ({self.x}, {self.y})")
        if self.width <= 0 or self.height <= 0:
            raise ValueError(f"ROI '{self.name}': width/height must be > 0")
        if self.x + self.width > 1.0 + eps or self.y + self.height > 1.0 + eps:
            raise ValueError(f"ROI '{self.name}' extends outside the frame")

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> "ROI":
        unknown = {k for k in data if not k.startswith("_")} - {"name", "x", "y", "width", "height"}
        if unknown:
            raise ValueError(f"Unknown ROI keys: {sorted(unknown)}")
        return cls(
            name=str(data["name"]),
            x=float(data["x"]),
            y=float(data["y"]),
            width=float(data["width"]),
            height=float(data["height"]),
        )

    def to_box(self, frame_width: float, frame_height: float) -> BoundingBox:
        return BoundingBox(
            self.x * frame_width,
            self.y * frame_height,
            self.width * frame_width,
            self.height * frame_height,
        )

    def to_dict(self) -> dict[str, Any]:
        return {"name": self.name, "x": self.x, "y": self.y, "width": self.width, "height": self.height}
