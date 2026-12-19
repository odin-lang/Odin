#+build linux, freebsd, openbsd
package xrender

import "core:c"
import "vendor:x11/xlib"

/* ----  X11/extensions/render.h ------------------------------------------------------*/

Glyph      :: xlib.XID
GlyphSet   :: xlib.XID
Picture    :: xlib.XID
PictFormat :: xlib.XID

RENDER_NAME :: "RENDER"
RENDER_MAJOR :: 0
RENDER_MINOR :: 11

X_RenderQueryVersion :: 0
X_RenderQueryPictFormats :: 1
X_RenderQueryPictIndexValues :: 2	/* 0.7 */
X_RenderQueryDithers :: 3
X_RenderCreatePicture :: 4
X_RenderChangePicture :: 5
X_RenderSetPictureClipRectangles :: 6
X_RenderFreePicture :: 7
X_RenderComposite :: 8
X_RenderScale :: 9
X_RenderTrapezoids :: 10
X_RenderTriangles :: 11
X_RenderTriStrip :: 12
X_RenderTriFan :: 13
X_RenderColorTrapezoids :: 14
X_RenderColorTriangles :: 15
// X_RenderTransform :: 16
X_RenderCreateGlyphSet :: 17
X_RenderReferenceGlyphSet :: 18
X_RenderFreeGlyphSet :: 19
X_RenderAddGlyphs :: 20
X_RenderAddGlyphsFromPicture :: 21
X_RenderFreeGlyphs :: 22
X_RenderCompositeGlyphs8 :: 23
X_RenderCompositeGlyphs16 :: 24
X_RenderCompositeGlyphs32 :: 25
X_RenderFillRectangles :: 26
/* 0.5 */
X_RenderCreateCursor :: 27
/* 0.6 */
X_RenderSetPictureTransform :: 28
X_RenderQueryFilters :: 29
X_RenderSetPictureFilter :: 30
/* 0.8 */
X_RenderCreateAnimCursor :: 31
/* 0.9 */
X_RenderAddTraps :: 32
/* 0.10 */
X_RenderCreateSolidFill :: 33
X_RenderCreateLinearGradient :: 34
X_RenderCreateRadialGradient :: 35
X_RenderCreateConicalGradient :: 36

BadPictFormat :: 0
BadPicture :: 1
BadPictOp :: 2
BadGlyphSet :: 3
BadGlyph :: 4

PictType :: enum i32 {
	Indexed = 0,
	Direct = 1,
}

PictOp :: enum i32 {
	Clear = 0,
	Src = 1,
	Dst = 2,
	Over = 3,
	OverReverse = 4,
	In = 5,
	InReverse = 6,
	Out = 7,
	OutReverse = 8,
	Atop = 9,
	AtopReverse = 10,
	Xor = 11,
	Add = 12,
	Saturate = 13,

	/* Operators only available in version 0.2 */

	DisjointClear = 0x10,
	DisjointSrc = 0x11,
	DisjointDst = 0x12,
	DisjointOver = 0x13,
	DisjointOverReverse = 0x14,
	DisjointIn = 0x15,
	DisjointInReverse = 0x16,
	DisjointOut = 0x17,
	DisjointOutReverse = 0x18,
	DisjointAtop = 0x19,
	DisjointAtopReverse = 0x1a,
	DisjointXor = 0x1b,

	ConjointClear = 0x20,
	ConjointSrc = 0x21,
	ConjointDst = 0x22,
	ConjointOver = 0x23,
	ConjointOverReverse = 0x24,
	ConjointIn = 0x25,
	ConjointInReverse = 0x26,
	ConjointOut = 0x27,
	ConjointOutReverse = 0x28,
	ConjointAtop = 0x29,
	ConjointAtopReverse = 0x2a,
	ConjointXor = 0x2b,

	/* Operators only available in version 0.11 */

	Multiply = 0x30,
	Screen = 0x31,
	Overlay = 0x32,
	Darken = 0x33,
	Lighten = 0x34,
	ColorDodge = 0x35,
	ColorBurn = 0x36,
	HardLight = 0x37,
	SoftLight = 0x38,
	Difference = 0x39,
	Exclusion = 0x3a,
	HSLHue = 0x3b,
	HSLSaturation = 0x3c,
	HSLColor = 0x3d,
	HSLLuminosity = 0x3e,
}

PolyEdgeSharp  :: 0
PolyEdgeSmooth :: 1

PolyModePrecise   :: 0
PolyModeImprecise :: 1

XCreatePictFlags :: distinct bit_set[XCreatePictFlag; c.ulong]
XCreatePictFlag :: enum c.ulong {
	CPRepeat           = 0,
	CPAlphaMap         = 1,
	CPAlphaXOrigin     = 2,
	CPAlphaYOrigin     = 3,
	CPClipXOrigin      = 4,
	CPClipYOrigin      = 5,
	CPClipMask         = 6,
	CPGraphicsExposure = 7,
	CPSubwindowMode    = 8,
	CPPolyEdge         = 9,
	CPPolyMode         = 10,
	CPDither           = 11,
	CPComponentAlpha   = 12,
}

/* Filters included in 0.6 */
FilterNearest     :: "nearest"
FilterBilinear    :: "bilinear"
/* Filters included in 0.10 */
FilterConvolution :: "convolution"

FilterFast :: "fast"
FilterGood :: "good"
FilterBest :: "best"

FilterAliasNone :: -1

/* Subpixel orders included in 0.6 */
SubPixelOrder :: enum i32 {
	Unknown = 0,
	HorizontalRGB = 1,
	HorizontalBGR = 2,
	VerticalRGB = 3,
	VerticalBGR = 4,
	None = 5,
}

/* Extended repeat attributes included in 0.10 */
RepeatNone :: 0
RepeatNormal :: 1
RepeatPad :: 2
RepeatReflect :: 3
