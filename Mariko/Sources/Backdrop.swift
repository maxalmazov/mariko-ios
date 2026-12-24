import CoreGraphics
import CoreImage
import Foundation

/// What is behind the picture of a part where it does not fill the frame: beside or above it, and in the places
/// its mask cuts away.
struct Backdrop: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case black, blur, color

        /// Keys of the interface texts.
        var name: String {
            switch self {
            case .black: return "Black background"
            case .blur: return "Blurred background"
            case .color: return "Color background"
            }
        }
    }

    var kind = Kind.black
    /// How much the enlarged picture is blurred, 0...1.
    var strength = 0.5
    /// 0xAARRGGBB; the alpha is not used.
    var color: UInt32 = 0xFFFFFFFF

    init(kind: Kind = .black, strength: Double = 0.5, color: UInt32 = 0xFFFFFFFF) {
        self.kind = kind
        self.strength = strength
        self.color = color
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A kind of a later version is drawn black instead of failing the whole project.
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .black
        strength = min(1, max(0, try c.decodeIfPresent(Double.self, forKey: .strength) ?? 0.5))
        color = try c.decodeIfPresent(UInt32.self, forKey: .color) ?? 0xFFFFFFFF
    }

    /// The picture is made this small before the blur (its shorter side, pixels): the cost does not depend on the
    /// size of the video, and the preview and the export look the same.
    static let shortSide: CGFloat = 96

    /// Radius of the Gaussian blur on the small copy, pixels.
    var radius: Double { Double(Self.shortSide) * (0.02 + 0.1 * min(1, max(0, strength))) }

    /// Size of the small copy for a frame of `canvas`.
    static func smallSize(for canvas: CGSize) -> CGSize {
        let k = shortSide / max(1, min(canvas.width, canvas.height))
        return CGSize(width: max(1, (canvas.width * k).rounded()), height: max(1, (canvas.height * k).rounded()))
    }

    /// The picture leaves a part of the frame empty. Less than a pixel is rounding, not a bar.
    static func isNeeded(for picture: CGSize, in canvas: CGSize, isMasked: Bool) -> Bool {
        isMasked || picture.width < canvas.width - 1 || picture.height < canvas.height - 1
    }

    /// The background for one frame; nil for plain black.
    /// - Parameters:
    ///   - picture: the picture of the part without zoom and mask, its corner at zero.
    ///   - look: color correction and filter of the part.
    func image(from picture: @autoclosure () -> CIImage, canvas: CGSize, look: (CIImage) -> CIImage) -> CIImage? {
        let frame = CGRect(origin: .zero, size: canvas)
        switch kind {
        case .black:
            return nil
        case .color:
            func part(_ shift: UInt32) -> CGFloat { CGFloat((color >> shift) & 0xFF) / 255 }
            return CIImage(color: CIColor(red: part(16), green: part(8), blue: part(0))).cropped(to: frame)
        case .blur:
            let source = picture()
            let small = Self.smallSize(for: canvas)
            let s = max(small.width / max(1, source.extent.width), small.height / max(1, source.extent.height))
            var v = source.transformed(by: CGAffineTransform(scaleX: s, y: s), highQualityDownsample: true)
            v = v.transformed(by: CGAffineTransform(translationX: small.width / 2 - v.extent.midX, y: small.height / 2 - v.extent.midY))
                .cropped(to: CGRect(origin: .zero, size: small))
            v = look(v)
            v = v.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            // The blurred picture goes on past its edges, so enlarging leaves no dark border.
            return v.transformed(by: CGAffineTransform(scaleX: canvas.width / small.width, y: canvas.height / small.height)).cropped(to: frame)
        }
    }
}

extension Project {
    /// The background of a part: its own or the one of the project.
    func backdrop(of clip: Clip) -> Backdrop { clip.backdrop ?? backdrop }
}
