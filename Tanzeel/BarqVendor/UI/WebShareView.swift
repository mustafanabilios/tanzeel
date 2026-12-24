import CoreImage.CIFilterBuiltins
import SwiftUI

struct QRCard: View {
    let text: String?
    var size: CGFloat = 230

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color.white)
            if let text, let image = Self.image(for: text) {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(18)
                    .accessibilityLabel(Text("Code to scan"))
            } else {
                ProgressView().tint(.black)
            }
        }
        .frame(width: size, height: size)
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// The fallback for phones and computers without the app: a web page served by this iPhone.
struct WebShareView: View {
    @EnvironmentObject private var flow: Flow
    @ObservedObject var selection: SendSelection
    @ObservedObject private var web = WebShareCenter.shared

    var body: some View {
        VStack(spacing: 18) {
            ScreenHeader(title: Text("Use the browser")) { flow.goHome() }
            ScrollView {
                VStack(spacing: 18) {
                    if web.status == .running, web.address == nil {
                        Hint(symbol: "wifi", text: Text("Put both phones on the same Wi‑Fi first."))
                    } else {
                        QRCard(text: web.url?.absoluteString)
                        (web.clients.isEmpty ? Text("Scan with the other phone") : Text("Connected"))
                            .font(.system(size: 22, weight: .bold))
                            .multilineTextAlignment(.center)
                        if web.clients.isEmpty, let typed = web.typedAddress {
                            VStack(spacing: 6) {
                                Text("Or type this in the browser")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(Theme.muted)
                                Text(verbatim: typed)
                                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                                    .textSelection(.enabled)
                                    .environment(\.layoutDirection, .leftToRight)
                            }
                        }
                    }
                    if web.receiveSpeed > 1000 || web.sendSpeed > 1000 {
                        Pill(text: Format.speed(max(web.receiveSpeed, web.sendSpeed)), symbol: "bolt.fill")
                    }
                    rows
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
            }
        }
        .padding(20)
        .alert(Text("Connect to \(visitor)?"),
               isPresented: Binding(get: { web.pending != nil }, set: { _ in })) {
            Button("Yes") { web.resolvePending(allow: true) }
            Button("No", role: .cancel) { web.resolvePending(allow: false) }
        }
        .onAppear {
            #if DEBUG
            if Demo.isOn { return }
            #endif
            web.start()
            let files = selection.take()
            if !files.isEmpty { web.offer(files) }
        }
    }

    private var visitor: String { web.pending?.label ?? BarqL10n.text("Browser") }

    private var rows: some View {
        VStack(spacing: 14) {
            ForEach(web.uploads.reversed()) { upload in
                row(name: upload.name, size: upload.size, symbol: upload.done ? "checkmark" : "arrow.down",
                    fraction: upload.done || upload.size == 0 ? nil : Double(upload.received) / Double(upload.size))
            }
            ForEach(web.offered) { file in
                row(name: file.name, size: file.size, symbol: "arrow.up", fraction: nil)
            }
        }
    }

    private func row(name: String, size: Int64, symbol: String, fraction: Double?) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17, weight: .bold)).frame(width: 40, height: 40).background(Theme.card, in: Circle())
                Text(name).font(.system(size: 17, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(Format.bytes(size)).font(.subheadline).foregroundStyle(Theme.muted)
            }
            if let fraction { ProgressView(value: min(1, max(0, fraction))) }
        }
    }
}
