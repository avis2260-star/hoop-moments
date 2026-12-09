"""Loading + validation of the trigger configuration (config/trigger_defaults.json)."""

from __future__ import annotations

import copy
import json
from dataclasses import dataclass, field, fields, replace
from pathlib import Path
from typing import Any, Mapping

from .geometry import ROI

# reference/python/trigger/config.py -> project root is three levels up (shared config/ and models/)
PROJECT_ROOT = Path(__file__).resolve().parents[3]
DEFAULT_CONFIG_PATH = PROJECT_ROOT / "config" / "trigger_defaults.json"

VALID_MODES = ("motion_only", "objects", "combined")
VALID_BACKENDS = ("auto", "onnx", "color", "coreml")  # coreml: Swift package only


class ConfigError(ValueError):
    """Raised for an invalid or inconsistent trigger configuration."""


@dataclass(frozen=True)
class ProcessingConfig:
    motion_width: int = 320
    motion_height: int = 180
    detection_max_side: int = 640


@dataclass(frozen=True)
class MotionConfig:
    blur_kernel: int = 5
    pixel_diff_threshold: int = 25
    min_motion_ratio: float = 0.003
    strong_motion_ratio: float = 0.12
    strong_motion_consecutive_frames: int = 3
    global_change_ignore_ratio: float = 0.6


@dataclass(frozen=True)
class DetectionConfig:
    confidence_threshold: float = 0.5
    run_every_n_frames: int = 3
    trigger_labels: tuple[str, ...] = ("ball",)
    roi_margin: float = 0.1
    run_during_cooldown: bool = False


@dataclass(frozen=True)
class ModelConfig:
    backend: str = "auto"
    path: str = "models/HoopBall.mlpackage"
    input_size: int = 640
    class_names: tuple[str, ...] = ("ball", "hoop")
    nms_threshold: float = 0.45

    def resolved_path(self) -> Path:
        p = Path(self.path)
        return p if p.is_absolute() else PROJECT_ROOT / p


@dataclass(frozen=True)
class TriggerConfig:
    mode: str = "combined"
    cooldown_seconds: float = 2.0
    fallback_cooldown_seconds: float = 5.0
    processing: ProcessingConfig = field(default_factory=ProcessingConfig)
    motion: MotionConfig = field(default_factory=MotionConfig)
    detection: DetectionConfig = field(default_factory=DetectionConfig)
    model: ModelConfig = field(default_factory=ModelConfig)
    rois: tuple[ROI, ...] = (ROI("hoop", 0.35, 0.05, 0.3, 0.45),)

    def __post_init__(self) -> None:
        _validate(self)

    def with_mode(self, mode: str) -> "TriggerConfig":
        return replace(self, mode=mode)

    def roi(self, name: str) -> ROI:
        for r in self.rois:
            if r.name == name:
                return r
        raise KeyError(name)


# --------------------------------------------------------------------------- loading

def deep_merge(base: Mapping[str, Any], overrides: Mapping[str, Any]) -> dict[str, Any]:
    """Recursively merge dicts; lists and scalars in `overrides` replace those in `base`."""
    result = copy.deepcopy(dict(base))
    for key, value in overrides.items():
        if isinstance(value, Mapping) and isinstance(result.get(key), Mapping):
            result[key] = deep_merge(result[key], value)
        else:
            result[key] = copy.deepcopy(value)
    return result


def load_config(
    path: str | Path | None = None,
    overrides: Mapping[str, Any] | None = None,
) -> TriggerConfig:
    """Load a JSON config (defaults to config/trigger_defaults.json) and apply optional overrides."""
    cfg_path = Path(path) if path is not None else DEFAULT_CONFIG_PATH
    try:
        with open(cfg_path, encoding="utf-8") as fh:
            raw = json.load(fh)
    except FileNotFoundError as exc:
        raise ConfigError(f"Config file not found: {cfg_path}") from exc
    except json.JSONDecodeError as exc:
        raise ConfigError(f"Invalid JSON in {cfg_path}: {exc}") from exc
    if overrides:
        raw = deep_merge(raw, overrides)
    return config_from_dict(raw)


_TOP_LEVEL_KEYS = {
    "mode", "cooldown_seconds", "fallback_cooldown_seconds",
    "processing", "motion", "detection", "model", "rois",
}


def config_from_dict(raw: Mapping[str, Any]) -> TriggerConfig:
    if not isinstance(raw, Mapping):
        raise ConfigError("Config root must be a JSON object")
    unknown = {k for k in raw if not k.startswith("_")} - _TOP_LEVEL_KEYS
    if unknown:
        raise ConfigError(f"Unknown top-level config keys: {sorted(unknown)}")

    kwargs: dict[str, Any] = {}
    for key in ("mode",):
        if key in raw:
            kwargs[key] = str(raw[key])
    for key in ("cooldown_seconds", "fallback_cooldown_seconds"):
        if key in raw:
            kwargs[key] = _number(raw[key], key)

    kwargs["processing"] = _section(raw, "processing", ProcessingConfig)
    kwargs["motion"] = _section(raw, "motion", MotionConfig)
    kwargs["detection"] = _section(raw, "detection", DetectionConfig)
    kwargs["model"] = _section(raw, "model", ModelConfig)

    if "rois" in raw:
        rois_raw = raw["rois"]
        if not isinstance(rois_raw, list):
            raise ConfigError("'rois' must be a list")
        try:
            kwargs["rois"] = tuple(ROI.from_dict(r) for r in rois_raw)
        except (KeyError, TypeError, ValueError) as exc:
            raise ConfigError(f"Invalid ROI definition: {exc}") from exc

    try:
        return TriggerConfig(**kwargs)
    except (TypeError, ValueError) as exc:
        if isinstance(exc, ConfigError):
            raise
        raise ConfigError(str(exc)) from exc


def _number(value: Any, name: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ConfigError(f"'{name}' must be a number, got {value!r}")
    return float(value)


def _section(raw: Mapping[str, Any], key: str, cls: type) -> Any:
    data = raw.get(key, {})
    if not isinstance(data, Mapping):
        raise ConfigError(f"'{key}' must be an object")
    data = {k: v for k, v in data.items() if not k.startswith("_")}
    known = {f.name for f in fields(cls)}
    unknown = set(data) - known
    if unknown:
        raise ConfigError(f"Unknown keys in '{key}': {sorted(unknown)}")
    data = {k: tuple(v) if isinstance(v, list) else v for k, v in data.items()}
    return cls(**data)


# --------------------------------------------------------------------------- validation

def _check(cond: bool, message: str) -> None:
    if not cond:
        raise ConfigError(message)


def _validate(cfg: TriggerConfig) -> None:
    _check(cfg.mode in VALID_MODES, f"mode must be one of {VALID_MODES}, got {cfg.mode!r}")
    _check(cfg.cooldown_seconds >= 0, "cooldown_seconds must be >= 0")
    _check(cfg.fallback_cooldown_seconds >= 0, "fallback_cooldown_seconds must be >= 0")

    p = cfg.processing
    _check(int(p.motion_width) >= 16 and int(p.motion_height) >= 16, "processing.motion_width/height must be >= 16")
    _check(int(p.detection_max_side) >= 32, "processing.detection_max_side must be >= 32")

    m = cfg.motion
    _check(int(m.blur_kernel) in (0, 1) or (int(m.blur_kernel) > 1 and int(m.blur_kernel) % 2 == 1),
           "motion.blur_kernel must be 0/1 (off) or an odd number > 1")
    _check(0 <= m.pixel_diff_threshold <= 255, "motion.pixel_diff_threshold must be in [0, 255]")
    _check(0 < m.min_motion_ratio <= 1, "motion.min_motion_ratio must be in (0, 1]")
    _check(m.min_motion_ratio <= m.strong_motion_ratio <= 1,
           "motion.strong_motion_ratio must be in [min_motion_ratio, 1]")
    _check(int(m.strong_motion_consecutive_frames) >= 1, "motion.strong_motion_consecutive_frames must be >= 1")
    _check(0 < m.global_change_ignore_ratio <= 1, "motion.global_change_ignore_ratio must be in (0, 1]")

    d = cfg.detection
    _check(0 <= d.confidence_threshold <= 1, "detection.confidence_threshold must be in [0, 1]")
    _check(int(d.run_every_n_frames) >= 1, "detection.run_every_n_frames must be >= 1")
    _check(len(d.trigger_labels) > 0 and all(isinstance(x, str) and x for x in d.trigger_labels),
           "detection.trigger_labels must be a non-empty list of strings")
    _check(0 <= d.roi_margin <= 1, "detection.roi_margin must be in [0, 1]")
    _check(isinstance(d.run_during_cooldown, bool), "detection.run_during_cooldown must be true/false")

    mo = cfg.model
    _check(mo.backend in VALID_BACKENDS, f"model.backend must be one of {VALID_BACKENDS}")
    _check(int(mo.input_size) >= 32, "model.input_size must be >= 32")
    _check(len(mo.class_names) > 0, "model.class_names must not be empty")
    _check(0 < mo.nms_threshold <= 1, "model.nms_threshold must be in (0, 1]")

    _check(len(cfg.rois) > 0, "at least one ROI is required")
    names = [r.name for r in cfg.rois]
    _check(len(set(names)) == len(names), f"ROI names must be unique, got {names}")
