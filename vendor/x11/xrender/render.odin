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
	PictOpClear = 0,
	PictOpSrc = 1,
	PictOpDst = 2,
	PictOpOver = 3,
	PictOpOverReverse = 4,
	PictOpIn = 5,
	PictOpInReverse = 6,
	PictOpOut = 7,
	PictOpOutReverse = 8,
	PictOpAtop = 9,
	PictOpAtopReverse = 10,
	PictOpXor = 11,
	PictOpAdd = 12,
	PictOpSaturate = 13,

	/* Operators only available in version 0.2 */

	PictOpDisjointClear = 0x10,
	PictOpDisjointSrc = 0x11,
	PictOpDisjointDst = 0x12,
	PictOpDisjointOver = 0x13,
	PictOpDisjointOverReverse = 0x14,
	PictOpDisjointIn = 0x15,
	PictOpDisjointInReverse = 0x16,
	PictOpDisjointOut = 0x17,
	PictOpDisjointOutReverse = 0x18,
	PictOpDisjointAtop = 0x19,
	PictOpDisjointAtopReverse = 0x1a,
	PictOpDisjointXor = 0x1b,

	PictOpConjointClear = 0x20,
	PictOpConjointSrc = 0x21,
	PictOpConjointDst = 0x22,
	PictOpConjointOver = 0x23,
	PictOpConjointOverReverse = 0x24,
	PictOpConjointIn = 0x25,
	PictOpConjointInReverse = 0x26,
	PictOpConjointOut = 0x27,
	PictOpConjointOutReverse = 0x28,
	PictOpConjointAtop = 0x29,
	PictOpConjointAtopReverse = 0x2a,
	PictOpConjointXor = 0x2b,

	/* Operators only available in version 0.11 */

	PictOpMultiply = 0x30,
	PictOpScreen = 0x31,
	PictOpOverlay = 0x32,
	PictOpDarken = 0x33,
	PictOpLighten = 0x34,
	PictOpColorDodge = 0x35,
	PictOpColorBurn = 0x36,
	PictOpHardLight = 0x37,
	PictOpSoftLight = 0x38,
	PictOpDifference = 0x39,
	PictOpExclusion = 0x3a,
	PictOpHSLHue = 0x3b,
	PictOpHSLSaturation = 0x3c,
	PictOpHSLColor = 0x3d,
	PictOpHSLLuminosity = 0x3e,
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
