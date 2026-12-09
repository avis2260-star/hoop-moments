# models/

CoreML model for the ball/hoop detector. Default path (config `model.path`):
`models/HoopBall.mlpackage`. In the iOS app, add the model to the app target; Xcode compiles
it to `HoopBall.mlmodelc`, and `HoopBallDetector.makeForDevice(config:modelBaseURL:)` resolves
`model.path` against `Bundle.main.resourceURL` (set `model.path` to `HoopBall.mlmodelc` there).

* Classes, in order: `model.class_names` (default `["ball", "hoop"]`).
* Recommended export (Ultralytics): `yolo export model=best.pt format=coreml nms=True imgsz=640`.
  With `nms=True` Vision returns `VNRecognizedObjectObservation`s, which are used directly.
* Raw-tensor models (no NMS) also work: YOLOv8/v11 `(1, 4+nc, N)` or YOLOv5 `(1, N, 5+nc)`,
  decoded by `YOLOOutputParser` (unit-tested in `tests/TriggerTests/ObjectDetectorTests.swift`).
* Input: square `model.input_size` (default 640). Vision letterboxes (`.scaleFit`).

`model.backend`:
* `auto` – CoreML when the file exists and the TriggerApple loader is used, else the colour heuristic
* `coreml` – CoreML required (error if missing)
* `color` – colour heuristic only (plumbing / synthetic replays; not for real courts)

Model files are not committed (see `.gitignore`).
The Python reference implementation (`reference/python`) can still load a `.onnx` model.
