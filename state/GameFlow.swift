import Capture
import Foundation

/// Screen-level state of the app, independent of SwiftUI: setup → starting → running → finishing →
/// results, with recoverable errors. The view models in AppUI hold one of these and render it.
public struct GameFlow: Equatable {
    public enum Phase: Equatable {
        case setup
        case starting
        case running(dimmed: Bool)
        case finishing(progress: String)
        case results(photos: Int, clips: Int)
        case failed(AppError)
    }

    public enum Action: Equatable {
        case start
        case started
        case setDimmed(Bool)
        case finish
        case finishProgress(String)
        case finished(photos: Int, clips: Int)
        case error(CaptureError)
        case dismissError
        case newGame
    }

    public private(set) var phase: Phase = .setup
    /// Where to go back after an error is dismissed.
    private var beforeError: Phase = .setup

    public init() {}

    public var isCapturing: Bool {
        if case .running = phase { return true }
        return false
    }

    /// Applies an action; returns false (and changes nothing) when it makes no sense in this phase.
    @discardableResult
    public mutating func send(_ action: Action) -> Bool {
        switch (phase, action) {
        case (.setup, .start):
            phase = .starting
        case (.starting, .started):
            phase = .running(dimmed: false)
        case (.running, let .setDimmed(d)):
            phase = .running(dimmed: d)
        case (.running, .finish):
            phase = .finishing(progress: "")
        case (.finishing, let .finishProgress(p)):
            phase = .finishing(progress: p)
        case (.finishing, let .finished(photos, clips)):
            phase = .results(photos: photos, clips: clips)
        case (.results, .newGame), (.setup, .newGame):
            phase = .setup
        case (.failed, .dismissError):
            phase = beforeError
        case (let current, let .error(e)):
            let err = AppError(e)
            // a running game keeps running after a recoverable problem; it shows a banner instead
            if case .running = current, !err.stopsCapture { return true }
            beforeError = Self.resumePhase(after: current, error: err)
            phase = .failed(err)
        default:
            return false
        }
        return true
    }

    private static func resumePhase(after phase: Phase, error: AppError) -> Phase {
        switch phase {
        case .starting, .setup: return .setup
        case .running: return error.stopsCapture ? .setup : phase
        case .finishing: return .setup
        case .failed, .results: return phase
        }
    }
}

/// A capture error as the user sees it: Hebrew message + what to do about it.
public struct AppError: Equatable, Sendable {
    public enum Recovery: Equatable, Sendable {
        case openSettings
        case retry
        case freeSpace
        case waitToCool
        case none
    }

    public let title: String
    public let message: String
    public let recovery: Recovery
    /// Whether the game has to stop (no camera / no permission) or can continue with a banner.
    public let stopsCapture: Bool

    public init(title: String, message: String, recovery: Recovery, stopsCapture: Bool) {
        self.title = title
        self.message = message
        self.recovery = recovery
        self.stopsCapture = stopsCapture
    }

    public init(_ error: CaptureError) {
        switch error {
        case .permissionDenied:
            self.init(title: "אין גישה למצלמה", message: "כדי לצלם צריך לאשר גישה למצלמה בהגדרות האייפון.",
                      recovery: .openSettings, stopsCapture: true)
        case .permissionRestricted:
            self.init(title: "הגישה למצלמה חסומה", message: "הגישה למצלמה מוגבלת במכשיר הזה (למשל בהגבלות הורים).",
                      recovery: .none, stopsCapture: true)
        case .cameraUnavailable, .sessionConfigurationFailed:
            self.init(title: "המצלמה לא זמינה", message: "לא הצלחנו להפעיל את המצלמה. סגרו אפליקציות מצלמה אחרות ונסו שוב.",
                      recovery: .retry, stopsCapture: true)
        case let .sessionInterrupted(reason):
            self.init(title: "הצילום נעצר זמנית", message: "המצלמה הופסקה (\(reason)). הצילום יחזור לבד כשהיא תתפנה.",
                      recovery: .none, stopsCapture: false)
        case .sessionRuntimeError:
            self.init(title: "תקלה במצלמה", message: "המצלמה נתקלה בתקלה ומנסה לחזור לפעול.",
                      recovery: .retry, stopsCapture: false)
        case let .storageFull(bytes):
            self.init(title: "אין מספיק מקום", message: "נשארו \(bytes / 1_000_000) MB פנויים. פנו מקום כדי להמשיך לשמור תמונות.",
                      recovery: .freeSpace, stopsCapture: false)
        case .storageWriteFailed, .sessionNotStarted:
            self.init(title: "שמירה נכשלה", message: "לא הצלחנו לשמור תמונה. הצילום ממשיך.",
                      recovery: .none, stopsCapture: false)
        case .captureFailed, .noFrameAvailable, .encodingFailed, .analysisFailed:
            self.init(title: "צילום אחד נכשל", message: "רגע אחד לא נשמר. הצילום ממשיך כרגיל.",
                      recovery: .none, stopsCapture: false)
        }
    }

    public static let overheated = AppError(title: "הטלפון חם מאוד",
                                            message: "הניתוח הושהה כדי לקרר את הטלפון. ההקלטה ממשיכה. הרחיקו מהשמש או ממקור חום.",
                                            recovery: .waitToCool, stopsCapture: false)
}
