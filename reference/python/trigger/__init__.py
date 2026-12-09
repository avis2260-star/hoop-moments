"""Stage 1 — capture-trigger logic for a fixed basketball camera.

Pure logic: frames in (numpy BGR arrays + timestamps), capture decisions out.
No camera SDK, no storage, no UI.
"""

from .config import DEFAULT_CONFIG_PATH, ConfigError, TriggerConfig, load_config
from .geometry import ROI, BoundingBox
from .HoopBallDetector import ColorBallDetector, HoopBallDetector, OnnxYoloDetector, parse_yolo_output
from .MotionDetector import MotionDetector, MotionResult
from .ObjectDetector import CallbackDetector, Detection, ObjectDetector
from .TriggerEngine import CaptureReason, EngineStats, TriggerDecision, TriggerEngine, TriggerMode

__all__ = [
    "BoundingBox", "ROI",
    "ConfigError", "DEFAULT_CONFIG_PATH", "TriggerConfig", "load_config",
    "MotionDetector", "MotionResult",
    "Detection", "ObjectDetector", "CallbackDetector",
    "HoopBallDetector", "ColorBallDetector", "OnnxYoloDetector", "parse_yolo_output",
    "TriggerEngine", "TriggerDecision", "TriggerMode", "CaptureReason", "EngineStats",
]
