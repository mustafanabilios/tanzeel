// Reads the words on each picture with Apple's Vision, so a run's log says what every screen shows
// and whether a line was cut off. usage: readscreens <folder>
import AppKit
import Vision

setvbuf(stdout, nil, _IOLBF, 0)
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let codes = ["ar": "ar-SA", "en": "en-US", "es": "es-ES", "pt": "pt-BR", "fr": "fr-FR", "de": "de-DE", "tr": "tr-TR", "id": "id-ID"]
let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
for file in files {
    guard let image = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    let known = (try? request.supportedRecognitionLanguages()) ?? []
    let wanted = codes[String(file.lastPathComponent.prefix(2))] ?? "en-US"
    request.recognitionLanguages = [wanted, "en-US"].filter(known.contains)
    try? VNImageRequestHandler(cgImage: image).perform([request])
    let lines = (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
    print("## \(file.deletingPathExtension().lastPathComponent) (\(lines.count) lines)")
    for line in lines {
        let b = line.boundingBox
        let text = line.topCandidates(1).first?.string ?? ""
        print(String(format: "%3d%% %2d-%2d ", Int((1 - b.maxY) * 100), Int(b.minX * 100), Int(b.maxX * 100)) + text)
    }
}
