import AppKit
import QuartzCore

// Turns a list of `Onboarding.Shape`s into layers, the way the HUD and pins are
// built: plain layers for boxes, text layers for text, shape layers for the marks.
// Nothing animates; the window swaps in a fresh tree when something changes. The
// setup and Settings windows are both painted this way.

@MainActor
extension Onboarding {
    enum Layers {
        /// The setup window's contents for `layout`.
        static func make(_ layout: Layout, scale: CGFloat) -> CALayer {
            make(layout.shapes, size: CGSize(width: Onboarding.width, height: Onboarding.height), scale: scale)
        }

        /// `shapes` in a box of `size` points, origin at the bottom-left as Core
        /// Animation has it.
        static func make(_ shapes: [Shape], size: CGSize, scale: CGFloat) -> CALayer {
            let root = CALayer()
            let height = Int((size.height * scale).rounded())
            root.frame = CGRect(origin: .zero, size: size)
            root.masksToBounds = true

            /// A pixel rectangle (y down) as a frame in points (y up).
            func frame(_ r: IRect) -> CGRect {
                CGRect(x: CGFloat(r.x) / scale, y: CGFloat(height - r.bottom) / scale,
                       width: CGFloat(r.w) / scale, height: CGFloat(r.h) / scale)
            }
            func box(_ r: IRect, radius: CGFloat, _ color: UInt32) -> CALayer {
                let layer = CALayer()
                layer.frame = frame(r)
                layer.backgroundColor = Theme.rgb(hex: color)
                layer.cornerRadius = radius / scale
                return layer
            }

            for shape in shapes {
                switch shape {
                case let .fill(r, color):
                    root.addSublayer(box(r, radius: 0, color))
                case let .round(r, radius, color):
                    root.addSublayer(box(r, radius: min(radius, CGFloat(min(r.w, r.h)) / 2), color))
                case let .text(string, px, weight, x, top, color):
                    root.addSublayer(text(string, px: px, weight: weight, x: x, top: top, color: color, scale: scale, height: height))
                case let .mark(mark, r):
                    if let layer = markLayer(mark, frame: frame(r)) { root.addSublayer(layer) }
                case let .appIcon(r):
                    root.addSublayer(appIcon(frame: frame(r), scale: scale))
                }
            }
            applyScale(scale, to: root)
            return root
        }

        // MARK: Text

        /// One line whose box starts at `top` pixels from the window's top. It is drawn
        /// by `TextPainter` into a bitmap of its own, so it is exactly as wide as the
        /// layout measured it and sits where the layout placed it (a text layer would
        /// space and size the glyphs by its own rules and clip or crowd the layout).
        private static func text(
            _ string: String, px: CGFloat, weight: TextWeight, x: Int, top: Int, color: UInt32, scale: CGFloat, height: Int
        ) -> CALayer {
            let layer = CALayer()
            // Room for the glyphs' overshoot on every side of the measured box.
            let size = IRect(0, 0, TextMetrics.width(string, px: px, weight: weight) + 4, Int((px * 1.4).rounded(.up)))
            guard let context = PixelContext.make(width: size.w, height: size.h) else { return layer }
            TextPainter.draw(string, px: px, x: 0, top: 0, color: color, weight: weight, in: context)
            layer.contents = context.makeImage()
            layer.contentsGravity = .topLeft
            layer.frame = CGRect(
                x: CGFloat(x) / scale, y: CGFloat(height - top - size.h) / scale,
                width: CGFloat(size.w) / scale, height: CGFloat(size.h) / scale)
            return layer
        }

        // MARK: Marks

        /// A tinted disc with a check, an exclamation or dots, all on a 24-point grid.
        private static func markLayer(_ mark: Mark, frame: CGRect) -> CALayer? {
            let color: UInt32
            let line: [[(CGFloat, CGFloat)]]
            let dots: [(x: CGFloat, y: CGFloat, r: CGFloat)]
            switch mark {
            case .done:
                (color, line, dots) = (Colors.green, [[(7.5, 12.5), (10.8, 15.8), (16.8, 8.8)]], [])
            case .problem:
                (color, line, dots) = (Colors.orange, [[(12, 6.8), (12, 13.2)]], [(12, 17, 1.3)])
            case .waiting:
                (color, line, dots) = (Colors.hint, [], [(7.5, 12, 1.4), (12, 12, 1.4), (16.5, 12, 1.4)])
            case .tip:
                return nil
            }
            let side = frame.width
            let k = side / 24
            // The grid has y down; Core Animation's has y up.
            var flip = CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: 0, ty: side)

            let holder = CALayer()
            holder.frame = frame
            let disc = CALayer()
            disc.frame = holder.bounds
            disc.cornerRadius = side / 2
            disc.backgroundColor = Theme.rgb(hex: Ink.blend(Colors.panel, color, alpha: 46))
            holder.addSublayer(disc)

            let stroke = CGMutablePath()
            for points in line {
                guard let first = points.first else { continue }
                stroke.move(to: CGPoint(x: first.0, y: first.1))
                for p in points.dropFirst() { stroke.addLine(to: CGPoint(x: p.0, y: p.1)) }
            }
            let solid = CGMutablePath()
            for d in dots { solid.addEllipse(in: CGRect(x: d.x - d.r, y: d.y - d.r, width: 2 * d.r, height: 2 * d.r)) }

            let glyph = CAShapeLayer()
            glyph.frame = holder.bounds
            glyph.path = stroke.copy(using: &flip)
            glyph.fillColor = nil
            glyph.strokeColor = Theme.rgb(hex: color)
            glyph.lineWidth = 1.8 * k
            glyph.lineCap = .round
            glyph.lineJoin = .round
            holder.addSublayer(glyph)

            let filled = CAShapeLayer()
            filled.frame = holder.bounds
            filled.path = solid.copy(using: &flip)
            filled.fillColor = Theme.rgb(hex: color)
            holder.addSublayer(filled)
            return holder
        }

        // MARK: App icon

        /// The app icon: a white mark on a blue rounded square, on Apple's icon grid
        /// (the body fills 80% of the square).
        private static func appIcon(frame: CGRect, scale: CGFloat) -> CALayer {
            let s = frame.width
            let holder = CALayer()
            holder.frame = frame

            let body = CAGradientLayer()
            body.frame = CGRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
            body.cornerRadius = body.frame.width * 0.225
            body.colors = [Theme.rgb(58, 160, 255), Theme.rgb(10, 95, 214)]
            // Top-left to bottom-right.
            body.startPoint = CGPoint(x: 0, y: 1)
            body.endPoint = CGPoint(x: 1, y: 0)
            holder.addSublayer(body)

            // `MenuBarIcon` draws its mark inset by 3/44 of its square, so the square
            // that gives the icon's mark area (56% of the body) is a little larger.
            let area = s * 0.8 * 0.56
            let square = area * 44 / 38
            let markFrame = CGRect(x: (s - square) / 2, y: (s - square) / 2, width: square, height: square)
            let mark = CALayer()
            mark.frame = markFrame
            mark.backgroundColor = Theme.white
            let mask = CALayer()
            mask.frame = mark.bounds
            mask.contents = markMask(side: Int((square * scale).rounded()))
            mark.mask = mask
            holder.addSublayer(mark)
            return holder
        }

        /// The menu bar mark's coverage, `side` pixels square, upright.
        private static func markMask(side: Int) -> CGImage? {
            guard let context = PixelContext.make(width: side, height: side) else { return nil }
            let graphics = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            MenuBarIcon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
            return context.makeImage()
        }

        private static func applyScale(_ scale: CGFloat, to layer: CALayer) {
            layer.contentsScale = scale
            layer.sublayers?.forEach { applyScale(scale, to: $0) }
            layer.mask.map { applyScale(scale, to: $0) }
        }
    }
}
