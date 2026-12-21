#if canImport(UIKit)
import AVFoundation
import Speech
import SwiftUI
import ValerieCore
import VisionKit

/// Points the camera at a QR code and opens what it says.
struct CodeScanner: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    /// The scanner only counts as available once you've answered the system's camera question.
    @State private var asking = AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined

    var body: some View {
        ZStack(alignment: .bottom) {
            if asking {
                Color.black.ignoresSafeArea().task {
                    _ = await AVCaptureDevice.requestAccess(for: .video)
                    asking = false
                }
            } else if DataScannerViewController.isSupported, DataScannerViewController.isAvailable {
                Scanner { text in
                    dismiss()
                    browser.feel(.done)
                    browser.go(text, newTab: true)
                }
                .ignoresSafeArea()
            } else {
                VStack(spacing: 12) {
                    Text("Valerie can’t use the camera").font(.title3.weight(.semibold))
                    Text("Turn on Camera for Valerie in the Settings app.").font(.subheadline).foregroundStyle(look.dim)
                }
                .foregroundStyle(look.text).frame(maxWidth: .infinity, maxHeight: .infinity).background(Backdrop().ignoresSafeArea())
            }
            WideButton("Cancel") { dismiss() }.frame(maxWidth: 200).glass(Capsule(), look: look).padding(.bottom, 20)
        }
    }

    private struct Scanner: UIViewControllerRepresentable {
        var found: (String) -> Void
        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            var found: ((String) -> Void)?
            func dataScanner(_ s: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
                guard case .barcode(let b)? = added.first, let text = b.payloadStringValue, let found else { return }
                self.found = nil
                s.stopScanning()
                found(text)
            }
        }
        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeUIViewController(context: Context) -> DataScannerViewController {
            let s = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr, .aztec, .dataMatrix])], qualityLevel: .balanced, isHighlightingEnabled: true)
            context.coordinator.found = found
            s.delegate = context.coordinator
            return s
        }
        func updateUIViewController(_ s: DataScannerViewController, context: Context) { try? s.startScanning() }
        static func dismantleUIViewController(_ s: DataScannerViewController, coordinator: Coordinator) { s.stopScanning() }
    }
}

/// Listens, shows the words as they come, and searches when you stop.
struct VoiceSearch: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var listener = Listener()

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Text(verbatim: listener.words.isEmpty ? (listener.problem ?? String(localized: "Listening…")) : listener.words)
                .font(.title2.weight(.semibold)).foregroundStyle(listener.words.isEmpty ? look.dim : look.text).multilineTextAlignment(.center)
            Image(systemName: "waveform").font(.system(size: 44, weight: .medium)).foregroundStyle(look.accentText)
                .symbolEffect(.variableColor.iterative, isActive: listener.listening).accessibilityHidden(true)
            WideButton(listener.words.isEmpty ? "Cancel" : "Search", prominent: !listener.words.isEmpty) { finish() }
        }
        .padding(24).frame(maxWidth: .infinity)
        .background(Backdrop().ignoresSafeArea())
        .presentationDetents([.height(320), .large])
        .task {
            await listener.start()
            browser.feel(listener.listening ? .snap : .failed)
        }
        .onChange(of: listener.finished) { if listener.finished { finish() } }
        .onDisappear { stop() }
    }

    private func stop() {
        guard listener.listening else { return }
        listener.stop()
        browser.feel(.snap)
    }

    private func finish() {
        let words = listener.words
        stop()
        dismiss()
        if !words.isEmpty { browser.go(words, newTab: true) }
    }
}

@Observable private final class Listener {
    private(set) var words = ""
    private(set) var listening = false
    private(set) var finished = false
    private(set) var problem: String?
    @ObservationIgnored private let audio = AVAudioEngine()
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var silence: Task<Void, Never>?

    func start() async {
        guard await Self.allowed(), await AVAudioApplication.requestRecordPermission() else {
            return problem = String(localized: "Turn on Microphone and Speech Recognition for Valerie in the Settings app.")
        }
        guard let speech = SFSpeechRecognizer(), speech.isAvailable else { return problem = String(localized: "Speech recognition isn’t available right now.") }
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        r.requiresOnDeviceRecognition = speech.supportsOnDeviceRecognition
        do {
            try AVAudioSession.sharedInstance().setCategory(.record, mode: .measurement, options: .duckOthers)
            // Without this, a phone plays no haptics while it records.
            try AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
            try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
            Self.tap(audio.inputNode, into: r)
            try audio.start()
        } catch {
            Log.line("voice", "couldn't start listening: \(error)")
            return problem = String(localized: "The microphone is busy.")
        }
        (request, listening) = (r, true)
        task = Self.recognize(speech, r) { [weak self] text, done in
            guard let self, listening else { return }
            if let text { words = text }
            if done { return finished = true }
            silence?.cancel()
            silence = Task {
                try? await Task.sleep(for: .seconds(1.4))
                if !Task.isCancelled { self.finished = true }
            }
        }
    }

    func stop() {
        guard listening else { return }
        listening = false
        silence?.cancel()
        audio.stop()
        audio.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // These callbacks arrive on the audio and speech queues, so they're made outside the main actor.
    nonisolated private static func allowed() async -> Bool {
        await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
    }

    nonisolated private static func tap(_ node: AVAudioInputNode, into r: SFSpeechAudioBufferRecognitionRequest) {
        node.installTap(onBus: 0, bufferSize: 1024, format: node.outputFormat(forBus: 0)) { buffer, _ in r.append(buffer) }
    }

    nonisolated private static func recognize(_ s: SFSpeechRecognizer, _ r: SFSpeechAudioBufferRecognitionRequest, _ heard: @escaping @MainActor (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        s.recognitionTask(with: r) { result, error in
            let text = result?.bestTranscription.formattedString, done = result?.isFinal == true || error != nil
            Task { @MainActor in heard(text, done) }
        }
    }
}
#endif
