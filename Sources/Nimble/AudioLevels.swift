import AVFoundation
import SwiftUI

// MARK: - Tonpegel als kleine Welle

/// Die letzten Pegel (0 … 1, Spitze) von Mikrofon und Systemton – eigenes Objekt, damit die
/// häufigen Updates nicht die ganze Leiste neu vermessen lassen
@MainActor
final class AudioLevels: ObservableObject {
    static let count = 18
    @Published private(set) var mic = [Float](repeating: 0, count: count)
    @Published private(set) var system = [Float](repeating: 0, count: count)

    func push(mic m: Float, system s: Float) {
        mic = Array(mic.dropFirst()) + [m]
        system = Array(system.dropFirst()) + [s]
    }

    func reset() {
        mic = [Float](repeating: 0, count: Self.count)
        system = mic
    }
}

/// Balken wie eine Tonwelle: Höhe nach Lautstärke (in dB, damit Sprache gut sichtbar ist), neuester rechts
struct LevelWave: View {
    let values: [Float]
    var active = true

    /// −50 dB … 0 dB → 0 … 1
    static func height(_ v: Float) -> CGFloat {
        guard v > 0 else { return 0 }
        return CGFloat(min(1, max(0, (20 * log10(v) + 50) / 50)))
    }

    var body: some View {
        Canvas { ctx, size in
            let n = values.count
            guard n > 0 else { return }
            let step = size.width / CGFloat(n)
            let w = max(1.5, step * 0.62)
            for (i, v) in values.enumerated() {
                let h = max(2, size.height * Self.height(v))
                let r = CGRect(x: CGFloat(i) * step + (step - w) / 2, y: (size.height - h) / 2, width: w, height: h)
                let color: Color = !active ? .gray : (v > 0.95 ? .red : .green)
                ctx.fill(Path(roundedRect: r, cornerRadius: w / 2), with: .color(color.opacity(active ? 1 : 0.6)))
            }
        }
        .frame(width: 40, height: 16)
        .accessibilityHidden(true)
    }
}

/// Höchster Ausschlag eines Ton-Stücks (32-Bit-Float), 0 … 1
enum AudioPeak {
    static func of(_ sample: CMSampleBuffer) -> Float {
        guard let format = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32 else { return 0 }
        var peak: Float = 0
        try? sample.withAudioBufferList { list, _ in
            for buffer in list {
                guard let data = buffer.mData else { continue }
                let n = Int(buffer.mDataByteSize) / 4
                let values = data.bindMemory(to: Float.self, capacity: n)
                var i = 0
                while i < n {
                    peak = max(peak, abs(values[i]))
                    i += 4
                }
            }
        }
        return min(peak, 1)
    }
}

// MARK: - Mikrofon vor der Aufnahme mithören

/// Hört das gewählte Mikrofon während der Auswahl mit, damit man sieht, ob Ton ankommt.
/// Es wird nichts gespeichert; vor dem Start der Aufnahme wird es wieder freigegeben.
final class MicMonitor: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "de.florian.nimble.micmonitor")
    private let lock = NSLock()
    private var peak: Float = 0
    private(set) var running = false

    enum Access { case granted, denied, asking }

    /// Mikrofon-Freigabe: erteilt, verweigert oder noch nie gefragt (dann wird gefragt)
    static func access(_ then: @escaping @MainActor (Bool) -> Void) -> Access {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { MainActor.assumeIsolated { then(ok) } }
            }
            return .asking
        default: return .denied
        }
    }

    /// Startet das Mithören (nil = Standard-Mikrofon). false, wenn kein solches Mikrofon da ist.
    @discardableResult
    func start(deviceID: String?) -> Bool {
        stop()
        guard let device = deviceID.flatMap({ AVCaptureDevice(uniqueID: $0) }) ?? AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
                                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false]
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            return false
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        running = true
        queue.async { [session] in session.startRunning() }
        return true
    }

    func stop() {
        guard running else { return }
        running = false
        // synchron, damit das Mikrofon frei ist, bevor die Aufnahme es öffnet
        queue.sync { session.stopRunning() }
        lock.withLock { peak = 0 }
    }

    /// Höchster Pegel seit dem letzten Abholen
    func take() -> Float {
        lock.withLock {
            let p = peak
            peak = 0
            return p
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let p = AudioPeak.of(sampleBuffer)
        lock.withLock { peak = max(peak, p) }
    }
}
