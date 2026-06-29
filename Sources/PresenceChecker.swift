import Foundation
import AVFoundation
import Vision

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
    }

    /// Timeout for the whole check (cold start + grab + detect).
    private let timeout: TimeInterval = 4

    func check(completion: @escaping (Result<Bool, Swift.Error>) -> Void) {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.runCapture(completion: completion)
                } else {
                    completion(.failure(PresenceChecker.Error.authorizationDenied))
                }
            }
            return
        default:
            completion(.failure(PresenceChecker.Error.authorizationDenied))
            return
        }
        runCapture(completion: completion)
    }

    private func runCapture(completion: @escaping (Result<Bool, Swift.Error>) -> Void) {
        let session = AVCaptureSession()
        session.sessionPreset = .low

        guard let camera = AVCaptureDevice.default(for: .video) else {
            completion(.failure(PresenceChecker.Error.noCamera)); return
        }
        guard let input = try? AVCaptureDeviceInput(device: camera) else {
            completion(.failure(PresenceChecker.Error.captureFailed)); return
        }
        guard session.canAddInput(input) else {
            completion(.failure(PresenceChecker.Error.captureFailed)); return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true

        guard session.canAddOutput(output) else {
            completion(.failure(PresenceChecker.Error.captureFailed)); return
        }
        session.addOutput(output)

        let grabber = FrameGrabber()
        grabber.onFirstFrame = { [weak self] pixelBuffer in
            guard let self else { return }
            session.stopRunning()
            self.detectFace(in: pixelBuffer, completion: completion)
        }

        // Capture on a background queue; callback hops to completion handler.
        output.setSampleBufferDelegate(grabber, queue: DispatchQueue(label: "com.attention.capture"))

        // Timeout: never hold the camera open indefinitely.
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if session.isRunning {
                session.stopRunning()
                completion(.failure(PresenceChecker.Error.timeout))
            }
        }

        session.startRunning()
    }

    private func detectFace(in pixelBuffer: CVPixelBuffer,
                            completion: @escaping (Result<Bool, Swift.Error>) -> Void) {
        let request = VNDetectFaceRectanglesRequest { request, _ in
            let faces = (request.results as? [VNFaceObservation]) ?? []
            // pixelBuffer drops out of scope here -> discarded.
            completion(.success(!faces.isEmpty))
        }
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try handler.perform([request])
            } catch {
                completion(.failure(PresenceChecker.Error.captureFailed))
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
    }
}
