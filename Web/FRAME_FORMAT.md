# The frame the engine hands the web renderer

Each tick the engine (Swift, in WebAssembly) writes the resolved view tree as one buffer of
bytes; the renderer (TypeScript) reads it. `FrameEncoder` in `Sources/PaperEngine` writes it,
`Web/player/src/frame.ts` reads it, and both follow this file. Change all three together and
raise `version`.

All numbers are little-endian. `f32` for what is drawn, `f64` for time. A string is
`u32 byteLength` then UTF-8 bytes, not padded. Nothing is aligned: read with a `DataView`.
A number that is not finite is written as 0, and one too large for an `f32` as the largest
`f32` of its sign.

## Interned strings

Strings that stay the same from frame to frame (keys, names, font families, shader sources)
are sent once and referred to by index (`u32`, 0 is always the empty string). Each frame
carries the strings added since the last one, which take the next indices in order. The
empty string is never sent: the first string sent is 1. The renderer must read every frame
the encoder makes, in order. Text a prototype shows is **not** interned (a counter would
grow the table for ever): it is written inline.

The table does not grow for ever either: a prototype that polls adds a `fetched:…` name
with every answer. When the table holds more than 4,096 strings (or 1 MiB of them) and more
than twice what the last frame used, the encoder starts it again: that frame has the
`reset` flag, and the renderer forgets every string but the empty one **before** reading
the frame's new strings, which then take indices from 1. A reset frame sends every string
it uses, as a first frame does; at most one reset is in a frame, and it is at its start.
Nothing else is forgotten: what the renderer keeps by a string's text (a drawing by its
layer's key, a shader by its source) stays.

## Frame

```
u32  magic      0x464E4754 ("TGNF")
u16  version    2
u16  flags      bit 0: the prototype wants another frame
                bit 1: reset: forget the interned strings, then read this frame's
f32  width      the screen's size in points (the root's)
f32  height
u32  newStringCount, then that many strings
u32  layerCount
layer × layerCount, in drawing order, parents before their children (pre-order)
```

## Layer

```
u32  key         interned "<uuid>#<instance>": the same view keeps it from frame to frame
u32  name        interned
u8   kind        0 screen, 1 view, 2 ellipse, 3 text, 4 image, 5 symbol, 6 camera, 7 video,
                 8 textField, 9 component
u8   flags       bit 0 isPage, 1 isEditing, 2 clips, 3 enabled
u16  parts       bit 0 text, 1 image, 2 symbol, 3 video, 4 shader, 5 scene, 6 drawing,
                 7 custom: which optional parts follow, in this order
u32  childCount  direct children; they follow this layer and its parts

f32  x, y        top-left in the parent's coordinates, before scale and rotation (`origin`)
f32  width, height
f32  scale       uniform, about the view's centre
f32  rotation    degrees, clockwise, about the view's centre
f32  opacity     of the view with everything in it
f32  cornerRadius
f32  fill[4]     r g b a, sRGB 0...1, not premultiplied
f32  stroke[4]
f32  strokeWidth
f32  shadow[4]
f32  shadowRadius
f32  shadowOffset[2]
f32  backgroundBlur
```

Parts, each only when its bit is set:

```
text (kinds text and textField)
  string text             inline
  string placeholder      inline (textField; empty otherwise)
  u32  fontFamily         interned; empty is the system font
  f32  fontSize
  f32  fontWeight         100...900
  f32  textColor[4]
  u8   alignment          0 left, 1 center, 2 right
  u8   flags              bit 0 italic, 1 singleLine, 2 width is Auto, 3 height is Auto
                          (`widthMode`/`heightMode` is "Auto": the view was sized to its
                          text, so it is never cut short; width and height are that size)
  f32  padding            a text field's inner padding at each side, as the native renderer
                          resolves it (0...width/2); 0 for kind text

image
  u32  name               interned: an asset's name, or "fetched:…", "ai:…", "capture:…"

symbol
  u32  name               interned, as the document has it ("sf:heart.fill", "lucide:…")
  f32  fontWeight

video
  u32  name               interned asset name
  u8   flags              bit 0 fit (else fill), 1 muted, 2 playing (the playhead moves), 3 loops
  f32  volume
  f32  rate
  f64  time               seconds from the start: the playhead's, else the stored `time`

shader
  u32  source             interned Metal source: the renderer looks its GLSL up by this string
  f64  time
  u16  valueCount
  value × valueCount:  u32 name (interned), then a value; sorted by name. Only inputs
                       stored on the view or driven by a cable: any other has the value
                       its source gives it

scene
  string json             inline: the `SceneUse` as JSON, as the document writes it (a value
                          is {"type","value"}), keys sorted

drawing
  u32  stamp              changes when what was drawn changes
  string json             inline: the draw commands as JSON (below); empty when this layer
                          was in the previous frame with the same `stamp`: keep what it drew

custom
  u32  kind               interned
```

A drawing is the steps as a script's canvas writes them (`DrawCommand.read` in
`Sources/PaperEngine/Drawing.swift` reads the same): an array of arrays, each a name and
its arguments, in the view's own points, origin top-left, y down.

```
["sv"] save   ["rs"] restore   ["tr",x,y] translate   ["sc",x,y] scale   ["ro",radians]
["b"] beginPath   ["m",x,y]   ["l",x,y]   ["q",cx,cy,x,y]   ["c",c1x,c1y,c2x,c2y,x,y]
["a",x,y,r,start,end,ccw(0|1)]   ["r",x,y,w,h]   ["rr",x,y,w,h,radius]   ["e",x,y,rx,ry]
["z"] closePath   ["C"] clip
["F",style…]            fill
["S",style…,line…]      stroke
["fr",x,y,w,h,style…]   ["sr",x,y,w,h,style…,line…]   ["cr",x,y,w,h] clearRect
["t",text,x,y,style…,size,weight,align,baseline]
["i",imageName,x,y,w,h,alpha]

style…  paint, alpha, shadow: [color, blur, offsetX, offsetY] or null
line…   width, cap ("butt"|"round"|"square"), join ("miter"|"round"|"bevel"), [dash…]
paint   a color, or {"kind":"linear","x0","y0","x1","y1","stops":[[at,color]…]}
        or {"kind":"radial","x0","y0","r0","x1","y1","r1","stops":[…]}
color   "#RRGGBBAA"
```

## Value

```
u8 type   0 number, 1 bool, 2 text, 3 color, 4 point, 5 size, 6 other
number  f32
bool    u8 (a pulse is a bool)
text    string
color   f32[4]
point   f32[2]
size    f32[2]
other   string: an array or object as plain JSON (keys sorted; a color "#RRGGBBAA", a
        point {"x","y"}, a size {"width","height"})
```
