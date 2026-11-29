#+build linux, freebsd, openbsd
package xrender

import "core:c"
import "vendor:x11/xlib"

foreign import xrender "system:Xrender"

/* ----  X11/extensions/Xrender.h ------------------------------------------------------*/

/* Standard format specifiers. */
PictStandardFormat :: enum i32 {
	/* 8-bit RGB with Alpha. */
	ARGB32 = 0,
	/* 8-bit RGB. */
	RGB24 = 1,
	/* 8-bit Alpha map. */
	A8 = 2,
	/* 4-bit Alpha map. */
	A4 = 3,
	/* 1-bit Alpha map. */
	A1 = 4,
}

/*
 The direct component of a PictFormat.

 It contains a binary description of the color format used by the Picture.
 * A Zero bit alphaMask is declared to have an opaque alpha everywhere.
 * A Zero bit redMask, greenMask and blueMask is declared to have red, green, blue == 0 everywhere.

 If any of redMask, greenMask or blueMask are zero, all other masks are zero.
 */
XRenderDirectFormat :: struct {
    /* Red component binary displacement. */
    red: i16,
    /* Red component bit mask. */
    red_mask: i16,
    /* Green component binary displacement. */
    green: i16,
    /* Green component bit mask. */
    green_mask: i16,
    /* Blue component binary displacement. */
    blue: i16,
    /* Blue component bit mask. */
    blue_mask: i16,
    /* Alpha component binary displacement. */
    alpha: i16,
    /* Alpha component bit mask. */
    alpha_mask: i16,
}

/*
 A Picture pixel format description.
 It describes the format used by the server to display colors.

 There are two types:
 * Direct: Doesn't have a Colormap and the DirectFormat structure describes the pixel format.
 * Indexed: Has a Colormap and it's DirectFormat structure is filled with zeros.
 */
XRenderPictFormat :: struct {
    /** XID of this structure server instance. */
    id: PictFormat,
    /** Color management type. */
    type: PictType,
    /** Pixel bit depth. */
    depth: i32,
    /** Color component description. */
    direct: XRenderDirectFormat,
    /** XID of the map of indexed colors on the server. */
    colormap: xlib.Colormap,
}

/* XRenderPictFormat template field masks. */
XPictFormatTemplateFlags :: distinct bit_set[XPictFormatTemplateFlag; c.ulong]
XPictFormatTemplateFlag :: enum c.ulong {
	/* Include ID field. */
	PictFormatID = 0,
	/* Include Type field. */
	PictFormatType = 1,
	/* Include Depth field. */
	PictFormatDepth = 2,
	/*<--- XRenderPictFormat->direct fields. */

	/* Include Direct->Red field. */
	PictFormatRed = 3,
	/* Include Direct->RedMask field. */
	PictFormatRedMask = 4,
	/* Include Direct->Green field. */
	PictFormatGreen = 5,
	/* Include Direct->GreenMask field. */
	PictFormatGreenMask = 6,
	/* Include Direct->Blue field. */
	PictFormatBlue = 7,
	/* Include Direct->BlueMask field. */
	PictFormatBlueMask = 8,
	/* Include Direct->Alpha field. */
	PictFormatAlpha = 9,
	/* Include Direct->AlphaMask field. */
	PictFormatAlphaMask = 10,

	/* Include Colormap field. */
	PictFormatColormap = 11,
}

/*
Picture rendering attributes.
*/
XRenderPictureAttributes :: struct {
    /* How to repeat the picture. */
    repeat: i32,

    /* A replacement alpha-map. Must be a pixmap-containing Picture. */
    alpha_map: Picture,
    /* Horizontal displacement of the replacement alpha-map. */
    alpha_x_origin: i32,
    /* Vertical displacement of the replacement alpha-map. */
    alpha_y_origin: i32,

    /* Horizontal displacement of the clip mask. */
    clip_x_origin: i32,
    /* Vertical displacement of the clip mask. */
    clip_y_origin: i32,
    /* A r/w restriction to the drawable. */
    clip_mask: xlib.Pixmap,

    /*
    Whether to receive GraphicsExpose events.
    Marked as: ignored field.
    */
    graphics_exposures: b32,
    /* How to clip pixels on subwindow overlap. */
    subwindow_mode: i32,
    /* Alpha mask generation mode. */
    poly_edge: i32,
    /* Alpha value rasterization mode. */
    poly_mode: i32,
    /*
    Dithering mode.
    Marked asL ignored field.
    */
    dither: xlib.Atom,
    /* Treat alpha channels independently. */
    component_alpha: b32,
}

/*
An alpha-blended color with premultiplied components.
Values are in the range from 0 to 65535 inclusive, scaled down to the right hardware values by the server.
Colors must be premultiplied by alpha by the client in all cases but gradient operations.
*/
XRenderColor :: struct {
    /* Red color channel. */
    red: u16,
    /* Green color channel. */
    green: u16,
    /* Blue color channel. */
    blue: u16,
    /* Alpha color channel. */
    alpha: u16,
}

/*
Glyph positioning and sizing information.
A glyph is positioned by taking the requested position and substracting the center offset.
*/
XGlyphInfo :: struct {
    /* Glyph width. */
    width: u16,
    /* Glyph height. */
    height: u16,

    /* Horizontal Glyph center offset relative to the upper-left corner. */
    x: i16,
    /* Vertical Glyph center offset relative to the upper-left corner. */
    y: i16,

    /* Horizontal margin to the next Glyph. */
    x_off: i16,
    /* Vertical margin to the next Glyph. */
    y_off: i16,
}

/*
Glyph Elements.
Group of glyphs to be rendered.
While selecting the right element type, you should use as a reference the largest identifier in Elt->glyphset.
*/

/* 8-bit Glyph Element. */
XGlyphElt8 :: struct {
    /* Set of available glyphs. */
    glyphset: GlyphSet,

    /* 8-bit glyph id array. */
    chars: [^]u8,
    /* Glyph array size. */
    nchars: i32,

    /* Horizontal offset. */
    x_off: i32,
    /* Vertical offset. */
    y_off: i32,
}

/* 16-bit Glyph Element. */
XGlyphElt16 :: struct {
    /* Set of available glyphs. */
    glyphset: GlyphSet,

    /* 16-bit glyph id array. */
    chars: [^]u16,
    /* Glyph array size. */
    nchars: i32,

    /* Horizontal offset. */
    x_off: i32,
    /* Vertical offset. */
    y_off: i32,
}

/* 32-bit Glyph Element. */
XGlyphElt32 :: struct {
    /* Set of available glyphs. */
    glyphset: GlyphSet,

    /* 32-bit glyph id array. */
    chars: [^]u32,
    /* Glyph array size. */
    nchars: i32,

    /* Horizontal offset. */
    x_off: i32,
    /* Vertical offset. */
    y_off: i32,
}

/* Utility number types. */

/* Floating-point number. */
XDouble :: f64
/* Fixed-point number. */
XFixed :: i32

/* Turn XDouble into XFixed. */
XDoubleToFixed :: #force_inline proc(f: XDouble) -> XFixed {
	return XFixed(f * 65536)
}

/* Turn XFixed into XDouble. */
XFixedToDouble :: #force_inline proc(f: XFixed) -> XDouble {
	return XDouble(f / 65536)
}

/* Point coordinates stored as floats. */
XPointDouble :: struct {
    x, y: XDouble,
}

/* Point coordinates as integers. */
XPointFixed :: struct {
    x, y: XFixed,
}

/* Line described by two points. */
XLineFixed :: struct {
	p1, p2: XPointFixed,
}

/* Triangle described by it's vertices. */
XTriangle :: struct {
    p1, p2, p3: XPointFixed,
}

/* Circle described by it's center point and a radius. */
XCircle :: struct {
    x: XFixed,
    y: XFixed,
    radius: XFixed,
} ;

/*
A trapezoid.
* Deprecated: Use XTrap instead.
*/
XTrapezoid :: struct {
    top, bottom: XFixed,
    left, right: XLineFixed,
}

/* A transform matrix. */
XTransform :: struct {
	raw_matrix: [3][3]XFixed,
}

/* Group filters and filter aliases. */
XFilters :: struct {
    /* Filter names count. */
    nfilter: i32,
    /* Filter names array. */
    filter: [^]cstring,
    /* Aliases array count. */
    nalias: i32,
    /** Array of «Index in .filter of the aliased filter or 0xffff». */
    alias: [^]i16,
}

/* The value of an indexed color. */
XIndexValue :: struct {
    /* Index ID. */
    pixel: c.ulong,
    /* Color components. */
    red, green, blue, alpha: u16,
}

/* A single cursor frame. */
XAnimCursor :: struct {
    /* Existing cursor. */
    cursor: xlib.Cursor,
    /* Animation delay. */
    delay: c.ulong,
}

/* An horizontal line. */
XSpanFix :: struct {
	left, right, y: XFixed,
}

/* A trapezoid defined by two lines. */
XTrap :: struct {
    top, bottom: XSpanFix,
}

/* Linear gradient shape. */
XLinearGradient :: struct {
    p1, p2: XPointFixed,
}

/* Radial gradient shape. */
XRadialGradient :: struct {
     inner, outer: XCircle,
}

/* Conical gradient shape. */
XConicalGradient :: struct {
    center: XPointFixed,
    /* in degrees */
    angle: XFixed,
}

@(default_calling_convention="c", link_prefix="X")
foreign xrender {
	/*
	Ask for the Render extension presence and its base numbers.

	**Inputs**
	- dpy: Connection to the X server
	- event_basep: out-param - first event number for the extension
	- error_basep: out-param - first error number for the extension

	**Outputs**
	- True if Render is present.
	*/
	RenderQueryExtension :: proc(dpy: ^xlib.Display, event_basep: ^i32, error_basep: ^i32) -> b32 ---

	/*
	Ask for the extension version.

	**Inputs**
	- dpy: Connection to the X server
	- major_versionp: out-param - Extension's major version
	- minor_versionp: out-param - Extension's major version

	**Outputs**
	- Status "1" on success.
	*/
	RenderQueryVersion :: proc(dpy: ^xlib.Display, major_versionp: ^i32, minor_versionp: ^i32) -> xlib.Status ---

	/*
	Check for and cache compatible picture formats.

	**Input**
	- dpy: Connection to the X server

	**Output**
	- Status "1" on success.
	*/
	RenderQueryFormats :: proc(dpy: ^xlib.Display) -> xlib.Status ---

	/*
	Ask for the current subpixel order of a screen.

	**Input**
	- dpy: Connection to the X server
	- screen: Target screen number

	**Output**
	- SubPixelUnknown on error, else a subpixel order.
	*/
	RenderQuerySubpixelOrder :: proc(dpy: ^xlib.Display, screen: i32) -> SubPixelOrder ---

	/*
	Change the subpixel order of a screen.

	**Input**
	- dpy: Connection to the X server
	- screen: Target screen number
	- subpixel: Requested subpixel order

	**Output**
	- True if the operation was successful.
	*/
	RenderSetSubpixelOrder :: proc(dpy: ^xlib.Display, screen: i32, subpixel: SubPixelOrder) -> b32 ---

	/*
	Ask for the Picture format for a Visual.

	**Inputs**
	- dpy: Connection to the X server
	- visual: Reference Visual object

	**Outputs**
	- The requested Picture format.
	*/
	RenderFindVisualFormat :: proc(dpy: ^xlib.Display, visual: ^xlib.Visual) -> ^XRenderPictFormat ---

	/*
	Ask for matching Picture formats from a template.

	**Input**
	- dpy: Connection to the X server
	- mask: `templ` fields mask to use
	- templ: Requested Picture format template
	- count: Skip `count` formats

	**Output**
	- nil if no matching format found, else a Picture format.
	*/
	RenderFindFormat :: proc(dpy: ^xlib.Display, mask: XPictFormatTemplateFlags, templ: ^XRenderPictFormat, count: i32) -> ^XRenderPictFormat ---

	/*
	Ask for a predefined standard picture format.
	This is a shorthand to XRenderFindFormat for finding common formats.

	**Inputs**
	- dpy: Connection to the X server
	- format: Desired format specifier

	**Outputs**
	- nil if no matching format found, else a Picture format.
	*/
	RenderFindStandardFormat :: proc(dpy: ^xlib.Display, format: PictStandardFormat) -> ^XRenderPictFormat ---

	/*
	Ask for the indexed colors of a Picture format.

	**Inputs**
	- dpy: Connection to the X server
	- format: Queried picture format
	- num: out-param - Size of the output array

	**Outputs**
	- An array of XIndexValue.
	*/
	RenderQueryPictIndexValues :: proc(dpy: ^xlib.Display, format: ^XRenderPictFormat, num: ^i32) -> ^XIndexValue ---

	/*
	Creates a Picture for a drawable.

	**Inputs**
	- dpy: Connection to the X server
	- drawable: Target Drawable
	- format: Format for the Picture
	- valuemask: `attributes` fields mask to use
	- attributes: Desired attributes for the Picture

	**Outputs**
	- A Picture tied to the drawable.
	*/
	RenderCreatePicture :: proc(
		dpy:        ^xlib.Display,
		drawable:   xlib.Drawable,
        format:     ^XRenderPictFormat,
        valuemask:  XCreatePictFlags,
        attributes: ^XRenderPictureAttributes
		) -> Picture ---

	/*
	Free allocated structures for a Picture.
	A freed Picture shouldn't be used again.

	**Inputs**
	- dpy: Connection to the X server
	- picture: Target Picture
	*/
	RenderFreePicture :: proc(dpy: ^xlib.Display, picture: Picture) ---

	/*
	Change a Picture's attributes structure.

	**Inputs**
	- dpy: Connection to the X server
	- picture: Target Picture
	- valuemask: `attributes` fields mask to use
	- attributes: Desired attributes for the Picture
	*/
	RenderChangePicture :: proc(dpy: ^xlib.Display, picture: Picture, valuemask: c.ulong, attributes: ^XRenderPictureAttributes) ---

	/*
	Change a Picture's clip mask to the specified rectangles.

	**Inputs**
	- dpy: Connection to the X server
	- picture: Target Picture
	- xOrigin: Horizontal mask origin
	- yOrigin: Vertical mask origin
	- rects: Array of rectangles to clip with
	- n: `rects` array size
	*/
	RenderSetPictureClipRectangles :: proc(
		dpy:      ^xlib.Display,
		picture:  Picture,
		x_origin: i32,
        y_origin: i32,
        rects:    [^]xlib.XRectangle,
        n:        i32
		) ---

	/*
	Change a Picture's clip mask to the specified Region.

	**Inputs**
	- dpy: Connection to the X server
	- picture: Target Picture
	- r: Region to clip with
	*/
	RenderSetPictureClipRegion :: proc(dpy: ^xlib.Display, picture: Picture, r: xlib.Region) ---

	/*
	Change a Picture's Transform matrix.

	**Inputs**
	- dpy: Connection to the X server
	- picture: Target Picture
	- transform: Transform matrix to use
	*/
	RenderSetPictureTransform :: proc(dpy: ^xlib.Display, picture: Picture, transform: ^XTransform) ---

	/*
	Combines two Pictures with the specified compositing operation.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- mask: Composition mask
	- dst: Picture to combine into
	- src_x: Horizontal `src` origin offset
	- src_y: Vertical `src` origin offset
	- mask_x: Horizontal `mask` origin offset
	- mask_y: Vertical `mask` origin offset
	- dst_x: Horizontal `dst` origin offset
	- dst_y: Vertical `dst` origin offset
	- width: Maximum composition width
	- height: Maximum composition height
	*/
	RenderComposite :: proc(
		dpy:    ^xlib.Display,
		op:     PictOp,
		src:    Picture,
		mask:   Picture,
        dst:    Picture,
        src_x:  i32,
        src_y:  i32,
        mask_x: i32,
        mask_y: i32,
        dst_x:  i32,
        dst_y:  i32,
        width:  u32,
        height: u32
		) ---

	/*
	Create a Glyph Set.

	**Inputs**
	- dpy: Connection to the X server
	- format: Desired format for the Glyphs Picture

	**Outputs**
	- A GlyphSet.
	*/
	RenderCreateGlyphSet :: proc(dpy: ^xlib.Display, format: ^XRenderPictFormat) -> GlyphSet ---

	/*
	Generate a new reference for an existing Glyph Set.

	**Inputs**
	- dpy: Connection to the X server
	- existing: Target Glyph Set

	**Outputs**
	- A GlyphSet identical to `existing`.
	*/
	 RenderReferenceGlyphSet :: proc(dpy: ^xlib.Display, existing: GlyphSet) -> GlyphSet ---

	/*
	Free allocated structures for a GlyphSet.
	If there's more references to the underlying GlyphSet structures, this will remove only the specified GlyphSet reference.
	A freed GlyphSet shouldn't be used again.

	**Inputs**
	- dpy: Connection to the X server
	- glyphset: Target GlyphSet
	*/
	RenderFreeGlyphSet :: proc(dpy: ^xlib.Display, glyphset: GlyphSet) ---

	/*
	Add new Glyphs to a GlyphSet.

	**Inputs**
	- dpy: Connection to the X server
	- glyphset: Glyph storage destination
	- gids: Array of ids for the new Glyphs
	- glyphs: Array of new Glyphs info
	- nglyphs: Number of Glyphs to add
	- images: Byte array containing the Glyphs graphics
	- nbyte_images: Size of the `images` byte array
	*/
	RenderAddGlyphs :: proc(
		dpy:          ^xlib.Display,
		glyphset:     GlyphSet,
		gids:         [^]Glyph,
        glyphs:       [^]XGlyphInfo,
        nglyphs:      i32,
        images:       [^]u8,
        nbyte_images: i32
		) ---

	/*
	Free allocated Glyphs.

	**Inputs**
	- dpy: Connection to the X server
	- glyphset: GlyphSet storing the Glyphs
	- gids: Identifier array of the Glyphs to dellocate
	- nglyphs: Glyph count
	*/
	RenderFreeGlyphs :: proc(dpy: ^xlib.Display, glyphset: GlyphSet, gids: [^]Glyph, nglyphs: i32) ---

	/*
	Draw a 8-bit character string into a Picture.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- glyphset: Glyph Source
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- xDst: Horizontal `dst` origin offset
	- yDst: Vertical `dst` origin offset
	- string: String to clip to
	- nchar: String length
	*/
	RenderCompositeString8 :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        glyphset:   GlyphSet,
        xSrc:       i32,
        ySrc:       i32,
        xDst:       i32,
        yDst:       i32,
        string:     [^]u8,
        nchar:      i32
		) ---

	/*
	Draw a 16-bit character string into a Picture.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- glyphset: Glyph Source
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- xDst: Horizontal `dst` origin offset
	- yDst: Vertical `dst` origin offset
	- string: String to clip to
	- nchar: String length
	*/
	RenderCompositeString16 :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        glyphset:   GlyphSet,
        xSrc:       i32,
        ySrc:       i32,
        xDst:       i32,
        yDst:       i32,
        string:     [^]u16,
        nchar:      i32
		) ---

	/*
	Draw a 32-bit character string into a Picture.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- glyphset: Glyph Source
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- xDst: Horizontal `dst` origin offset
	- yDst: Vertical `dst` origin offset
	- string: String to clip to
	- nchar: String length
	*/
	RenderCompositeString32 :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        glyphset:   GlyphSet,
        xSrc:       i32,
        ySrc:       i32,
        xDst:       i32,
        yDst:       i32,
        string:     [^]u32,
        nchar:      i32
		) ---

	/*
	Draw several 8-bit Glyph Elements into a Picture.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- xDst: Horizontal `dst` origin offset
	- yDst: Vertical `dst` origin offset
	- elts: Glyph Elements array to clip with
	- nelt: Glyph Elements array size
	*/
	RenderCompositeText8 :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        xSrc:       i32,
        ySrc:       i32,
        xDst:       i32,
        yDst:       i32,
        elts:       [^]XGlyphElt8,
        nelt:       i32
		) ---

	/*
	Draw several 16-bit Glyph Elements into a Picture.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- xDst: Horizontal `dst` origin offset
	- yDst: Vertical `dst` origin offset
	- elts: Glyph Elements array to clip with
	- nelt: Glyph Elements array size
	*/
	RenderCompositeText16 :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        xSrc:       i32,
        ySrc:       i32,
        xDst:       i32,
        yDst:       i32,
        elts:       [^]XGlyphElt16,
        nelt:       i32
		) ---

	/*
	Draw several 32-bit Glyph Elements into a Picture.

	**Input**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- xDst: Horizontal `dst` origin offset
	- yDst: Vertical `dst` origin offset
	- elts: Glyph Elements to clip with
	- nelt: Glyph Elements array size
	*/
	RenderCompositeText32 :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        xSrc:       i32,
        ySrc:       i32,
        xDst:       i32,
        yDst:       i32,
        elts:       [^]XGlyphElt32,
        nelt:       i32
		) ---

	/*
	Fill a Rectangle with the given color.

	**Input**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- dst: Picture to draw into
	- color: Color to fill with
	- x: Horizontal offset
	- y: Vertical offset
	- width: Rectangle width
	- height: Rectangle height
	*/
	RenderFillRectangle :: proc(
		dpy:    ^xlib.Display,
		op:     PictOp,
		dst:    Picture,
        color:  ^XRenderColor,
        x:      i32,
        y:      i32,
        width:  u32,
        height: u32
		) ---

	/*
	Fill a bunch of Rectangle with the given color.

	**Input**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- dst: Picture to draw into
	- color: Color to fill with
	- rectangles: Array of Rectangles to fill
	- n_rects: `rectangles` array size
	*/
	RenderFillRectangles :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		dst:        Picture,
        color:      ^XRenderColor,
        rectangles: [^]xlib.XRectangle,
        n_rects:    i32
		) ---

	/*
	Combine two Pictures using a bunch of Trapezoids as the mask.

	**Input**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- traps: Array of Trapezoids to clip with
	- ntrap: `traps` Array size
	*/
	RenderCompositeTrapezoids :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        xSrc:       i32,
        ySrc:       i32,
        traps:      [^]XTrapezoid,
        ntrap:      i32
		) ---

	/*
	Combine two Pictures using a bunch of Triangles as the mask.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- triangles: Array of Triangles to clip with
	- ntriangle: `triangles` array size
	*/
	RenderCompositeTriangles :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        xSrc:       i32,
        ySrc:       i32,
        triangles: [^]XTriangle,
        ntriangle: i32
		) ---

	/*
	Combine two Pictures using a Triangle Strip as the mask.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- points: Array of Points to create Triangles with
	- npoint: `points` array size
	*/
	RenderCompositeTriStrip :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        xSrc:       i32,
        ySrc:       i32,
        points:     [^]XPointFixed,
        npoint:     i32
		) ---

	/*
	Combine two Pictures using a Triangle Fan as the mask.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- points: Array of Points to create Triangles with
	- npoint: `points` array size
	*/
	RenderCompositeTriFan :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        xSrc:       i32,
        ySrc:       i32,
        points:     [^]XPointFixed,
        npoint:     i32
		) ---

	/*
	Combine two Pictures using a Polygon as the mask.

	**Inputs**
	- dpy: Connection to the X server
	- op: Compositing operation to perform
	- src: Picture to combine with
	- dst: Picture to combine into
	- maskFormat: Picture format of the generated Picture mask
	- xSrc: Horizontal `src` origin offset
	- ySrc: Vertical `src` origin offset
	- xDst: Horizontal `dst` origin offset
	- yDst: Vertical `dst` origin offset
	- fpoints: Array of DoublePoints to create a Polygon with
	- npoints: `points` array size
	- winding: Unused
	*/
	RenderCompositeDoublePoly :: proc(
		dpy:        ^xlib.Display,
		op:         PictOp,
		src:        Picture,
		dst:        Picture,
        maskFormat: ^XRenderPictFormat,
        xSrc:       i32,
        ySrc:       i32,
        xDst:       i32,
        yDst:       i32,
        fpoints:    [^]XPointDouble,
        npoints:    i32,
        winding:    i32
		) ---

	/*
	Parse a color string.

	**Inputs**
	- dpy: Connection to the X server
	- spec: Null-terminated string
	- def: out-param - Parsing result

	**Outputs**
	- Status «1» on success.
	*/
	RenderParseColor :: proc(dpy: ^xlib.Display, spec: cstring, def: ^XRenderColor) -> xlib.Status ---

	/*
	Creates a cursor looking like a Picture.

	**Inputs**
	- dpy Connection to the X server
	- source: Picture defining the cursor look
	- x: Horizontal offset
	- y: Vertical offset

	**Outputs**
	- A Cursor.
	*/
	RenderCreateCursor :: proc(dpy: ^xlib.Display, source: Picture, x: u32, y: u32) -> xlib.Cursor ---

	/*
	Ask for Filters applicable to some Drawable.

	**Inputs**
	@param dpy Connection to the X server.
	@param[in] drawable Target Drawable.

	**Outputs**
	- Available Filters and Aliases.
	*/
	RenderQueryFilters :: proc(dpy: ^xlib.Display, drawable: xlib.Drawable) -> XFilters ---

	/*
	Set the current filter of a Picture.
	On Picture creation, the «Nearest» filter is set by default.

	**Inputs**
	- dpy: Connection to the X server
	- picture: Target
	- filter: Filter name
	- params: Filter parameters array
	- nparams: `params` array size
	*/
	RenderSetPictureFilter :: proc(dpy: ^xlib.Display, picture: Picture, filter: cstring, params: [^]XFixed, nparams: i32) ---

	/*
	Create an animated Cursor from the given Cursor frames.

	**Inputs**
	- dpy: Connection to the X server
	- ncursor: Cursor frames count
	- cursors: Cursor frames array

	**Outputs**
	- An animated Cursor.
	*/
	RenderCreateAnimCursor :: proc(dpy: ^xlib.Display, ncursor: i32, cursors: [^]XAnimCursor) -> xlib.Cursor ---

	/*
	Add the given Trapezoids to a single-channel Picture.

	**Inputs**
	- dpy: Connection to the X server
	- picture: An alpha-only Picture
	- xOff: Horizontal offset
	- yOff: Vertical offset
	- traps: Array of trapezoids
	- ntrap: `traps` array size
	*/
	RenderAddTraps :: proc(dpy: ^xlib.Display, picture: Picture, xOff: i32, yOff: i32, traps: [^]XTrap, ntrap: i32) ---

	/*
	Create a Picture filled with a single Color.

	**Inputs**
	- dpy: Connection to the X server
	- color: Desired filling

	**Outputs**
	- A single Color Picture.
	*/
	RenderCreateSolidFill :: proc(dpy: ^xlib.Display, color: ^XRenderColor) -> Picture ---

	/*
	Create a Picture filled with a Linear Gradient.

	**Inputs**
	- dpy: Connection to the X server
	- gradient: Gradient geometry
	- stops: Stop sections
	- colors: Stop colors
	- nstops: Stops count

	**Outputs**
	- A Picture filled with a Linear Gradient.
	*/
	RenderCreateLinearGradient :: proc(
		dpy:      ^xlib.Display,
		gradient: ^XLinearGradient,
		stops:    [^]XFixed,
		colors:   [^]XRenderColor,
		nstops:   i32
		) -> Picture ---

	/*
	Create a Picture filled with a Radial Gradient.

	**Inputs**
	- dpy: Connection to the X server
	- gradient: Gradient geometry
	- stops: Stop sections
	- colors: Stop colors
	- nstops: Stops count

	@return A Picture filled with a Radial Gradient.
	*/
	RenderCreateRadialGradient :: proc(
		dpy:      ^xlib.Display,
		gradient: ^XRadialGradient,
		stops:    [^]XFixed,
		colors:   [^]XRenderColor,
		nstops:   i32
		) -> Picture ---

	/*
	Create a Picture filled with a Conical Gradient.

	**Inputs**
	- dpy: Connection to the X server
	- gradient: Gradient geometry
	- stops: Stop sections
	- colors: Stop colors
	- nstops: Stops count

	**Outputs**
	- A Picture filled with a Conical Gradient.
	*/
	RenderCreateConicalGradient :: proc(
		dpy:      ^xlib.Display,
        gradient: XConicalGradient,
        stops:    [^]XFixed,
        colors:   [^]XRenderColor,
        nstops:   i32
		) -> Picture ---

}
