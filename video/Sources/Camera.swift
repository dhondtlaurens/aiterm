import Foundation
import simd

/// All choreography uses seconds and the original views' points. Only the
/// projector knows the export resolution. Its reference gate is 1920 x 1080.
let gate = CGRect(x: 0, y: 0, width: 1920, height: 1080)
let screenCentre = CGPoint(x: gate.midX, y: gate.midY)

func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

func mix(_ a: Double, _ b: Double, _ s: Double) -> Double { a + (b - a) * s }
func mix(_ a: CGPoint, _ b: CGPoint, _ s: Double) -> CGPoint {
    point(mix(a.x, b.x, s), mix(a.y, b.y, s))
}
func mix(_ a: CGRect, _ b: CGRect, _ s: Double) -> CGRect {
    box(mix(a.minX, b.minX, s), mix(a.minY, b.minY, s),
        mix(a.width, b.width, s), mix(a.height, b.height, s))
}

func unit(_ t: Double, _ start: Double, _ end: Double) -> Double {
    min(1, max(0, (t - start) / (end - start)))
}
func ease(_ t: Double, _ start: Double, _ end: Double) -> Double {
    let x = unit(t, start, end)
    return x * x * x * (10 + x * (6 * x - 15))
}
func out(_ t: Double, _ start: Double, _ end: Double) -> Double {
    1 - pow(1 - unit(t, start, end), 4)
}
func during(_ t: Double, _ start: Double, _ end: Double, _ fade: Double = 0.2) -> Double {
    ease(t, start, start + fade) * (1 - ease(t, end - fade, end))
}

struct Camera {
    var focus: CGPoint
    var centre: CGPoint
    var width: Double
    var pitch: Double
    var yaw: Double
    var roll: Double
    var iris = 0.0
    var focalScale = 1.0
    var scale: Double { gate.width / width }

    init(_ x: Double = gate.midX, _ y: Double = gate.midY, _ width: Double = gate.width,
         pitch: Double = 0, yaw: Double = 0, roll: Double = 0, at centre: CGPoint = screenCentre) {
        self.focus = point(x, y)
        self.width = width
        self.pitch = pitch
        self.yaw = yaw
        self.roll = roll
        self.centre = centre
    }

    /// Interpolating log framing keeps a macro push even near its end.
    func to(_ next: Camera, _ s: Double) -> Camera {
        if s <= 0 { return self }
        if s >= 1 { return next }
        let p = mix(focus, next.focus, s)
        return Camera(p.x, p.y, exp(mix(log(width), log(next.width), s)),
                      pitch: mix(pitch, next.pitch, s), yaw: mix(yaw, next.yaw, s),
                      roll: mix(roll, next.roll, s), at: mix(centre, next.centre, s))
    }

    /// Keep a glass stack clear of the controls as it settles into a header.
    func to(_ next: Camera, _ s: Double, rise: Double) -> Camera {
        var lens = to(next, s)
        lens.centre = glide(s, centre, next.centre, bend: rise)
        return lens
    }

    /// Direct a shot change around a point of interest, so a word travels
    /// along one continuous path even through a push in and a change of yaw.
    func to(_ next: Camera, _ s: Double, tracking anchor: CGPoint) -> Camera {
        var lens = to(next, s)
        let destination = mix(project(anchor), next.project(anchor), s)
        let from = lens.project(anchor)
        lens.centre.x += destination.x - from.x
        lens.centre.y += destination.y - from.y
        return lens
    }
}

extension Camera {
    /// Re-express this camera in the outgoing view's coordinates. The two
    /// anchors and the type on their baselines then land in the same pixels,
    /// even if the destination window itself is still moving.
    func matching(_ anchor: CGPoint, to destination: CGPoint, by ratio: Double) -> Camera {
        var lens = self
        lens.focus = point(anchor.x + (focus.x - destination.x) / ratio,
                           anchor.y + (focus.y - destination.y) / ratio)
        lens.width = width / ratio
        return lens
    }

    private func view(_ p: CGPoint, depth: Double) -> SIMD3<Double> {
        func rotate(_ a: Double, _ b: Double, _ angle: Double) -> (Double, Double) {
            let r = angle * .pi / 180
            return (a * cos(r) - b * sin(r), a * sin(r) + b * cos(r))
        }
        var x = (p.x - focus.x) * scale, y = (p.y - focus.y) * scale, z = depth * scale
        (y, z) = rotate(y, z, pitch)
        (x, z) = rotate(x, z, yaw)
        (x, y) = rotate(x, y, roll)
        return SIMD3(x, y, z)
    }

    /// The chief ray through the centre of the aperture. Keep this in
    /// step with the shader to land the pointer on its actual control.
    func project(_ p: CGPoint, depth: Double = 0) -> CGPoint {
        let v = view(p, depth: depth)
        return point(centre.x + v.x / (1 - v.z / 3150), centre.y + v.y / (1 - v.z / 3150))
    }

    /// Keep a point in focus as we turn the camera. The two windows
    /// pass at different depths before they land in the same plane.
    func focused(on p: CGPoint, iris: Double, shift: Double = 0) -> Camera {
        var lens = self
        lens.iris = iris
        lens.focalScale = 1 / (1 - (view(p, depth: 0).z + shift) / 3150)
        return lens
    }
}

func glide(_ t: Double, _ from: CGPoint, _ to: CGPoint, bend: Double = 0) -> CGPoint {
    let p = mix(from, to, t)
    return point(p.x, p.y - bend * 4 * t * (1 - t))
}
