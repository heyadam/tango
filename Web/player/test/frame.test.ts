import assert from "node:assert/strict";
import { test } from "node:test";
import { FrameDecoder, FrameFormatError, Kind, walk } from "../src/frame.ts";
import { withoutNewStrings } from "../src/replay.ts";
import { TestFrameEncoder } from "../src/testing/encode.ts";

const close = (a: number, b: number): boolean => Math.abs(a - b) < 1e-5;

test("a frame round-trips through the encoder and decoder", () => {
  const encoder = new TestFrameEncoder();
  const bytes = encoder.encode(
    [
      {
        key: "screen#0",
        kind: Kind.screen,
        name: "Screen",
        width: 402,
        height: 874,
        fill: [1, 1, 1, 1],
        clips: true,
        children: [
          { key: "a#0", kind: Kind.view, name: "Card", x: 16, y: 20, width: 100, height: 50, cornerRadius: 12, opacity: 0.5, rotation: 15, scale: 1.25, shadow: [0, 0, 0, 0.3], shadowRadius: 8, shadowOffset: [0, 4], strokeWidth: 1, stroke: [0, 0, 1, 1], backgroundBlur: 20 },
          { key: "t#0", kind: Kind.text, name: "Title", text: { text: "Héllo ✨", fontFamily: "SF Pro Rounded", fontSize: 20, fontWeight: 600, alignment: 1, italic: true, singleLine: true, autoWidth: true } },
          { key: "f#0", kind: Kind.textField, isEditing: true, text: { text: "", placeholder: "Name", padding: 9 } },
          { key: "i#0", kind: Kind.image, image: "photo.jpg", children: [{ key: "s#0", kind: Kind.symbol, symbol: { name: "heart.fill", fontWeight: 700 } }] },
          { key: "v#0", kind: Kind.video, video: { name: "clip.mov", fit: true, muted: true, playing: true, loops: true, volume: 0.5, rate: 2, time: 1.25 } },
          {
            key: "g#0",
            kind: Kind.view,
            shader: { source: "float4 shader(Frame f, Inputs in) { return 1; }", time: 3.5, values: [
              { name: "radius", value: { type: "number", value: 22 } },
              { name: "on", value: { type: "bool", value: true } },
              { name: "label", value: { type: "text", value: "hi" } },
              { name: "tint", value: { type: "color", value: [1, 0.5, 0.25, 0.75] } },
              { name: "touch", value: { type: "point", value: [3, 4] } },
              { name: "box", value: { type: "size", value: [5, 6] } },
              { name: "extra", value: { type: "other", value: "{\"a\":1}" } },
            ] },
            scene: "{\"objects\":[]}",
            drawing: { stamp: 7, json: "[[\"b\"]]" },
            custom: "com.example.view",
          },
        ],
      },
    ],
    { wantsAnotherFrame: true },
  );
  const frame = new FrameDecoder().decode(bytes);
  assert.equal(frame.wantsAnotherFrame, true);
  assert.equal(frame.width, 402);
  assert.equal(frame.height, 874);
  assert.equal(frame.layerCount, 8);
  const [screen] = frame.roots;
  assert.ok(screen);
  assert.equal(screen.kind, Kind.screen);
  assert.equal(screen.clips, true);
  assert.equal(screen.children.length, 6);
  const card = screen.children[0]!;
  assert.equal(card.name, "Card");
  assert.ok(close(card.opacity, 0.5) && close(card.rotation, 15) && close(card.scale, 1.25));
  assert.deepEqual(card.shadowOffset, [0, 4]);
  assert.ok(close(card.shadow[3], 0.3));
  assert.equal(card.backgroundBlur, 20);
  const title = screen.children[1]!.text!;
  assert.equal(title.text, "Héllo ✨");
  assert.equal(title.fontFamily, "SF Pro Rounded");
  assert.equal(title.alignment, 1);
  assert.equal(title.italic && title.singleLine && title.autoWidth && !title.autoHeight, true);
  const field = screen.children[2]!;
  assert.equal(field.isEditing, true);
  assert.equal(field.text!.placeholder, "Name");
  assert.equal(field.text!.padding, 9);
  assert.equal(title.padding, 0);
  const image = screen.children[3]!;
  assert.equal(image.image, "photo.jpg");
  assert.equal(image.children[0]!.symbol!.name, "heart.fill");
  const video = screen.children[4]!.video!;
  assert.deepEqual([video.name, video.fit, video.muted, video.playing, video.loops, video.rate, video.time], ["clip.mov", true, true, true, true, 2, 1.25]);
  const shaded = screen.children[5]!;
  assert.equal(shaded.shader!.time, 3.5);
  assert.deepEqual(shaded.shader!.values.map((v) => v.value.type), ["number", "bool", "text", "color", "point", "size", "other"]);
  assert.equal(shaded.scene, "{\"objects\":[]}");
  assert.equal(shaded.drawing!.json, "[[\"b\"]]");
  assert.equal(shaded.custom, "com.example.view");
  assert.equal([...walk(frame.roots)].length, 8);
});

test("interned strings carry over from frame to frame, and an unchanged drawing is filled in", () => {
  const encoder = new TestFrameEncoder();
  const decoder = new FrameDecoder();
  const layer = (json: string) => [{ key: "screen#0", kind: Kind.screen, name: "Screen", width: 10, height: 10, children: [{ key: "d#0", kind: Kind.view, name: "Drawn", drawing: { stamp: 3, json } }] }];
  const first = encoder.encode(layer("[[\"b\"],[\"F\",\"#ff0000\",1]]"));
  const second = encoder.encode(layer(""));
  decoder.decode(first);
  const internedAfterFirst = decoder.internedCount;
  const frame = decoder.decode(second);
  // The second frame added no strings: every name and key was sent already.
  assert.equal(decoder.internedCount, internedAfterFirst);
  assert.equal(frame.roots[0]!.children[0]!.name, "Drawn");
  assert.equal(frame.roots[0]!.children[0]!.drawing!.json, "[[\"b\"],[\"F\",\"#ff0000\",1]]");
});

test("a frame read twice adds its strings once when its new strings are taken out", () => {
  const encoder = new TestFrameEncoder();
  const decoder = new FrameDecoder();
  const bytes = encoder.encode([{ key: "screen#0", kind: Kind.screen, name: "Screen", width: 4, height: 4 }]);
  decoder.decode(bytes);
  const count = decoder.internedCount;
  const again = decoder.decode(withoutNewStrings(bytes));
  assert.equal(decoder.internedCount, count);
  assert.equal(again.roots[0]!.name, "Screen");
});

test("bytes after the last layer are ignored; a short or foreign buffer fails clearly", () => {
  const encoder = new TestFrameEncoder();
  const bytes = encoder.encode([{ key: "screen#0", kind: Kind.screen, width: 4, height: 4 }]);
  const longer = new Uint8Array(bytes.length + 9);
  longer.set(bytes);
  assert.equal(new FrameDecoder().decode(longer).roots.length, 1);
  assert.throws(() => new FrameDecoder().decode(bytes.subarray(0, bytes.length - 3)), FrameFormatError);
  assert.throws(() => new FrameDecoder().decode(new Uint8Array(32)), /not a frame/);
});

test("a string index that was never sent is an error, not undefined", () => {
  const encoder = new TestFrameEncoder();
  encoder.encode([{ key: "screen#0", kind: Kind.screen, name: "Screen" }]);
  // The second frame refers to strings the first one added; a fresh decoder never saw them.
  const second = encoder.encode([{ key: "screen#0", kind: Kind.screen, name: "Screen" }]);
  assert.throws(() => new FrameDecoder().decode(second), /never sent/);
});

test("a reset frame forgets the interned strings before reading its own; drawings kept by key stay", () => {
  const encoder = new TestFrameEncoder();
  const decoder = new FrameDecoder();
  const tree = (name: string, json: string) => [
    { key: "screen#0", kind: Kind.screen, name: "Screen", width: 10, height: 10, children: [
      { key: "d#0", kind: Kind.view, name: "Drawn", drawing: { stamp: 3, json } },
      { key: "n#0", kind: Kind.view, name },
    ] },
  ];
  for (let i = 0; i < 5; i++) decoder.decode(encoder.encode(tree(`fetched:${i}`, i === 0 ? "[[\"b\"]]" : "")));
  const grown = decoder.internedCount;
  const reset = decoder.decode(encoder.encode(tree("fetched:last", ""), { reset: true }));
  // Only the empty string and this frame's strings are left, from index 1.
  assert.ok(decoder.internedCount < grown);
  assert.equal(decoder.internedCount, 1 + ["screen#0", "Screen", "d#0", "Drawn", "n#0", "fetched:last"].length);
  assert.equal(reset.roots[0]!.children[1]!.name, "fetched:last");
  assert.equal(reset.roots[0]!.children[0]!.name, "Drawn");
  // The drawing was unchanged (sent empty): still filled in from before the reset.
  assert.equal(reset.roots[0]!.children[0]!.drawing!.json, "[[\"b\"]]");
  // The frame after reads the new table.
  const after = decoder.decode(encoder.encode(tree("fetched:last", "")));
  assert.equal(after.roots[0]!.children[1]!.name, "fetched:last");
});
