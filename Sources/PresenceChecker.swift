import Foundation
import AVFoundation
import Vision
import os

/// One-shot presence detection. Abstracted so the coordinator is testable.
protocol PresenceDetecting {
    func check(completion: @escaping (Result<Bool, Error>) -> Void)
    /// Cancel an in-flight `check`: stop the capture session at once and ensure
    /// the pending completion never delivers a (stale) result. Safe to call when
    /// no check is running — and safe to race a check that is still cold-starting.
    func cancel()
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

    /// Mutable state shared between one `check()` and `cancel()`. The
    /// coordinator guarantees at most one in-flight check, so a single slot
    /// suffices. Owns the one-shot/cancel bookkeeping and the live capture
    /// refs, so the timeout closure can hold only this lightweight object and
    /// never the AVCaptureSession itself (a finished check leaves no capture
    /// resources retained for the timeout's remainder).
    private final class CheckHandle {
        let lock = NSLock()
        let completion: (Result<Bool, Swift.Error>) -> Void
        var completed = false
        var cancelled = false
        var session: AVCaptureSession?
        var captureQueue: DispatchQueue?
        var grabber: FrameGrabber?

        init(completion: @escaping (Result<Bool, Swift.Error>) -> Void) {
            self.completion = completion
        }

        /// Deliver at most one result, and drop it entirely if this check was
        /// cancelled (its result is stale by definition once the coordinator
        /// has moved to .screenOff/.disabled). Also releases the capture refs
        /// on the normal completion path — cancel() and the timeout do their
        /// own teardown.
        func finish(_ result: Result<Bool, Swift.Error>) {
            lock.lock()
            let already = completed
            completed = true
            let cancelled = self.cancelled
            session = nil
            captureQueue = nil
            grabber = nil
            lock.unlock()
            guard !already, !cancelled else { return }
            completion(result)
        }

        /// Detach the capture resources and stop the session (camera indicator
        /// off). Nil the grabber closure on the capture queue that owns it,
        /// breaking the session->output->grabber->closure->session retain
        /// cycle (AVCaptureVideoDataOutput retains its delegate strongly).
        /// Idempotent; a no-op when nothing is attached.
        func teardown() {
            lock.lock()
            let session = self.session
            let captureQueue = self.captureQueue
            let grabber = self.grabber
            self.session = nil
            self.captureQueue = nil
            self.grabber = nil
            lock.unlock()
            captureQueue?.async { grabber?.onFirstFrame = nil }
            session?.stopRunning()
        }
    }
    private let slot = NSLock()
    private var current: CheckHandle?

    func check(completion: @escaping (Result<Bool, Swift.Error>) -> Void) {
        let handle = CheckHandle(completion: completion)
        slot.lock(); current = handle; slot.unlock()

        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.startCapture(handle: handle)
                } else {
                    handle.finish(.failure(PresenceChecker.Error.authorizationDenied))
                }
            }
            return
        default:
            handle.finish(.failure(PresenceChecker.Error.authorizationDenied))
            return
        }
        startCapture(handle: handle)
    }

    func cancel() {
        slot.lock()
        let handle = current
        current = nil
        slot.unlock()
        guard let handle else { return }
        handle.lock.lock()
        handle.cancelled = true
        handle.lock.unlock()
        // Marks the pending result stale and tears down whatever capture
        // resources exist. If the async cold-start in startCapture hasn't
        // attached the session yet, its post-attach cancelled check bails
        // before startRunning().
        handle.teardown()
    }

    /// Cold-start the capture off the caller's thread: `check()` is invoked
    /// while the coordinator holds its recursive lock, and
    /// `session.startRunning()` blocks for up to ~1s on first use — no other
    /// thread (menu UI, timers, poll) should wait on that.
    private func startCapture(handle: CheckHandle) {
        DispatchQueue.global(qos: .userInitiated).async { self.runCapture(handle: handle) }
    }

    private func runCapture(handle: CheckHandle) {
        let session = AVCaptureSession()
        session.sessionPreset = .low

        guard let camera = AVCaptureDevice.default(for: .video) else {
            handle.finish(.failure(PresenceChecker.Error.noCamera)); return
        }
        guard let input = try? AVCaptureDeviceInput(device: camera) else {
            handle.finish(.failure(PresenceChecker.Error.captureFailed)); return
        }
        guard session.canAddInput(input) else {
            handle.finish(.failure(PresenceChecker.Error.captureFailed)); return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true

        guard session.canAddOutput(output) else {
            handle.finish(.failure(PresenceChecker.Error.captureFailed)); return
        }
        session.addOutput(output)

        let grabber = FrameGrabber()
        grabber.onFirstFrame = { [weak self] pixelBuffer in
            guard let self else { return }
            session.stopRunning()
            self.detectPresence(in: pixelBuffer, handle: handle)
        }

        // Capture on a background queue; callback hops to completion handler.
        // Hoisted to a named local so the timeout closure can nil `onFirstFrame`
        // on the same serial queue that owns it (avoids a cross-queue data race).
        let captureQueue = DispatchQueue(label: "com.attention.capture")
        output.setSampleBufferDelegate(grabber, queue: captureQueue)

        // Expose the live session/grabber/queue so cancel() can tear them down,
        // then bail if cancel already won the race — startRunning() would light
        // the camera indicator for a check whose result is dropped anyway.
        handle.lock.lock()
        handle.session = session
        handle.captureQueue = captureQueue
        handle.grabber = grabber
        let cancelled = handle.cancelled
        handle.lock.unlock()
        guard !cancelled else {
            handle.teardown()
            return
        }

        // Timeout: never hold the camera open indefinitely. Captures only the
        // lightweight handle — after a normal finish/cancel its refs are nil,
        // so this is a no-op instead of keeping the session alive for the
        // timeout's remainder.
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            handle.teardown()
            handle.finish(.failure(PresenceChecker.Error.timeout))
        }

        session.startRunning()
    }

    private func detectPresence(in pixelBuffer: CVPixelBuffer,
                                handle: CheckHandle) {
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
                handle.finish(.success(hasFace || hasBody))
            } catch {
                handle.finish(.failure(PresenceChecker.Error.captureFailed))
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
