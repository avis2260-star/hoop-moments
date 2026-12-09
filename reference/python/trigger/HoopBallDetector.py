"""Initial ball/hoop detector implementations.

* `OnnxYoloDetector`   — wraps a YOLO-style ONNX model from `models/` (OpenCV DNN, no extra deps).
                          Supports YOLOv8/v11 output (1, 4+nc, N) and YOLOv5 output (1, N, 5+nc).
* `ColorBallDetector`  — dependency-free heuristic: orange, round blob -> "ball".  Good enough for
                          plumbing / synthetic replays; NOT a substitute for a trained model on real
                          courts (wooden floors and jerseys can be orange).
* `HoopBallDetector`   — facade used by the engine: picks the ONNX model when present, otherwise
                          falls back to the colour heuristic (`backend="auto"`).
"""

from __future__ import annotations

import math
from pathlib import Path
from typing import TYPE_CHECKING, Iterable, Sequence

import cv2
import numpy as np

from .geometry import BoundingBox
from .ObjectDetector import Detection, ObjectDetector

if TYPE_CHECKING:  # pragma: no cover
    from .config import TriggerConfig


# --------------------------------------------------------------------------- colour heuristic

class ColorBallDetector(ObjectDetector):
    name = "color"

    def __init__(
        self,
        hsv_lower: tuple[int, int, int] = (5, 120, 90),
        hsv_upper: tuple[int, int, int] = (25, 255, 255),
        min_radius_px: float = 3.0,
        max_area_ratio: float = 0.25,
        min_circularity: float = 0.55,
        confidence_threshold: float = 0.0,
        labels: Iterable[str] | None = None,
    ) -> None:
        super().__init__(confidence_threshold, labels)
        self._lower = np.array(hsv_lower, dtype=np.uint8)
        self._upper = np.array(hsv_upper, dtype=np.uint8)
        self._min_area = math.pi * min_radius_px ** 2
        self._max_area_ratio = max_area_ratio
        self._min_circularity = min_circularity
        self._kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (3, 3))

    def _detect(self, image: np.ndarray) -> Sequence[Detection]:
        if image.ndim != 3 or image.shape[2] < 3:
            return []  # colour heuristic needs a BGR image
        hsv = cv2.cvtColor(np.ascontiguousarray(image[:, :, :3]), cv2.COLOR_BGR2HSV)
        mask = cv2.inRange(hsv, self._lower, self._upper)
        mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, self._kernel)
        contours = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)[-2]

        max_area = self._max_area_ratio * image.shape[0] * image.shape[1]
        detections: list[Detection] = []
        for contour in contours:
            area = cv2.contourArea(contour)
            if area < self._min_area or area > max_area:
                continue
            perimeter = cv2.arcLength(contour, True)
            if perimeter <= 0:
                continue
            circularity = min(1.0, 4.0 * math.pi * area / (perimeter * perimeter))
            if circularity < self._min_circularity:
                continue
            _, radius = cv2.minEnclosingCircle(contour)
            fill = min(1.0, area / (math.pi * radius * radius)) if radius > 0 else 0.0
            confidence = float(np.clip(0.5 * circularity + 0.5 * fill, 0.0, 1.0))
            x, y, w, h = cv2.boundingRect(contour)
            detections.append(Detection("ball", BoundingBox(x, y, w, h), confidence))
        return detections


# --------------------------------------------------------------------------- ONNX / YOLO

def letterbox(image: np.ndarray, size: int, pad_value: int = 114) -> tuple[np.ndarray, float, tuple[int, int]]:
    """Resize keeping aspect ratio and pad to size x size. Returns (image, scale, (pad_x, pad_y))."""
    if image.ndim == 2:
        image = cv2.cvtColor(image, cv2.COLOR_GRAY2BGR)
    elif image.shape[2] == 4:
        image = cv2.cvtColor(image, cv2.COLOR_BGRA2BGR)
    h, w = image.shape[:2]
    scale = min(size / w, size / h)
    new_w, new_h = max(1, round(w * scale)), max(1, round(h * scale))
    resized = cv2.resize(image, (new_w, new_h), interpolation=cv2.INTER_LINEAR)
    pad_x, pad_y = (size - new_w) // 2, (size - new_h) // 2
    canvas = np.full((size, size, 3), pad_value, dtype=np.uint8)
    canvas[pad_y:pad_y + new_h, pad_x:pad_x + new_w] = resized
    return canvas, scale, (pad_x, pad_y)


def _nms(boxes: np.ndarray, scores: np.ndarray, iou_threshold: float) -> list[int]:
    """Greedy NMS on xyxy boxes. Returns kept indices (highest score first)."""
    x1, y1, x2, y2 = boxes[:, 0], boxes[:, 1], boxes[:, 2], boxes[:, 3]
    areas = np.clip(x2 - x1, 0, None) * np.clip(y2 - y1, 0, None)
    order = scores.argsort()[::-1]
    keep: list[int] = []
    while order.size:
        i = int(order[0])
        keep.append(i)
        rest = order[1:]
        w = np.clip(np.minimum(x2[i], x2[rest]) - np.maximum(x1[i], x1[rest]), 0, None)
        h = np.clip(np.minimum(y2[i], y2[rest]) - np.maximum(y1[i], y1[rest]), 0, None)
        inter = w * h
        iou = inter / (areas[i] + areas[rest] - inter + 1e-9)
        order = rest[iou <= iou_threshold]
    return keep


def parse_yolo_output(
    output: np.ndarray,
    class_names: Sequence[str],
    conf_threshold: float = 0.25,
    nms_threshold: float = 0.45,
    scale: float = 1.0,
    pad: tuple[float, float] = (0.0, 0.0),
    image_shape: tuple[int, ...] | None = None,
) -> list[Detection]:
    """Decode raw YOLO output into detections in original-image pixels (letterbox undone)."""
    arr = np.asarray(output, dtype=np.float32)
    while arr.ndim > 2 and arr.shape[0] == 1:
        arr = arr[0]
    if arr.ndim != 2:
        raise ValueError(f"unexpected YOLO output shape {np.shape(output)}")
    nc = len(class_names)
    widths = (4 + nc, 5 + nc)
    if arr.shape[1] not in widths and arr.shape[0] in widths:
        arr = arr.T  # YOLOv8 layout (C, N) -> (N, C)
    if arr.shape[1] == 4 + nc:
        class_scores = arr[:, 4:]
    elif arr.shape[1] == 5 + nc:
        class_scores = arr[:, 5:] * arr[:, 4:5]  # YOLOv5: objectness * class prob
    else:
        raise ValueError(f"YOLO output width {arr.shape[1]} does not match {nc} class names")
    if arr.shape[0] == 0:
        return []

    class_ids = class_scores.argmax(axis=1)
    confidences = class_scores[np.arange(len(class_ids)), class_ids]
    keep = confidences >= conf_threshold
    if not keep.any():
        return []
    arr, class_ids, confidences = arr[keep], class_ids[keep], confidences[keep]

    cx, cy, w, h = arr[:, 0], arr[:, 1], arr[:, 2], arr[:, 3]
    boxes = np.stack([
        (cx - w / 2 - pad[0]) / scale,
        (cy - h / 2 - pad[1]) / scale,
        (cx + w / 2 - pad[0]) / scale,
        (cy + h / 2 - pad[1]) / scale,
    ], axis=1)

    detections: list[Detection] = []
    for cls in np.unique(class_ids):
        idx = np.where(class_ids == cls)[0]
        for k in _nms(boxes[idx], confidences[idx], nms_threshold):
            b = BoundingBox.from_xyxy(*boxes[idx[k]])
            if image_shape is not None:
                b = b.clipped(image_shape[1], image_shape[0])
            if b.area > 0:
                detections.append(Detection(class_names[int(cls)], b, float(confidences[idx[k]])))
    detections.sort(key=lambda d: d.confidence, reverse=True)
    return detections


class OnnxYoloDetector(ObjectDetector):
    name = "onnx"

    def __init__(
        self,
        model_path: str | Path,
        class_names: Sequence[str] = ("ball", "hoop"),
        input_size: int = 640,
        nms_threshold: float = 0.45,
        raw_confidence_floor: float = 0.05,
        confidence_threshold: float = 0.0,
        labels: Iterable[str] | None = None,
    ) -> None:
        super().__init__(confidence_threshold, labels)
        path = Path(model_path)
        if not path.is_file():
            raise FileNotFoundError(f"ONNX model not found: {path}")
        # Prefer loading from a byte buffer: avoids non-ASCII path issues on Windows.
        try:
            self._net = cv2.dnn.readNetFromONNX(np.fromfile(str(path), dtype=np.uint8))
        except (cv2.error, TypeError):
            self._net = cv2.dnn.readNetFromONNX(str(path))
        self.class_names = tuple(class_names)
        self.input_size = int(input_size)
        self.nms_threshold = float(nms_threshold)
        self.raw_confidence_floor = float(raw_confidence_floor)

    def _detect(self, image: np.ndarray) -> Sequence[Detection]:
        boxed, scale, pad = letterbox(image, self.input_size)
        blob = cv2.dnn.blobFromImage(boxed, 1.0 / 255.0, (self.input_size, self.input_size), swapRB=True, crop=False)
        self._net.setInput(blob)
        output = self._net.forward()
        return parse_yolo_output(
            output, self.class_names, self.raw_confidence_floor, self.nms_threshold,
            scale, pad, image.shape,
        )


# --------------------------------------------------------------------------- facade

class HoopBallDetector(ObjectDetector):
    """Ball/hoop detector used by TriggerEngine. backend: 'auto' | 'onnx' | 'color'."""

    name = "hoop_ball"

    def __init__(
        self,
        backend: str = "auto",
        model_path: str | Path | None = None,
        class_names: Sequence[str] = ("ball", "hoop"),
        input_size: int = 640,
        nms_threshold: float = 0.45,
        confidence_threshold: float = 0.0,
        labels: Iterable[str] | None = None,
    ) -> None:
        super().__init__(confidence_threshold, labels)
        if backend == "auto":
            is_onnx = model_path is not None and Path(model_path).suffix == ".onnx" and Path(model_path).is_file()
            backend = "onnx" if is_onnx else "color"
        if backend == "coreml":
            raise ValueError("backend 'coreml' is only available in the Swift package (TriggerApple)")
        if backend == "onnx":
            if model_path is None:
                raise ValueError("backend 'onnx' requires model_path")
            self._impl: ObjectDetector = OnnxYoloDetector(model_path, class_names, input_size, nms_threshold)
        elif backend == "color":
            self._impl = ColorBallDetector()
        else:
            raise ValueError(f"unknown backend {backend!r}")
        self.backend = backend

    @classmethod
    def from_config(cls, config: "TriggerConfig") -> "HoopBallDetector":
        m = config.model
        return cls(
            backend=m.backend,
            model_path=m.resolved_path(),
            class_names=m.class_names,
            input_size=m.input_size,
            nms_threshold=m.nms_threshold,
            confidence_threshold=config.detection.confidence_threshold,
        )

    def _detect(self, image: np.ndarray) -> Sequence[Detection]:
        return self._impl.detect(image)
