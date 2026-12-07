import CoreImage.CIFilterBuiltins
import SwiftUI

/// My Code: the six-character code in big type and a QR code the iPhone camera opens Musie with.
struct FriendCodeCard: View {
    let code: String?

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let code, let qr = QRCode.image(MusieLink.add(code: code).url.absoluteString) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(6)
                        .background(Color.white)
                        .accessibilityLabel("QR code that adds you as a friend")
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.rowSubtext.opacity(0.12))
                }
            }
            .frame(width: 100, height: 100)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.black.opacity(0.12), lineWidth: 1))

            VStack(alignment: .leading, spacing: 4) {
                Text("YOUR CODE")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(Theme.rowSubtext)
                Text(code.map(FriendCode.display) ?? "···-···")
                    .font(.system(size: 26, weight: .heavy, design: .rounded).monospacedDigit())
                    .tracking(2)
                    .foregroundStyle(Theme.rowText)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .textSelection(.enabled)
                Text("Friends type it in Musie, or scan with the iPhone camera. No account needed.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.rowSubtext)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.08)).frame(height: 0.5) }
        .accessibilityElement(children: .combine)
    }
}

enum QRCode {
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
