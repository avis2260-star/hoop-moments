import tempfile
import unittest
from pathlib import Path

import cv2
import numpy as np

from trigger import BoundingBox, CallbackDetector, ColorBallDetector, Detection, HoopBallDetector, load_config
from trigger.HoopBallDetector import letterbox, parse_yolo_output


def court(w=320, h=180):
    return np.full((h, w, 3), (90, 80, 70), np.uint8)


class ColorBallDetectorTests(unittest.TestCase):
    def setUp(self):
        self.det = ColorBallDetector()

    def test_finds_orange_ball(self):
        img = court()
        cv2.circle(img, (200, 60), 10, (0, 120, 240), -1)
        dets = self.det.detect(img)
        self.assertEqual(len(dets), 1)
        d = dets[0]
        self.assertEqual(d.label, "ball")
        self.assertGreater(d.confidence, 0.7)
        self.assertGreater(d.bounding_box.iou(BoundingBox(190, 50, 21, 21)), 0.7)

    def test_ignores_non_ball_shapes_and_colours(self):
        img = court()
        cv2.circle(img, (60, 60), 10, (200, 80, 30), -1)            # blue ball
        cv2.line(img, (100, 120), (160, 120), (0, 0, 220), 3)        # red rim
        cv2.rectangle(img, (200, 100), (300, 106), (0, 120, 240), -1)  # orange stripe (not round)
        self.assertEqual(self.det.detect(img), [])

    def test_grayscale_input_returns_nothing(self):
        self.assertEqual(self.det.detect(court()[:, :, 0]), [])


class ObjectDetectorInterfaceTests(unittest.TestCase):
    def test_roi_crop_and_coordinates_mapped_back(self):
        det = CallbackDetector(lambda img: [Detection("ball", BoundingBox(10, 10, 20, 20), 0.9)])
        frame = court()
        out = det.detect(frame, roi=BoundingBox(100, 50, 80, 60))
        self.assertEqual(det.last_image_shape[:2], (60, 80))  # detector only saw the crop
        self.assertEqual(out[0].bounding_box, BoundingBox(110, 60, 20, 20))

    def test_downscale_to_max_side_and_back(self):
        det = CallbackDetector(lambda img: [Detection("ball", BoundingBox(10, 10, 20, 20), 0.9)])
        frame = np.zeros((1080, 1920, 3), np.uint8)
        out = det.detect(frame, max_side=480)
        self.assertEqual(max(det.last_image_shape[:2]), 480)
        self.assertEqual(out[0].bounding_box, BoundingBox(40, 40, 80, 80))

    def test_threshold_and_label_filter(self):
        dets = [Detection("ball", BoundingBox(0, 0, 5, 5), 0.3),
                Detection("ball", BoundingBox(5, 5, 5, 5), 0.8),
                Detection("hoop", BoundingBox(9, 9, 5, 5), 0.95)]
        det = CallbackDetector(lambda img: dets, confidence_threshold=0.5, labels={"ball"})
        out = det.detect(court())
        self.assertEqual([(d.label, d.confidence) for d in out], [("ball", 0.8)])

    def test_roi_outside_frame_returns_nothing(self):
        det = CallbackDetector(lambda img: [Detection("ball", BoundingBox(0, 0, 5, 5), 1.0)])
        self.assertEqual(det.detect(court(), roi=BoundingBox(400, 300, 50, 50)), [])
        self.assertEqual(det.calls, 0)

    def test_to_dict_shape(self):
        d = Detection("ball", BoundingBox(1, 2, 3, 4), 0.123456)
        self.assertEqual(d.to_dict(), {"label": "ball", "boundingBox": {"x": 1, "y": 2, "width": 3, "height": 4},
                                       "confidence": 0.1235})


class HoopBallDetectorTests(unittest.TestCase):
    def test_auto_falls_back_to_color_without_model(self):
        det = HoopBallDetector(backend="auto", model_path=Path("models/does_not_exist.onnx"))
        self.assertEqual(det.backend, "color")
        img = court()
        cv2.circle(img, (100, 100), 9, (0, 120, 240), -1)
        self.assertEqual(det.detect(img)[0].label, "ball")

    def test_from_config_uses_threshold(self):
        cfg = load_config(overrides={"model": {"backend": "color"}, "detection": {"confidence_threshold": 0.99}})
        det = HoopBallDetector.from_config(cfg)
        self.assertEqual(det.confidence_threshold, 0.99)

    def test_onnx_backend_requires_file(self):
        with tempfile.TemporaryDirectory() as tmp, self.assertRaises(FileNotFoundError):
            HoopBallDetector(backend="onnx", model_path=Path(tmp) / "missing.onnx")
        with self.assertRaises(ValueError):
            HoopBallDetector(backend="magic")


class YoloParsingTests(unittest.TestCase):
    names = ("ball", "hoop")

    def test_yolov8_layout_with_nms(self):
        # rows: cx, cy, w, h, score_ball, score_hoop ; columns = candidates -> shape (1, 6, N)
        cands = np.array([
            [100, 100, 20, 20, 0.90, 0.01],
            [102, 101, 20, 20, 0.80, 0.02],   # duplicate of the first -> removed by NMS
            [300, 80, 60, 40, 0.05, 0.70],    # hoop
            [400, 400, 10, 10, 0.10, 0.10],   # below threshold
        ], np.float32)
        out = parse_yolo_output(cands.T[None], self.names, conf_threshold=0.25, nms_threshold=0.45)
        self.assertEqual([d.label for d in out], ["ball", "hoop"])
        self.assertAlmostEqual(out[0].confidence, 0.9, places=5)
        self.assertEqual(out[0].bounding_box, BoundingBox(90, 90, 20, 20))

    def test_yolov5_layout_uses_objectness(self):
        cands = np.array([[100, 100, 20, 20, 0.5, 0.9, 0.1]], np.float32)  # (N, 5+nc)
        out = parse_yolo_output(cands[None], self.names, conf_threshold=0.25)
        self.assertAlmostEqual(out[0].confidence, 0.45, places=5)

    def test_letterbox_roundtrip(self):
        img = np.zeros((360, 640, 3), np.uint8)
        boxed, scale, pad = letterbox(img, 320)
        self.assertEqual(boxed.shape, (320, 320, 3))
        self.assertEqual(pad, (0, 70))
        # a box at (100,50,40,40) in the original lands at (50, 95, 20, 20) in model space
        cands = np.array([[60, 105, 20, 20, 0.9, 0.0]], np.float32)  # center of (50,95,20,20)
        out = parse_yolo_output(cands, self.names, scale=scale, pad=pad, image_shape=img.shape)
        b = out[0].bounding_box
        self.assertAlmostEqual(b.x, 100, places=3)
        self.assertAlmostEqual(b.y, 50, places=3)
        self.assertAlmostEqual(b.width, 40, places=3)

    def test_bad_width_raises(self):
        with self.assertRaises(ValueError):
            parse_yolo_output(np.zeros((1, 9, 5), np.float32), self.names)


if __name__ == "__main__":
    unittest.main()
