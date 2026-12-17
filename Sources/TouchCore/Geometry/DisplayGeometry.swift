import Foundation

/// A 2-D affine transform on normalized panel coordinates: (u, v) = (a·x + b·y + tx, c·x + d·y + ty).
public struct Affine2D: Codable, Sendable, Equatable {
    public var a, b, c, d, tx, ty: Double
    public static let identity = Affine2D(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }
    @inline(__always) public func apply(_ x: Double, _ y: Double) -> (Double, Double) {
        (a * x + b * y + tx, c * x + d * y + ty)
    }
    public var isIdentity: Bool { self == .identity }
}

/// Maps normalized digitizer coordinates to global display points (CG space:
/// origin top-left of the main display, y down, negative for displays left of / above it).
public struct DisplayGeometry: Sendable, Equatable {
    public var originX: Double
    public var originY: Double
    public var width: Double
    public var height: Double
    /// Display rotation in degrees (0, 90, 180, 270) as reported by CGDisplayRotation.
    public var rotation: Int
    public var calibration: Affine2D

    public init(originX: Double, originY: Double, width: Double, height: Double, rotation: Int = 0, calibration: Affine2D = .identity) {
        self.originX = originX; self.originY = originY; self.width = width; self.height = height
        self.rotation = ((rotation % 360) + 360) % 360
        self.calibration = calibration
    }

    /// Panel-native normalized (u, v) → screen-normalized (x, y), for a panel physically
    /// rotated together with the display setting.
    @inline(__always) public static func rotate(_ u: Double, _ v: Double, by rotation: Int) -> (Double, Double) {
        switch rotation {
        case 90: return (1 - v, u)
        case 180: return (1 - u, 1 - v)
        case 270: return (v, 1 - u)
        default: return (u, v)
        }
    }

    /// Inverse of `rotate`: screen-normalized → panel-native normalized.
    public static func unrotate(_ x: Double, _ y: Double, by rotation: Int) -> (Double, Double) {
        switch rotation {
        case 90: return (y, 1 - x)
        case 180: return (1 - x, 1 - y)
        case 270: return (1 - y, x)
        default: return (x, y)
        }
    }

    @inline(__always) public func map(nx: Double, ny: Double) -> (x: Double, y: Double) {
        var (u, v) = calibration.apply(nx, ny)
        u = min(max(u, 0), 1)
        v = min(max(v, 0), 1)
        let (sx, sy) = Self.rotate(u, v, by: rotation)
        // Keep the last point inside the display (bounds are half-open).
        let x = originX + min(sx * width, width - 0.5)
        let y = originY + min(sy * height, height - 0.5)
        return (x, y)
    }

    /// Fills global x/y for every point in the frame.
    @inline(__always) public func map(_ frame: TouchFrame) {
        let pts = frame.points
        for i in 0..<pts.count {
            let (x, y) = map(nx: pts[i].nx, ny: pts[i].ny)
            pts[i].x = x
            pts[i].y = y
        }
    }
}

/// Solves the least-squares affine transform that maps measured raw points to targets.
public enum CalibrationSolver {
    /// `raw` and `target` are normalized panel-native points; needs ≥ 3 non-collinear pairs.
    public static func solve(raw: [(Double, Double)], target: [(Double, Double)]) -> Affine2D? {
        guard raw.count == target.count, raw.count >= 3 else { return nil }
        // Normal equations for [x y 1]·[a b tx]ᵀ = u (and likewise for v).
        var m = [[Double]](repeating: [0, 0, 0], count: 3)
        var ru = [0.0, 0.0, 0.0], rv = [0.0, 0.0, 0.0]
        for (p, t) in zip(raw, target) {
            let row = [p.0, p.1, 1.0]
            for i in 0..<3 {
                for j in 0..<3 { m[i][j] += row[i] * row[j] }
                ru[i] += row[i] * t.0
                rv[i] += row[i] * t.1
            }
        }
        guard let su = solve3(m, ru), let sv = solve3(m, rv) else { return nil }
        let result = Affine2D(a: su[0], b: su[1], c: sv[0], d: sv[1], tx: su[2], ty: sv[2])
        // Reject absurd solutions (user tapped the wrong crosshair).
        let det = result.a * result.d - result.b * result.c
        guard det.isFinite, det > 0.25, det < 4 else { return nil }
        return result
    }

    static func solve3(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        var m = a
        var r = b
        for col in 0..<3 {
            var pivot = col
            for row in col..<3 where abs(m[row][col]) > abs(m[pivot][col]) { pivot = row }
            guard abs(m[pivot][col]) > 1e-12 else { return nil }
            m.swapAt(col, pivot); r.swapAt(col, pivot)
            for row in 0..<3 where row != col {
                let f = m[row][col] / m[col][col]
                for k in col..<3 { m[row][k] -= f * m[col][k] }
                r[row] -= f * r[col]
            }
        }
        return (0..<3).map { r[$0] / m[$0][$0] }
    }
}
