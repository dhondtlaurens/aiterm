import SwiftUI
import CoreText
import AiTermCore
import AiTermUI

/// The round vendor avatar used in the sidebar's avatar group and in the agent picker.
struct VendorMark: View {
    let agent: SessionAgent
    let size: CGFloat
    var body: some View {
        let art = VendorArt(agent)
        ZStack {
            Circle().fill(art.disc)
            Group {
                if let logo = art.logo { Icon(logo, size: size * art.fit.scale, tint: art.tint) }
                else { ShellPrompt().frame(width: size * art.fit.scale, height: size * art.fit.scale) }
            }.offset(x: size * art.fit.dx, y: size * art.fit.dy)
        }.frame(width: size, height: size)
    }
}

/// An agent's logo without its disc, on a dark ground: on a pane's stack.
struct VendorLogo: View {
    let agent: SessionAgent
    let size: CGFloat
    var body: some View {
        let art = VendorArt(agent)
        if let logo = art.logo { Icon(logo, size: size, tint: art.bareTint) }
        else { ShellPrompt().frame(width: size, height: size) }
    }
}

extension VendorLogo {
    /// The light an agent's logo gives off in glass, and its size there beside the others'.
    static func glass(_ agent: SessionAgent) -> (glow: Color, scale: CGFloat) {
        let art = VendorArt(agent)
        // A monochrome logo lights its glass in the text's ink, any other in its own colour.
        var ink = art.bareTint ?? art.artworkGlow
        if ink == nil, case .brand(let brand) = art.logo { ink = brand.color }
        return (ink ?? Palette.text, art.glassScale)
    }
}

/// What each agent's mark is drawn from: the one place in the views that tells agents apart.
private struct VendorArt {
    let disc: Color
    /// Nil for iTerm2's prompt, which is drawn rather than a logo.
    let logo: IconSource?
    /// The logo's ink on the disc, and without it; nil keeps the logo's own.
    var tint: Color?
    var bareTint: Color?
    /// The light artwork of many colours gives off in glass, and the logo's size there beside the others'.
    var artworkGlow: Color?
    var glassScale: CGFloat = 1
    var fit = LogoFit.standard

    init(_ agent: SessionAgent) {
        switch agent {
        case .claude:
            disc = Palette.claude.color; logo = .brand(Palette.claude); tint = Palette.markPaper
        case .codex:
            disc = Palette.markPaper; logo = .brand(Palette.openai); bareTint = Palette.text
        case .pi:
            disc = Palette.markInk; logo = .piBadge; tint = Palette.markPaper; bareTint = Palette.text; fit = .pi; glassScale = 0.92
        case .agy:
            disc = Palette.markPaper; logo = .antigravity; fit = .agy; artworkGlow = Palette.antigravity; glassScale = 1.6
        case .shell:
            disc = Palette.markInk; logo = nil; fit = .iterm
        }
    }
}

/// How a logo sits in its disc. The recipe draws a logo in a box `scale` of the disc's diameter,
/// but logos do not carry equal ink in equal boxes: Claude, OpenAI and the tanuki each cover about
/// 18% of the disc at 61%, while PI's solid square covers 30% and Jira's three filled chevrons 23%,
/// and both of those lean off-centre. Each gets the box that brings its ink to the family's 18% and
/// an offset — a fraction of the diameter — that puts its centre of mass on the disc's centre,
/// *unless* a mark's own shape would reach past the disc's edge first: nothing here clips to the
/// circle, so a box scaled past that point paints outside it, on the plain ground behind the disc.
/// Containment always wins over the ink target. Measured on the `marks.png` snapshot; re-measure
/// there before changing one, checking both the ink/centroid and that no glyph pixel lands outside
/// the disc's radius.
struct LogoFit {
    let scale: CGFloat
    var dx: CGFloat = 0
    var dy: CGFloat = 0

    static let standard = LogoFit(scale: 0.61)
    /// The square's mass sits in its left leg.
    static let pi = LogoFit(scale: 0.48, dx: 0.036)
    /// The arch is hollow, so its box is larger than the family's to carry the same ink: about 19%,
    /// beside PI's 20%, centred, its feet inside the disc (measured on `marks.png`).
    static let agy = LogoFit(scale: 0.84)
    /// The chevrons climb to the top right.
    static let jira = LogoFit(scale: 0.55, dx: -0.04, dy: 0.04)
    /// iTerm2's `$▌`: the box is the glyphs' height. About 18 % ink, at the family's target; the
    /// solid cursor pulls the mass 0.015 right, so the pair sits that much left (measured on
    /// `marks.png`, 30 Nov 2026).
    static let iterm = LogoFit(scale: 0.57, dx: -0.015)
}

/// iTerm2's prompt as its icon draws it: Menlo Bold's `$` in `Palette.itermPrompt` and a block
/// cursor in `Palette.itermCursor`, both as tall as the box, the pair centred in it. Measured on
/// iTerm2's 512 px icon: the `$` 180 px tall, the cursor 33 px wide and 36 px to its right.
struct ShellPrompt: View {
    /// The cursor's width and its gap from the `$`, as fractions of the glyphs' height.
    private static let cursorWidth: CGFloat = 0.18
    private static let cursorGap: CGFloat = 0.2

    /// Menlo Bold's `$` outline, in the font's own units, y up from the baseline. Menlo ships with
    /// macOS; should it ever not, the bold user fixed-pitch face stands in. The outline is scaled to
    /// its box, so the size it is read at only sets its precision.
    private static let dollarOutline: CGPath? = {
        let outlineSize: CGFloat = 1000
        var font = CTFontCreateWithName("Menlo-Bold" as CFString, outlineSize, nil)
        if CTFontCopyPostScriptName(font) as String != "Menlo-Bold",
           let fixed = CTFontCreateUIFontForLanguage(.userFixedPitch, outlineSize, nil) {
            font = CTFontCreateCopyWithSymbolicTraits(fixed, outlineSize, nil, .traitBold, .traitBold) ?? fixed
        }
        var character: UniChar = 0x24
        var glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) else { return nil }
        return CTFontCreatePathForGlyph(font, glyph, nil)
    }()

    /// The `$`, its ink as tall as `rect`, and the cursor beside it; the pair centred in `rect`.
    static func layout(in rect: CGRect) -> (dollar: Path, cursor: CGRect)? {
        guard let outline = dollarOutline else { return nil }
        let ink = outline.boundingBoxOfPath
        guard ink.height > 0 else { return nil }
        let height = rect.height, scale = height / ink.height
        let dollarWidth = ink.width * scale
        let left = rect.midX - (dollarWidth + (cursorGap + cursorWidth) * height) / 2
        // Font units are y up: flip, and put the ink's top-left at the pair's top-left.
        let place = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale,
                                      tx: left - ink.minX * scale, ty: rect.minY + ink.maxY * scale)
        let cursor = CGRect(x: left + dollarWidth + cursorGap * height, y: rect.minY, width: cursorWidth * height, height: height)
        return (Path(outline).applying(place), cursor)
    }

    var body: some View {
        Canvas { context, size in
            guard let layout = Self.layout(in: CGRect(origin: .zero, size: size)) else { return }
            context.fill(layout.dollar, with: .color(Palette.itermPrompt))
            context.fill(Path(layout.cursor), with: .color(Palette.itermCursor))
        }
        .accessibilityHidden(true)
    }
}
