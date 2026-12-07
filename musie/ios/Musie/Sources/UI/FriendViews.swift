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

/// Music Profile: your photo, and a preview of how it shows up for friends next to your song.
struct ProfileCard: View {
    let photo: UIImage?
    let name: String?
    let code: String?
    let song: Track?

    private var shownName: String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "You" : trimmed
    }

    /// Stands in for you in the preview, so it uses the same initial and colours friends get.
    private var me: FriendSnapshot {
        FriendSnapshot(id: code ?? "me", name: name, nowPlaying: nil, updatedAt: nil, live: song != nil)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                FriendPhoto(friend: me, photo: photo, size: 84)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 3))
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
                Image(systemName: "camera.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color(red: 0.20, green: 0.45, blue: 0.95)))
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
            }
            .accessibilityLabel(photo == nil ? "No photo yet" : "Your photo")

            VStack(alignment: .leading, spacing: 6) {
                Text("HOW FRIENDS SEE YOU")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(Theme.rowSubtext)
                HStack(spacing: 8) {
                    FriendPhoto(friend: me, photo: photo, size: 30)
                        .overlay(Circle().strokeBorder(song != nil ? Color.green : Color.white.opacity(0.6), lineWidth: 2))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(shownName.uppercased()) · \(song != nil ? "NOW" : "LATELY")")
                            .font(.system(size: 9, weight: .heavy))
                            .tracking(0.5)
                            .foregroundStyle(Color.white.opacity(0.7))
                            .lineLimit(1)
                        Text(song?.title ?? "Your song shows here")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(song?.channel ?? "with your photo")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.75))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(red: 0.11, green: 0.11, blue: 0.12)))
                Text(code.map { "Code \(FriendCode.display($0)) · Photo travels with your code" } ?? "Photo travels with your code")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.rowSubtext)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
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
