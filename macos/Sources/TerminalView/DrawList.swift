import CoreGraphics
import Foundation

/// The kinds of quad the draw path emits. Each one is a rectangle in view
/// points; textured kinds also carry an atlas page and texture coordinates.
public enum DrawKind: UInt8, Sendable {
    case background
    case selection
    case image
    case glyph
    case decoration
    case cursor
}

/// One instanced quad. Coordinates are view points with the origin at the
/// top-left of the view and y increasing down. `TerminalMetrics.cellRect` is
/// y-up, so the planner flips at emission and the shader maps straight to clip
/// space. Texture coordinates are normalised and use the same top-left origin.
public struct DrawInstance: Equatable, Sendable {
    public var kind: DrawKind
    public var origin: SIMD2<Float>
    public var size: SIMD2<Float>
    public var color: SIMD4<Float>
    public var texture: SIMD4<Float>
    public var page: Int32
    public var flags: UInt32

    public static let textured: UInt32 = 1 << 0
    public static let colorGlyph: UInt32 = 1 << 1
    /// The quad is 1:1 with atlas texels at whole device pixels, so the
    /// fragment shader samples it with nearest filtering.
    public static let nearestTexel: UInt32 = 1 << 2

    public init(
        kind: DrawKind,
        origin: SIMD2<Float>,
        size: SIMD2<Float>,
        color: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1),
        texture: SIMD4<Float> = .zero,
        page: Int32 = 0,
        flags: UInt32 = 0
    ) {
        self.kind = kind
        self.origin = origin
        self.size = size
        self.color = color
        self.texture = texture
        self.page = page
        self.flags = flags
    }

    public var isTextured: Bool { flags & DrawInstance.textured != 0 }
}

/// Stable identity of a visible row. The source row is the same index
/// `ResolvedFrame.firstSourceRow` uses, so scrolling moves identities instead
/// of renumbering the window.
public struct DrawRowKey: Hashable, Sendable {
    public var screen: TerminalScreenMode
    public var sourceRow: Int

    public init(screen: TerminalScreenMode, sourceRow: Int) {
        self.screen = screen
        self.sourceRow = sourceRow
    }
}

public struct DrawSelection: Equatable, Sendable {
    public var rect: CGRect
    public var color: RGBAColor

    public init(rect: CGRect, color: RGBAColor) {
        self.rect = rect
        self.color = color
    }
}

public struct DrawImage: Equatable, Sendable {
    /// The engine placement id, so it can be matched to a `PaintedImage`.
    public var id: UInt32?
    public var rect: CGRect
    public var page: Int32
    public var texture: SIMD4<Float>
    public var color: RGBAColor

    public init(
        id: UInt32? = nil,
        rect: CGRect,
        page: Int32,
        texture: SIMD4<Float>,
        color: RGBAColor = RGBAColor(red: 1, green: 1, blue: 1)
    ) {
        self.id = id
        self.rect = rect
        self.page = page
        self.texture = texture
        self.color = color
    }
}

/// One frame of quads in draw order. The first instance is always the
/// viewport background, so a renderer can clear by drawing the list.
public struct DrawList: Equatable, Sendable {
    public var bounds: CGRect
    public var background: DrawInstance
    public var instances: [DrawInstance]
    public var rows: [DrawRowKey]

    public init(
        bounds: CGRect,
        background: DrawInstance,
        instances: [DrawInstance],
        rows: [DrawRowKey]
    ) {
        self.bounds = bounds
        self.background = background
        self.instances = instances
        self.rows = rows
    }

    public var allInstances: [DrawInstance] { [background] + instances }
}

/// GPU instance layout. Keep this in lockstep with the `Instance` struct in
/// the Metal shader; `GPUInstance.size` is checked at start-up.
public struct GPUInstance {
    public var origin: SIMD2<Float>
    public var size: SIMD2<Float>
    public var color: SIMD4<Float>
    public var texture: SIMD4<Float>
    public var page: Int32
    public var flags: UInt32

    public init(_ instance: DrawInstance) {
        self.origin = instance.origin
        self.size = instance.size
        self.color = instance.color
        self.texture = instance.texture
        self.page = instance.page
        self.flags = instance.flags
    }
}

extension RGBAColor {
    var drawColor: SIMD4<Float> {
        SIMD4<Float>(Float(red), Float(green), Float(blue), Float(alpha))
    }
}
