import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Everything about one frame beyond the pose: the eyes, and the app's squash, hop and fades.
public struct FaceFrame: Sendable {
    public var pose: FacePose
    public var eyes: FaceEyes
    /// The whole face scaled about the bottom of the body (boop, voice level).
    public var squash = CGSize(width: 1, height: 1)
    /// Face units up (the happy hop).
    public var hop: Double = 0
    /// Sleeping faces are at 45%.
    public var bodyOpacity: Double = 1
    /// Increase Contrast: a 1 pt outline when the body is too close to the background.
    public var outline: Color?
    /// Morphing from another shape: that shape and how far along (0…1).
    public var morph: (from: FaceShape, progress: Double)?

    public init(pose: FacePose, eyes: FaceEyes) {
        self.pose = pose
        self.eyes = eyes
    }

    /// The eyes a mood shows with this pose: happy and sleeping draw their strokes; the eyelids
    /// close the others smoothly; busy and listening eyes are 2.6 tall.
    public static func eyes(for mood: FaceMood, pose: FacePose) -> FaceEyes {
        switch mood {
        case .happy: return .happy
        case .sleeping: return .sleeping
        default: break
        }
        let height = (mood.isBusy || mood == .listening ? 2.6 : 2.3) * max(0, min(1, pose.lid))
        return height < 0.35 ? .closed : .open(height: height)
    }

    public init(mood: FaceMood, pose: FacePose) {
        self.init(pose: pose, eyes: Self.eyes(for: mood, pose: pose))
        if mood == .sleeping { bodyOpacity = 0.45 }
    }
}

/// Draws a Bot's face in the 40 × 44 face box (`docs/bot-faces.md` §1): a flat body fitted into the
/// box (`FaceBody`), two eyes with a catchlight, and three dots in the body colour. No gradient,
/// gloss, glow or shadow. The body only moves as a whole, so its outline keeps its shape.
public enum FacePainter {
    /// The height a face of `width` points takes (the dots sit under the body).
    public static func height(forWidth width: CGFloat) -> CGFloat { width * 1.1 }

    /// The body outline, in face units: the fitted shape, or a blend while it morphs.
    public static func body(_ shape: FaceShape, morph: (from: FaceShape, progress: Double)? = nil) -> Path {
        if let morph, morph.progress < 1, morph.from != shape {
            let a = FaceBody.of(morph.from).points, b = FaceBody.of(shape).points
            let p = max(0, min(1, morph.progress))
            var path = Path()
            path.addLines(zip(a, b).map { CGPoint(x: $0.x + ($1.x - $0.x) * p, y: $0.y + ($1.y - $0.y) * p) })
            path.closeSubpath()
            return path
        }
        return Path(FaceBody.of(shape).path)
    }

    /// Where the eyes sit (their midpoint) and how far they may look: blended while morphing.
    static func eyeAnchor(_ shape: FaceShape, morph: (from: FaceShape, progress: Double)?) -> (CGPoint, FaceBody.GazeRange) {
        let body = FaceBody.of(shape)
        guard let morph, morph.progress < 1, morph.from != shape else { return (body.eyes, body.gaze) }
        let from = FaceBody.of(morph.from)
        let p = max(0, min(1, morph.progress))
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * p }
        return (
            CGPoint(x: mix(from.eyes.x, body.eyes.x), y: mix(from.eyes.y, body.eyes.y)),
            FaceBody.GazeRange(left: min(from.gaze.left, body.gaze.left), right: min(from.gaze.right, body.gaze.right),
                               up: min(from.gaze.up, body.gaze.up), down: min(from.gaze.down, body.gaze.down))
        )
    }

    /// Draws `look` filling `size` (width = the face's point size, height = width × 1.1).
    public static func draw(_ look: FaceLook, frame: FaceFrame, in context: inout GraphicsContext, size: CGSize) {
        let pointSize = size.width
        let scale = pointSize / 40
        context.scaleBy(x: scale, y: scale)
        let base = FaceBody.of(look.shape).bounds.maxY
        // Hop up; squash and breathe about the bottom of the body; lean about it too.
        if frame.hop != 0 { context.translateBy(x: 0, y: -frame.hop) }
        let breath = frame.pose.breath
        let sx = frame.squash.width * (1 - (breath - 1) * 0.5), sy = frame.squash.height * breath
        if sx != 1 || sy != 1 {
            context.translateBy(x: 20, y: base)
            context.scaleBy(x: sx, y: sy)
            context.translateBy(x: -20, y: -base)
        }
        if frame.pose.lean != 0 {
            context.translateBy(x: 20, y: base)
            context.rotate(by: .degrees(frame.pose.lean))
            context.translateBy(x: -20, y: -base)
        }

        let bodyColor = Color(look.color)
        let body = Self.body(look.shape, morph: frame.morph)
        context.fill(body, with: .color(bodyColor.opacity(frame.bodyOpacity)))
        if let outline = frame.outline {
            context.stroke(body, with: .color(outline), lineWidth: 1 / scale)
        }

        drawEyes(look, frame: frame, in: &context, pointSize: pointSize)

        // Dots: r 1.15 in the body colour; bigger below 24 pt so they still read.
        let (d0, d1, d2) = frame.pose.dots
        let radius = 1.15 * (pointSize < 24 ? 1.4 : 1)
        for (x, opacity) in zip([16.4, 20, 23.6], [d0, d1, d2]) where opacity > 0.001 {
            context.fill(
                Path(ellipseIn: CGRect(x: x - radius, y: 41.2 - radius, width: radius * 2, height: radius * 2)),
                with: .color(bodyColor.opacity(opacity * frame.bodyOpacity))
            )
        }
    }

    static func drawEyes(_ look: FaceLook, frame: FaceFrame, in context: inout GraphicsContext, pointSize: CGFloat) {
        let eye = Color(look.color.eye)
        let (anchor, range) = eyeAnchor(look.shape, morph: frame.morph)
        let gaze = range.clamp(x: frame.pose.gazeX, y: frame.pose.gazeY)
        let y = anchor.y + gaze.y
        let xs = [anchor.x - FaceBody.eyeSpread + gaze.x, anchor.x + FaceBody.eyeSpread + gaze.x]
        let stroke = StrokeStyle(lineWidth: 2, lineCap: .round)
        switch frame.eyes {
        case .open(let height):
            let sparkle = Color(look.color.catchlight)
            let rx = FaceBody.eyeRadius
            for x in xs {
                context.fill(Path(ellipseIn: CGRect(x: x - rx, y: y - height, width: rx * 2, height: height * 2)), with: .color(eye))
                // Catchlights only where they read, and only while the eye is open enough to hold one.
                if pointSize >= 24, height > 1.4 {
                    context.fill(Path(ellipseIn: CGRect(x: x - 0.6 - 0.65, y: y - 0.7 - 0.65, width: 1.3, height: 1.3)), with: .color(sparkle))
                }
            }
        case .closed:
            var path = Path()
            for x in xs {
                path.move(to: CGPoint(x: x - 2.4, y: y))
                path.addLine(to: CGPoint(x: x + 2.4, y: y))
            }
            context.stroke(path, with: .color(eye), style: stroke)
        case .happy:
            var path = Path()
            for x in xs {
                path.move(to: CGPoint(x: x - 2.6, y: y + 1))
                path.addQuadCurve(to: CGPoint(x: x + 2.6, y: y + 1), control: CGPoint(x: x, y: y - 3.4))
            }
            context.stroke(path, with: .color(eye), style: stroke)
        case .sleeping:
            var path = Path()
            for x in xs {
                path.move(to: CGPoint(x: x - 2.4, y: y + 0.6))
                path.addQuadCurve(to: CGPoint(x: x + 2.4, y: y + 0.6), control: CGPoint(x: x, y: y + 2.6))
            }
            context.stroke(path, with: .color(eye.opacity(frame.bodyOpacity < 1 ? 0.9 : 1)), style: stroke)
        }
    }

    /// Draws `look` filling `size` into a Core Graphics context (y-down, matching SwiftUI's canvas).
    /// Safe to run off the main actor for notification avatars, widgets, and Now Playing artwork.
    public static func draw(_ look: FaceLook, frame: FaceFrame, in context: CGContext, size: CGSize) {
        let pointSize = size.width
        let scale = pointSize / 40
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: scale, y: scale)
        let base = FaceBody.of(look.shape).bounds.maxY
        if frame.hop != 0 { context.translateBy(x: 0, y: -frame.hop) }
        let breath = frame.pose.breath
        let sx = frame.squash.width * (1 - (breath - 1) * 0.5), sy = frame.squash.height * breath
        if sx != 1 || sy != 1 {
            context.translateBy(x: 20, y: base)
            context.scaleBy(x: sx, y: sy)
            context.translateBy(x: -20, y: -base)
        }
        if frame.pose.lean != 0 {
            context.translateBy(x: 20, y: base)
            context.rotate(by: frame.pose.lean * .pi / 180)
            context.translateBy(x: -20, y: -base)
        }

        let bodyColor = cgColor(look.color, alpha: frame.bodyOpacity)
        let body = bodyCGPath(look.shape, morph: frame.morph)
        context.setFillColor(bodyColor)
        context.addPath(body)
        context.fillPath()

        drawEyes(look, frame: frame, in: context, pointSize: pointSize)

        let (d0, d1, d2) = frame.pose.dots
        let radius = 1.15 * (pointSize < 24 ? 1.4 : 1)
        for (x, opacity) in zip([16.4, 20.0, 23.6], [d0, d1, d2]) where opacity > 0.001 {
            context.setFillColor(cgColor(look.color, alpha: opacity * frame.bodyOpacity))
            context.fillEllipse(in: CGRect(x: x - radius, y: 41.2 - radius, width: radius * 2, height: radius * 2))
        }
    }

    private static func bodyCGPath(_ shape: FaceShape, morph: (from: FaceShape, progress: Double)?) -> CGPath {
        if let morph, morph.progress < 1, morph.from != shape {
            let a = FaceBody.of(morph.from).points, b = FaceBody.of(shape).points
            let p = max(0, min(1, morph.progress))
            let path = CGMutablePath()
            for (index, (pa, pb)) in zip(a, b).enumerated() {
                let point = CGPoint(x: pa.x + (pb.x - pa.x) * p, y: pa.y + (pb.y - pa.y) * p)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            return path
        }
        return FaceBody.of(shape).path
    }

    private static func drawEyes(_ look: FaceLook, frame: FaceFrame, in context: CGContext, pointSize: CGFloat) {
        let eye = cgColor(look.color.eye)
        let (anchor, range) = eyeAnchor(look.shape, morph: frame.morph)
        let gaze = range.clamp(x: frame.pose.gazeX, y: frame.pose.gazeY)
        let y = anchor.y + gaze.y
        let xs = [anchor.x - FaceBody.eyeSpread + gaze.x, anchor.x + FaceBody.eyeSpread + gaze.x]
        context.setLineWidth(2)
        context.setLineCap(.round)
        switch frame.eyes {
        case .open(let height):
            let sparkle = cgColor(look.color.catchlight)
            let rx = FaceBody.eyeRadius
            for x in xs {
                context.setFillColor(eye)
                context.fillEllipse(in: CGRect(x: x - rx, y: y - height, width: rx * 2, height: height * 2))
                if pointSize >= 24, height > 1.4 {
                    context.setFillColor(sparkle)
                    context.fillEllipse(in: CGRect(x: x - 0.6 - 0.65, y: y - 0.7 - 0.65, width: 1.3, height: 1.3))
                }
            }
        case .closed:
            context.setStrokeColor(eye)
            for x in xs {
                context.move(to: CGPoint(x: x - 2.4, y: y))
                context.addLine(to: CGPoint(x: x + 2.4, y: y))
            }
            context.strokePath()
        case .happy:
            context.setStrokeColor(eye)
            for x in xs {
                context.move(to: CGPoint(x: x - 2.6, y: y + 1))
                context.addQuadCurve(to: CGPoint(x: x + 2.6, y: y + 1), control: CGPoint(x: x, y: y - 3.4))
            }
            context.strokePath()
        case .sleeping:
            let alpha = look.color.eye.alpha * (frame.bodyOpacity < 1 ? 0.9 : 1)
            context.setStrokeColor(CGColor(srgbRed: look.color.eye.red, green: look.color.eye.green, blue: look.color.eye.blue, alpha: alpha))
            for x in xs {
                context.move(to: CGPoint(x: x - 2.4, y: y + 0.6))
                context.addQuadCurve(to: CGPoint(x: x + 2.4, y: y + 0.6), control: CGPoint(x: x, y: y + 2.6))
            }
            context.strokePath()
        }
    }

    private static func cgColor(_ color: FaceColor, alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: alpha)
    }

    private static func cgColor(_ ink: FaceInk) -> CGColor {
        CGColor(srgbRed: ink.red, green: ink.green, blue: ink.blue, alpha: ink.alpha)
    }

    /// Renders a still face off the main actor into a `CGImage` (sRGB, premultiplied alpha).
    /// When `canvasSize` is provided, centers the face inside that canvas (or top-aligns when `topAligned` is true).
    public static func renderStillImage(
        _ look: FaceLook,
        mood: FaceMood = .idle,
        size: CGFloat,
        scale: CGFloat = 1,
        time: Double = 0,
        canvasSize: CGSize? = nil,
        topAligned: Bool = false,
        background: CGColor? = nil
    ) -> CGImage? {
        let faceSize = CGSize(width: size, height: height(forWidth: size))
        let target = canvasSize ?? faceSize
        let pixelWidth = max(1, Int((target.width * scale).rounded()))
        let pixelHeight = max(1, Int((target.height * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.interpolationQuality = .high
        // Flip into y-down coordinates to match SwiftUI's `GraphicsContext`.
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: scale, y: -scale)
        if let background {
            context.setFillColor(background)
            context.fill(CGRect(origin: .zero, size: target))
        }
        let originX = (target.width - faceSize.width) / 2
        let originY = topAligned ? 0 : (target.height - faceSize.height) / 2
        context.translateBy(x: originX, y: originY)
        var pose = FacePose.of(mood, at: time).stilled
        pose.lid = 1
        let frame = FaceFrame(mood: mood, pose: pose)
        draw(look, frame: frame, in: context, size: faceSize)
        return context.makeImage()
    }

    /// Renders a square notification avatar (`size × size` at `scale`, top-aligned like `StillFace`)
    /// as PNG data off the main actor.
    public static func renderAvatarPNG(_ look: FaceLook, mood: FaceMood = .idle, size: CGFloat = 36, scale: CGFloat = 3) -> Data? {
        guard let image = renderStillImage(look, mood: mood, size: size, scale: scale,
                                           canvasSize: CGSize(width: size, height: size), topAligned: true)
        else { return nil }
        return pngData(from: image)
    }

    /// Renders a photo avatar clipped to the Bot's rounded-square mask (`22%` radius) as PNG data off the main actor.
    public static func renderPhotoAvatarPNG(_ photo: CGImage, size: CGFloat = 36, scale: CGFloat = 3) -> Data? {
        let pixels = max(1, Int((size * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: pixels,
                height: pixels,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: CGFloat(pixels), height: CGFloat(pixels))
        let radius = CGFloat(pixels) * 0.22
        let clip = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(clip)
        context.clip()
        // Aspect-fill the square canvas.
        let srcW = CGFloat(photo.width), srcH = CGFloat(photo.height)
        guard srcW > 0, srcH > 0 else { return nil }
        let fillScale = max(rect.width / srcW, rect.height / srcH)
        let drawW = srcW * fillScale, drawH = srcH * fillScale
        let drawRect = CGRect(x: (rect.width - drawW) / 2, y: (rect.height - drawH) / 2, width: drawW, height: drawH)
        context.draw(photo, in: drawRect)
        guard let rendered = context.makeImage() else { return nil }
        return pngData(from: rendered)
    }

    public static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Increase Contrast: the outline a body needs on this background (contrast under 3:1).
    public static func contrastOutline(for color: FaceColor, on background: FaceColor, separator: Color) -> Color? {
        color.contrast(with: background) < 3 ? separator : nil
    }

    /// The surface faces mostly sit on: the window in light mode, a raised card in dark mode.
    public static func background(dark: Bool) -> FaceColor {
        dark ? FaceColor(hex: 0x1C1C1E) : .white
    }

    /// The system separator, for the Increase Contrast outline.
    public static var separator: Color {
        #if os(iOS)
        Color(uiColor: .separator)
        #elseif os(macOS)
        Color(nsColor: .separatorColor)
        #else
        Color.gray.opacity(0.5)
        #endif
    }
}

extension Color {
    /// A face colour, in sRGB.
    public init(_ face: FaceColor) {
        self.init(.sRGB, red: face.red, green: face.green, blue: face.blue)
    }

    public init(_ ink: FaceInk) {
        self.init(.sRGB, red: ink.red, green: ink.green, blue: ink.blue, opacity: ink.alpha)
    }
}

/// A still face (widgets, the Live Activity, notification avatars): one pose, no clock.
public struct StillFace: View {
    public let look: FaceLook
    public let mood: FaceMood
    public var size: CGFloat
    /// Seconds on the face clock: which moment of the mood's motion to show.
    public var time: Double

    public init(look: FaceLook, mood: FaceMood = .idle, size: CGFloat, time: Double = 0) {
        self.look = look
        self.mood = mood
        self.size = size
        self.time = time
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    public var body: some View {
        let outline = contrast == .increased
            ? FacePainter.contrastOutline(for: look.color, on: FacePainter.background(dark: colorScheme == .dark), separator: FacePainter.separator)
            : nil
        Canvas { context, canvasSize in
            // A still frame: eyes open, looking ahead, body at rest.
            var pose = FacePose.of(mood, at: time).stilled
            pose.lid = 1
            var frame = FaceFrame(mood: mood, pose: pose)
            frame.outline = outline
            FacePainter.draw(look, frame: frame, in: &context, size: canvasSize)
        }
        .frame(width: size, height: FacePainter.height(forWidth: size))
        .accessibilityHidden(true)
    }
}
