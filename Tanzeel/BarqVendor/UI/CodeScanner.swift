import AVFoundation
import SwiftUI

/// Camera view that reports the first QR code it reads.
struct CodeScanner: UIViewRepresentable {
    let onCode: (String) -> Void

    func makeUIView(context: Context) -> ScannerView {
        let view = ScannerView()
        view.onCode = onCode
        view.start()
        return view
    }

    func updateUIView(_ view: ScannerView, context: Context) { view.onCode = onCode }

    static func dismantleUIView(_ view: ScannerView, coordinator: ()) { view.stop() }

    final class ScannerView: UIView, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "barq.camera")
        private var last: (text: String, at: Date)?

        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        override func layoutSubviews() {
            super.layoutSubviews()
            BarqHost.turnCamera(self)
        }

        func start() {
            backgroundColor = .black
            guard let layer = layer as? AVCaptureVideoPreviewLayer else { return }
            layer.session = session
            layer.videoGravity = .resizeAspectFill
            queue.async { [self] in
                guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                      let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
                session.beginConfiguration()
                session.addInput(input)
                let output = AVCaptureMetadataOutput()
                if session.canAddOutput(output) {
                    session.addOutput(output)
                    output.setMetadataObjectsDelegate(self, queue: .main)
                    if output.availableMetadataObjectTypes.contains(.qr) { output.metadataObjectTypes = [.qr] }
                }
                session.commitConfiguration()
                session.startRunning()
            }
        }

        func stop() {
            queue.async { [session] in if session.isRunning { session.stopRunning() } }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let code = objects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            // Don't report the same code many times a second.
            if let last, last.text == code, Date().timeIntervalSince(last.at) < 2 { return }
            last = (code, Date())
            onCode?(code)
        }
    }
}
