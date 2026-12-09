"""Run several trigger modes side by side over one pass of recorded frames."""

from __future__ import annotations

import time
from dataclasses import dataclass, field
from typing import Iterable, Sequence

import numpy as np

from trigger import HoopBallDetector, ObjectDetector, TriggerConfig, TriggerEngine, TriggerMode

ALL_MODES: tuple[str, ...] = tuple(m.value for m in TriggerMode)


@dataclass(frozen=True)
class CaptureRecord:
    frame_index: int
    timestamp: float
    reason: str
    roi_name: str | None
    confidence: float | None  # best trigger-label confidence, None for motion-based captures

    def to_dict(self) -> dict:
        return {
            "frame_index": self.frame_index,
            "timestamp": round(self.timestamp, 3),
            "reason": self.reason,
            "roi": self.roi_name,
            "confidence": None if self.confidence is None else round(self.confidence, 3),
        }


@dataclass
class ModeResult:
    mode: str
    captures: list[CaptureRecord] = field(default_factory=list)
    stats: dict = field(default_factory=dict)
    frames: int = 0
    duration: float = 0.0
    processing_seconds: float = 0.0

    @property
    def capture_times(self) -> list[float]:
        return [c.timestamp for c in self.captures]


def run_replay(
    frames: Iterable[tuple[np.ndarray, float]],
    config: TriggerConfig,
    modes: Sequence[str] = ALL_MODES,
    detector: ObjectDetector | None = None,
) -> dict[str, ModeResult]:
    """Feed every frame to one engine per mode. A single detector instance is shared (stateless)."""
    if not modes:
        raise ValueError("at least one mode is required")
    modes = [TriggerMode(m).value for m in modes]
    if detector is None and any(m != TriggerMode.MOTION_ONLY.value for m in modes):
        detector = HoopBallDetector.from_config(config)

    engines = {m: TriggerEngine(config, detector=detector, mode=m) for m in modes}
    results = {m: ModeResult(mode=m) for m in modes}
    trigger_labels = set(config.detection.trigger_labels)
    last_ts = 0.0

    for frame, ts in frames:
        last_ts = ts
        for mode, engine in engines.items():
            t0 = time.perf_counter()
            decision = engine.process(frame, ts)
            results[mode].processing_seconds += time.perf_counter() - t0
            if decision.should_capture:
                confs = [d.confidence for d in decision.detections if d.label in trigger_labels]
                results[mode].captures.append(CaptureRecord(
                    frame_index=decision.frame_index,
                    timestamp=decision.timestamp,
                    reason=decision.reason.value if decision.reason else "",
                    roi_name=decision.roi_name,
                    confidence=max(confs) if confs and decision.reason and decision.reason.value == "object_detection" else None,
                ))

    for mode, engine in engines.items():
        results[mode].stats = engine.stats.to_dict()
        results[mode].frames = engine.stats.frames
        results[mode].duration = last_ts
    return results
