import Foundation
import AVFoundation
import Vision
import os

/// One-shot presence detection. Abstracted so the coordinator is testable.
protocol PresenceDetecting {
    func check(completion: @escaping (Result<Bool, Error>) -> Void)
}

/// Pulsed camera + Vision face detection. Opens a session, grabs ONE frame,
/// runs VNDetectFaceRectanglesRequest, tears everything down. The single
/// CVPixelBuffer is discarded immediately after detection.
final class PresenceChecker: PresenceDetecting {

    enum Error: Swift.Error {
        case noCamera
        case authorizationDenied
        case captureFailed
        case timeout

        /// True for errors where the camera is unavailable (denied / no hardware),
        /// meaning presence detection can't work and the app should fall back to
        /// input-only mode. False for transient errors (retry at next idle edge).
        var isUnavailable: Bool {
            switch self {
            case .noCamera, .authorizationDenied: return true
            case .captureFailed, .timeout: return false
            }
        }
    }

    /// Timeout for the capture (cold start + grab + detect). Only starts once
    /// `runCapture` begins, so the TCC permission prompt does NOT eat into it.
    /// Generous because AVCaptureSession cold-start + auto-exposure settle can
    /// take ~1s on first use.
    private let timeout: TimeInterval = 6

    func check(completion: @escaping (Result<Bool, Swift.Error>) -> Void) {
        // One-shot guard: the 4s timeout and an in-flight frame on the capture
        // queue can both fire. Route every completion through `finish` so the
        // coordinator's `apply()` only ever sees a single result.
        let lock = NSLock()
        var hasCompleted = false
        let finish: (Result<Bool, Swift.Error>) -> Void = { result in
            lock.lock()
            let already = hasCompleted
            if !already { hasCompleted = true }
            lock.unlock()
            guard !already else { return }
            completion(result)
        }

        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.runCapture(finish: finish)
                } else {
                    finish(.failure(PresenceChecker.Error.authorizationDenied))
                }
            }
            return
        default:
            finish(.failure(PresenceChecker.Error.authorizationDenied))
            return
        }
        runCapture(finish: finish)
    }

    private func runCapture(finish: @escaping (Result<Bool, Swift.Error>) -> Void) {
        let session = AVCaptureSession()
        session.sessionPreset = .low

        guard let camera = AVCaptureDevice.default(for: .video) else {
            finish(.failure(PresenceChecker.Error.noCamera)); return
        }
        guard let input = try? AVCaptureDeviceInput(device: camera) else {
            finish(.failure(PresenceChecker.Error.captureFailed)); return
        }
        guard session.canAddInput(input) else {
            finish(.failure(PresenceChecker.Error.captureFailed)); return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true

        guard session.canAddOutput(output) else {
            finish(.failure(PresenceChecker.Error.captureFailed)); return
        }
        session.addOutput(output)

        let grabber = FrameGrabber()
        grabber.onFirstFrame = { [weak self] pixelBuffer in
            guard let self else { return }
            session.stopRunning()
            self.detectPresence(in: pixelBuffer, finish: finish)
        }

        // Capture on a background queue; callback hops to completion handler.
        // Hoisted to a named local so the timeout closure can nil `onFirstFrame`
        // on the same serial queue that owns it (avoids a cross-queue data race).
        let captureQueue = DispatchQueue(label: "com.attention.capture")
        output.setSampleBufferDelegate(grabber, queue: captureQueue)

        // Timeout: never hold the camera open indefinitely.
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            // Break the session->output->grabber->onFirstFrame->session cycle on
            // the no-frame path: nil the closure on the capture queue it's owned
            // by (captureOutput nil's it on the frame-arrives path; whichever
            // fires first wins cleanly).
            captureQueue.async { grabber.onFirstFrame = nil }
            session.stopRunning()
            finish(.failure(PresenceChecker.Error.timeout))
        }

        session.startRunning()
    }

    private func detectPresence(in pixelBuffer: CVPixelBuffer,
                                finish: @escaping (Result<Bool, Swift.Error>) -> Void) {
        let faceRequest = VNDetectFaceRectanglesRequest()
        let bodyRequest = VNDetectHumanRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try handler.perform([faceRequest, bodyRequest])
                let hasFace = !(faceRequest.results?.isEmpty ?? true)
                let hasBody = !(bodyRequest.results?.isEmpty ?? true)
                // pixelBuffer drops out of scope here -> discarded.
                Logger.attention.info("presence: face=\(hasFace, privacy: .public) body=\(hasBody, privacy: .public)")
                finish(.success(hasFace || hasBody))
            } catch {
                finish(.failure(PresenceChecker.Error.captureFailed))
            }
        }
    }
}

/// Captures the first video frame, then stops forwarding.
private final class FrameGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onFirstFrame: ((CVPixelBuffer) -> Void)?
    private var fired = false

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard !fired,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        fired = true
        onFirstFrame?(buffer)
        // Release the closure's strong capture of the AVCaptureSession,
        // breaking the session->output->grabber->closure->session retain
        // cycle (AVCaptureVideoDataOutput retains its delegate strongly).
        onFirstFrame = nil
    }
}
