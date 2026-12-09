"""TriggerEngine — combines MotionDetector + ObjectDetector into a single capture decision.

Modes
-----
* ``motion_only`` — baseline: any ROI motion above ``min_motion_ratio`` is a candidate.
* ``objects``     — object detector on every ROI at the model cadence, no motion gate, no fallback.
* ``combined``    — preferred: ROI motion opens the gate -> detector runs on the (expanded) ROI
                    crop at the model cadence -> a ``trigger_labels`` detection above
                    ``confidence_threshold`` fires.  If nothing is detected but ROI motion stays
                    above ``strong_motion_ratio`` for ``strong_motion_consecutive_frames`` frames,
                    the strong-motion fallback fires (subject to the longer fallback cooldown).

Every candidate is subject to the cooldown.  A whole-frame change above
``global_change_ignore_ratio`` (lights switching, auto-exposure) never counts as motion.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from enum import Enum

import numpy as np

from .config import TriggerConfig, load_config
from .geometry import ROI
from .MotionDetector import MotionDetector, MotionResult
from .ObjectDetector import Detection, ObjectDetector

# Timestamps are floats (and real camera clocks jitter): treat "almost exactly the cooldown" as elapsed.
_TIME_EPSILON = 1e-6


class TriggerMode(str, Enum):
    MOTION_ONLY = "motion_only"
    OBJECTS = "objects"
    COMBINED = "combined"


class CaptureReason(str, Enum):
    OBJECT = "object_detection"
    MOTION_FALLBACK = "strong_motion_fallback"
    MOTION = "motion"  # motion_only mode


@dataclass(frozen=True)
class TriggerDecision:
    frame_index: int
    timestamp: float
    should_capture: bool
    reason: CaptureReason | None          # why we capture (None when not capturing)
    candidate: CaptureReason | None       # what would have fired, even if blocked
    blocked_by: str | None                # "cooldown" when a candidate / detector run was held back
    roi_name: str | None
    detections: tuple[Detection, ...]
    motion: MotionResult
    detector_ran: bool
    lighting_change: bool
    cooldown_remaining: float

    @property
    def suppressed(self) -> bool:
        return self.candidate is not None and not self.should_capture

    def to_dict(self) -> dict:
        return {
            "frame_index": self.frame_index,
            "timestamp": round(self.timestamp, 4),
            "should_capture": self.should_capture,
            "reason": self.reason.value if self.reason else None,
            "candidate": self.candidate.value if self.candidate else None,
            "blocked_by": self.blocked_by,
            "roi": self.roi_name,
            "detections": [d.to_dict() for d in self.detections],
            "motion": self.motion.to_dict(),
            "detector_ran": self.detector_ran,
            "lighting_change": self.lighting_change,
            "cooldown_remaining": round(self.cooldown_remaining, 3),
        }


@dataclass
class EngineStats:
    frames: int = 0
    captures: int = 0
    captures_by_reason: dict[str, int] = field(default_factory=dict)
    suppressed_by_cooldown: int = 0          # frames where a confirmed candidate was blocked
    detections_skipped_cooldown: int = 0     # detector runs skipped because of cooldown
    detector_runs: int = 0
    lighting_changes: int = 0

    def record_capture(self, reason: CaptureReason) -> None:
        self.captures += 1
        self.captures_by_reason[reason.value] = self.captures_by_reason.get(reason.value, 0) + 1

    def to_dict(self) -> dict:
        return {
            "frames": self.frames,
            "captures": self.captures,
            "captures_by_reason": dict(self.captures_by_reason),
            "suppressed_by_cooldown": self.suppressed_by_cooldown,
            "detections_skipped_cooldown": self.detections_skipped_cooldown,
            "detector_runs": self.detector_runs,
            "lighting_changes": self.lighting_changes,
        }


class TriggerEngine:
    def __init__(
        self,
        config: TriggerConfig,
        detector: ObjectDetector | None = None,
        mode: TriggerMode | str | None = None,
        motion_detector: MotionDetector | None = None,
    ) -> None:
        self.config = config
        self.mode = TriggerMode(mode if mode is not None else config.mode)
        if self.mode is not TriggerMode.MOTION_ONLY and detector is None:
            raise ValueError(f"mode '{self.mode.value}' requires an ObjectDetector")
        self.detector = detector
        self.motion_detector = motion_detector or MotionDetector.from_config(config)
        self._rois: dict[str, ROI] = {r.name: r for r in config.rois}
        self._trigger_labels = frozenset(config.detection.trigger_labels)
        self.reset()

    @classmethod
    def from_config(
        cls,
        config: TriggerConfig | None = None,
        mode: TriggerMode | str | None = None,
        detector: ObjectDetector | None = None,
    ) -> "TriggerEngine":
        """Build an engine; creates a HoopBallDetector from the config when one is needed."""
        config = config or load_config()
        resolved = TriggerMode(mode if mode is not None else config.mode)
        if detector is None and resolved is not TriggerMode.MOTION_ONLY:
            from .HoopBallDetector import HoopBallDetector
            detector = HoopBallDetector.from_config(config)
        return cls(config, detector, resolved)

    def reset(self) -> None:
        self.motion_detector.reset()
        self._frame_index = 0
        self._last_capture_ts: float | None = None
        self._strong_streak = 0
        # start "due" so the first gated frame runs the detector immediately
        self._frames_since_detection = self.config.detection.run_every_n_frames
        self.stats = EngineStats()

    @property
    def last_capture_timestamp(self) -> float | None:
        return self._last_capture_ts

    # ------------------------------------------------------------------ main entry point

    def process(self, frame: np.ndarray, timestamp: float) -> TriggerDecision:
        cfg = self.config
        ts = float(timestamp)
        if not math.isfinite(ts):
            raise ValueError("timestamp must be a finite number of seconds")
        index = self._frame_index
        self._frame_index += 1
        self.stats.frames += 1

        if self._last_capture_ts is not None and ts < self._last_capture_ts:
            self._last_capture_ts = None  # clock went backwards (new clip / seek): restart cooldown

        # 1) cheap motion gate ------------------------------------------------
        motion = self.motion_detector.update(frame)
        lighting = motion.warmed_up and motion.global_ratio >= cfg.motion.global_change_ignore_ratio
        strongest_name, strongest_ratio = motion.strongest_roi()
        if lighting:
            self.stats.lighting_changes += 1
            active: list[str] = []
            self._strong_streak = 0
        else:
            active = motion.rois_above(cfg.motion.min_motion_ratio)
            if strongest_ratio >= cfg.motion.strong_motion_ratio:
                self._strong_streak += 1
            else:
                self._strong_streak = 0

        since_capture = math.inf if self._last_capture_ts is None else ts - self._last_capture_ts
        in_cooldown = since_capture + _TIME_EPSILON < cfg.cooldown_seconds
        self._frames_since_detection += 1

        candidate: CaptureReason | None = None
        roi_name: str | None = None
        detections: tuple[Detection, ...] = ()
        detector_ran = False
        blocked_by: str | None = None

        # 2) candidate selection -----------------------------------------------
        if self.mode is TriggerMode.MOTION_ONLY:
            if active:
                candidate, roi_name = CaptureReason.MOTION, active[0]
        else:
            gate = list(self._rois) if self.mode is TriggerMode.OBJECTS else active
            due = self._frames_since_detection >= cfg.detection.run_every_n_frames
            if gate and due:
                if in_cooldown and not cfg.detection.run_during_cooldown:
                    blocked_by = "cooldown"
                    self.stats.detections_skipped_cooldown += 1
                else:
                    detector_ran = True
                    self._frames_since_detection = 0
                    self.stats.detector_runs += 1
                    detections, hit_roi = self._run_detector(frame, gate)
                    if hit_roi is not None:
                        candidate, roi_name = CaptureReason.OBJECT, hit_roi

            if (
                candidate is None
                and self.mode is TriggerMode.COMBINED
                and self._strong_streak >= cfg.motion.strong_motion_consecutive_frames
            ):
                candidate, roi_name = CaptureReason.MOTION_FALLBACK, strongest_name

        # 3) cooldown enforcement ------------------------------------------------
        should_capture = False
        if candidate is not None:
            required = (
                cfg.fallback_cooldown_seconds
                if candidate is CaptureReason.MOTION_FALLBACK
                else cfg.cooldown_seconds
            )
            if since_capture + _TIME_EPSILON < required:
                blocked_by = "cooldown"
                self.stats.suppressed_by_cooldown += 1
            else:
                should_capture = True
                self._last_capture_ts = ts
                self._strong_streak = 0
                self.stats.record_capture(candidate)

        remaining = 0.0
        if self._last_capture_ts is not None:
            remaining = max(0.0, cfg.cooldown_seconds - (ts - self._last_capture_ts))

        return TriggerDecision(
            frame_index=index,
            timestamp=ts,
            should_capture=should_capture,
            reason=candidate if should_capture else None,
            candidate=candidate,
            blocked_by=blocked_by,
            roi_name=roi_name,
            detections=detections,
            motion=motion,
            detector_ran=detector_ran,
            lighting_change=lighting,
            cooldown_remaining=remaining,
        )

    # ------------------------------------------------------------------ internals

    def _run_detector(self, frame: np.ndarray, roi_names: list[str]) -> tuple[tuple[Detection, ...], str | None]:
        assert self.detector is not None
        det_cfg = self.config.detection
        frame_h, frame_w = frame.shape[:2]
        found: list[Detection] = []
        for name in roi_names:
            box = self._rois[name].to_box(frame_w, frame_h).expanded(det_cfg.roi_margin).clipped(frame_w, frame_h)
            for det in self.detector.detect(frame, roi=box, max_side=self.config.processing.detection_max_side):
                found.append(det)
                if (
                    det.label in self._trigger_labels
                    and det.confidence >= det_cfg.confidence_threshold
                    and box.contains_point(*det.bounding_box.center)
                ):
                    return tuple(found), name
        return tuple(found), None
