"""Pure per-detection features: jersey colour, pose cues, image quality. No model, no I/O."""

from __future__ import annotations

import cv2
import numpy as np

# COCO-17 keypoints
NOSE, L_SHO, R_SHO, L_ELB, R_ELB, L_WRI, R_WRI = 0, 5, 6, 7, 8, 9, 10
L_HIP, R_HIP, L_KNEE, R_KNEE, L_ANK, R_ANK = 11, 12, 13, 14, 15, 16
KP_MIN_CONF = 0.35


def hex_to_lab(hex_color: str) -> np.ndarray:
    h = hex_color.lstrip("#")
    rgb = np.array([[[int(h[4:6], 16), int(h[2:4], 16), int(h[0:2], 16)]]], np.uint8)  # as BGR
    return lab_to_cie(cv2.cvtColor(rgb, cv2.COLOR_BGR2LAB)[0, 0])


def lab_to_cie(lab8: np.ndarray) -> np.ndarray:
    """OpenCV 8-bit Lab -> CIE L*a*b* (L 0..100, a/b centred on 0)."""
    lab8 = np.asarray(lab8, np.float64)
    return np.array([lab8[0] * 100.0 / 255.0, lab8[1] - 128.0, lab8[2] - 128.0])


def cie_to_hex(lab: np.ndarray) -> str:
    l8 = np.array([[[np.clip(lab[0] * 255 / 100, 0, 255), np.clip(lab[1] + 128, 0, 255), np.clip(lab[2] + 128, 0, 255)]]], np.uint8)
    b, g, r = cv2.cvtColor(l8, cv2.COLOR_LAB2BGR)[0, 0]
    return f"#{r:02x}{g:02x}{b:02x}"


def delta_e(a: np.ndarray, b: np.ndarray) -> float:
    """CIE76 colour distance; lightness down-weighted (gym lighting varies more than hue)."""
    d = np.asarray(a, float) - np.asarray(b, float)
    return float(np.sqrt((0.5 * d[0]) ** 2 + d[1] ** 2 + d[2] ** 2))


def chroma(lab) -> float:
    return float(np.hypot(lab[1], lab[2]))


def team_distance(lab, ref) -> float:
    """Shirt colour distance that survives camera exposure: a coloured reference is matched mainly by
    hue (cameras render the same shirt much darker/lighter than its nominal colour); an achromatic
    one (black / white / grey) by low chroma and lightness. Comparable to delta_e: <~25 = same."""
    lab, ref = np.asarray(lab, float), np.asarray(ref, float)
    cr, cl = chroma(ref), chroma(lab)
    if cr >= 15:
        dh = abs((np.degrees(np.arctan2(lab[2], lab[1]) - np.arctan2(ref[2], ref[1])) + 180) % 360 - 180)
        return float(0.5 * dh + 2.0 * max(0.0, 14.0 - cl))
    return float(1.2 * cl + 0.4 * abs(lab[0] - ref[0]))


def torso_polygon(box: np.ndarray, kps: np.ndarray | None) -> np.ndarray:
    """Shirt area: shoulders->hips quad shrunk toward its centre; bbox band as fallback."""
    x1, y1, x2, y2 = box
    if kps is not None:
        pts = kps[[L_SHO, R_SHO, R_HIP, L_HIP]]
        if (pts[:, 2] >= KP_MIN_CONF).all():
            quad = pts[:, :2]
            c = quad.mean(axis=0)
            return (c + (quad - c) * 0.6).astype(np.int32)
    w, h = x2 - x1, y2 - y1
    return np.array([[x1 + 0.3 * w, y1 + 0.22 * h], [x2 - 0.3 * w, y1 + 0.22 * h],
                     [x2 - 0.3 * w, y1 + 0.45 * h], [x1 + 0.3 * w, y1 + 0.45 * h]], np.int32)


def jersey_lab(frame: np.ndarray, box: np.ndarray, kps: np.ndarray | None) -> np.ndarray | None:
    """Median CIE Lab of the shirt pixels, or None when the area is too small."""
    poly = torso_polygon(box, kps)
    x, y, w, h = cv2.boundingRect(poly)
    x, y = max(0, x), max(0, y)
    w, h = min(w, frame.shape[1] - x), min(h, frame.shape[0] - y)
    if w < 3 or h < 3:
        return None
    crop = frame[y:y + h, x:x + w]
    mask = np.zeros((h, w), np.uint8)
    cv2.fillPoly(mask, [poly - [x, y]], 1)
    if mask.sum() < 12:
        return None
    lab8 = cv2.cvtColor(np.ascontiguousarray(crop), cv2.COLOR_BGR2LAB)[mask.astype(bool)].astype(np.float64)
    lab = np.column_stack([lab8[:, 0] * 100.0 / 255.0, lab8[:, 1] - 128.0, lab8[:, 2] - 128.0])
    # numbers, folds and shadows pull a plain median toward grey: keep the more saturated half
    chroma = np.hypot(lab[:, 1], lab[:, 2])
    keep = chroma >= np.median(chroma)
    return np.median(lab[keep], axis=0)


def _kp(kps: np.ndarray, i: int) -> np.ndarray | None:
    return kps[i, :2] if kps[i, 2] >= KP_MIN_CONF else None


def arms_up(kps: np.ndarray, height: float) -> float:
    """0..1: how far the highest wrist is above the shoulders (shooting, blocking, rebounding)."""
    shoulders = [p for p in (_kp(kps, L_SHO), _kp(kps, R_SHO)) if p is not None]
    wrists = [p for p in (_kp(kps, L_WRI), _kp(kps, R_WRI)) if p is not None]
    if not shoulders or not wrists or height <= 0:
        return 0.0
    rise = (min(p[1] for p in shoulders) - min(p[1] for p in wrists)) / height
    return float(np.clip(rise / 0.30, 0.0, 1.0))


def ankle_y(kps: np.ndarray) -> float | None:
    ys = [p[1] for p in (_kp(kps, L_ANK), _kp(kps, R_ANK)) if p is not None]
    return float(max(ys)) if ys else None


def hip_y(kps: np.ndarray) -> float | None:
    ys = [p[1] for p in (_kp(kps, L_HIP), _kp(kps, R_HIP)) if p is not None]
    return float(np.mean(ys)) if ys else None


def wrists(kps: np.ndarray) -> list[np.ndarray]:
    return [p for p in (_kp(kps, L_WRI), _kp(kps, R_WRI)) if p is not None]


def sharpness(frame: np.ndarray, box: np.ndarray) -> float:
    """Variance of the Laplacian on the (grey) player crop — higher = sharper."""
    x1, y1, x2, y2 = (int(v) for v in box)
    x1, y1 = max(0, x1), max(0, y1)
    crop = frame[y1:max(y1 + 1, y2), x1:max(x1 + 1, x2)]
    if crop.size == 0:
        return 0.0
    gray = cv2.cvtColor(crop, cv2.COLOR_BGR2GRAY)
    return float(cv2.Laplacian(gray, cv2.CV_64F).var())


def box_iou(a: np.ndarray, b: np.ndarray) -> float:
    w = min(a[2], b[2]) - max(a[0], b[0])
    h = min(a[3], b[3]) - max(a[1], b[1])
    if w <= 0 or h <= 0:
        return 0.0
    inter = w * h
    return float(inter / ((a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter))


def point_in_polygon(pt: tuple[float, float], poly: np.ndarray | None) -> bool:
    if poly is None:
        return True
    return cv2.pointPolygonTest(poly.astype(np.float32), (float(pt[0]), float(pt[1])), False) >= 0
