#if canImport(CoreML) && canImport(Vision) && canImport(CoreVideo)
import CoreML
import CoreVideo
import Foundation
import Trigger
import Vision

/// `ObjectDetector` backed by a CoreML model from `models/` (run through Vision).
///
/// Accepts both export styles of YOLO -> CoreML:
/// * with the NMS pipeline (`yolo export format=coreml nms=True`): Vision returns
///   `VNRecognizedObjectObservation`s, used directly;
/// * raw tensor output: decoded with `YOLOOutputParser` (same code as the unit tests).
///
/// Not thread-safe (one `VNCoreMLRequest` is reused): use one instance per serial queue.
public final class CoreMLObjectDetector: ObjectDetector {
    public let confidenceThreshold: Double
    public let labels: Set<String>?
    public let classNames: [String]
    public let inputSize: Int
    public let nmsThreshold: Double
    /// Floor for raw-tensor decoding; the engine applies the real `confidence_threshold` afterwards.
    public let rawConfidenceFloor: Double
    private let request: VNCoreMLRequest

    public init(
        modelURL: URL,
        classNames: [String] = ["ball", "hoop"],
        inputSize: Int = 640,
        nmsThreshold: Double = 0.45,
        rawConfidenceFloor: Double = 0.05,
        computeUnits: MLComputeUnits = .all,
        confidenceThreshold: Double = 0,
        labels: Set<String>? = nil
    ) throws {
        // .mlmodel / .mlpackage must be compiled first; .mlmodelc (what Xcode bundles) loads directly.
        let compiledURL: URL
        if modelURL.pathExtension == "mlmodelc" {
            compiledURL = modelURL
        } else {
            compiledURL = try MLModel.compileModel(at: modelURL)
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        let model = try MLModel(contentsOf: compiledURL, configuration: configuration)
        let visionRequest = VNCoreMLRequest(model: try VNCoreMLModel(for: model))
        visionRequest.imageCropAndScaleOption = .scaleFit  // letterbox, matches LetterboxTransform
        request = visionRequest
        self.classNames = classNames
        self.inputSize = inputSize
        self.nmsThreshold = nmsThreshold
        self.rawConfidenceFloor = rawConfidenceFloor
        self.confidenceThreshold = confidenceThreshold
        self.labels = labels
    }

    public convenience init(modelURL: URL, modelConfig: ModelConfig) throws {
        try self.init(modelURL: modelURL, classNames: modelConfig.classNames, inputSize: modelConfig.inputSize,
                      nmsThreshold: modelConfig.nmsThreshold)
    }

    public func detectRaw(in image: ImageFrame) throws -> [Detection] {
        let handler = VNImageRequestHandler(cvPixelBuffer: try image.makePixelBuffer(), orientation: .up, options: [:])
        try handler.perform([request])
        let results = request.results ?? []
        let w = Double(image.width), h = Double(image.height)

        let objects = results.compactMap { $0 as? VNRecognizedObjectObservation }
        if !objects.isEmpty {
            return objects.compactMap { obs in
                guard let top = obs.labels.first else { return nil }
                // Vision: normalized, origin bottom-left -> pixels, origin top-left.
                let r = obs.boundingBox
                let box = BoundingBox(x: Double(r.minX) * w, y: (1 - Double(r.maxY)) * h,
                                      width: Double(r.width) * w, height: Double(r.height) * h)
                return Detection(label: top.identifier, boundingBox: box, confidence: Double(top.confidence))
            }
        }

        guard let feature = results.compactMap({ $0 as? VNCoreMLFeatureValueObservation }).first,
              let array = feature.featureValue.multiArrayValue else { return [] }
        let values = (0..<array.count).map { array[$0].floatValue }
        return try YOLOOutputParser.parse(
            values: values, shape: array.shape.map(\.intValue), classNames: classNames,
            confidenceThreshold: rawConfidenceFloor, nmsThreshold: nmsThreshold,
            transform: LetterboxTransform(sourceWidth: image.width, sourceHeight: image.height, targetSize: inputSize),
            imageWidth: image.width, imageHeight: image.height
        )
    }
}

extension HoopBallDetector {
    /// Device factory: CoreML model from `config.model.path` (resolved against `modelBaseURL`,
    /// typically `Bundle.main.resourceURL`) with the colour heuristic as `auto` fallback.
    public static func makeForDevice(config: TriggerConfig, modelBaseURL: URL? = Bundle.main.resourceURL) throws -> HoopBallDetector {
        try make(config: config, modelBaseURL: modelBaseURL) { url, modelConfig in
            try CoreMLObjectDetector(modelURL: url, modelConfig: modelConfig)
        }
    }
}

extension TriggerEngine {
    /// Engine wired with the CoreML-backed `HoopBallDetector` when the mode needs a detector.
    public static func makeForDevice(config: TriggerConfig, mode: TriggerMode? = nil,
                                     modelBaseURL: URL? = Bundle.main.resourceURL) throws -> TriggerEngine {
        let resolved = mode ?? config.mode
        let detector: ObjectDetector? = resolved == .motionOnly
            ? nil : try HoopBallDetector.makeForDevice(config: config, modelBaseURL: modelBaseURL)
        return try TriggerEngine(config: config, detector: detector, mode: resolved)
    }
}
#endif
