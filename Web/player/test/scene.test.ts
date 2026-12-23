import assert from "node:assert/strict";
import { test } from "node:test";
import { MESH_STRIDE, base64Bytes, blobBytes, decodeEnvironment, decodeMesh, isSceneBundle, meshPoint, rgb9e5 } from "../src/scene/data.ts";
import type { SceneBlob, SceneMeshData } from "../src/scene/data.ts";
import { type Resolver, isSolid, plan, surroundings } from "../src/scene/draw.ts";
import { cameraPosition, identity, linear, parseScene, placement, placements, projectionMatrix, shapeNamed, viewMatrix } from "../src/scene/model.ts";

/** What the Mac's `SceneMath` gives (`TANGO_DUMP_SCENES` writes it: matrices.json), column by column. */
const MAC = {"cameras":[{"name":"default","values":{},"aspect":0.75,"view":[0.9999999403953552,0,0,0,0,0.978147566318512,0.2079116851091385,0,0,-0.2079116702079773,0.9781476259231567,0,0,0,-3.000000238418579,1],"projection":[3.1715950965881348,0,0,0,0,2.3786962032318115,0,0,0,0,-1.0000250339508057,-1,0,0,-0.05000125244259834,0],"eye":[0,0.6237350702285767,2.9344429969787598]},{"name":"default","values":{},"aspect":1.600000023841858,"view":[0.9999999403953552,0,0,0,0,0.978147566318512,0.2079116851091385,0,0,-0.2079116702079773,0.9781476259231567,0,0,0,-3.000000238418579,1],"projection":[1.9822468757629395,0,0,0,0,3.1715950965881348,0,0,0,0,-1.0000250339508057,-1,0,0,-0.05000125244259834,0],"eye":[0,0.6237350702285767,2.9344429969787598]},{"name":"turned","values":{"cameraDistance":{"type":"number","value":5.2},"cameraPitch":{"type":"number","value":30},"cameraYaw":{"type":"number","value":-35},"fieldOfView":{"type":"number","value":40}},"aspect":0.75,"view":[0.8191521167755127,0.2867881655693054,-0.4967317283153534,0,0,0.8660255074501038,0.4999999403953552,0,0.5735763907432556,-0.4095759987831116,0.7094065546989441,0,0,-2.384185791015625e-07,-5.199999809265137,1],"projection":[2.7474777698516846,0,0,0,0,2.060608386993408,0,0,0,0,-1.0000250339508057,-1,0,0,-0.05000125244259834,0],"eye":[-2.583004951477051,2.5999996662139893,3.6889140605926514]},{"name":"turned","values":{"cameraDistance":{"type":"number","value":5.2},"cameraPitch":{"type":"number","value":30},"cameraYaw":{"type":"number","value":-35},"fieldOfView":{"type":"number","value":40}},"aspect":1.600000023841858,"view":[0.8191521167755127,0.2867881655693054,-0.4967317283153534,0,0,0.8660255074501038,0.4999999403953552,0,0.5735763907432556,-0.4095759987831116,0.7094065546989441,0,0,-2.384185791015625e-07,-5.199999809265137,1],"projection":[1.717173457145691,0,0,0,0,2.7474777698516846,0,0,0,0,-1.0000250339508057,-1,0,0,-0.05000125244259834,0],"eye":[-2.583004951477051,2.5999996662139893,3.6889140605926514]},{"name":"steep","values":{"cameraDistance":{"type":"number","value":0.01},"cameraPitch":{"type":"number","value":95},"cameraYaw":{"type":"number","value":200},"fieldOfView":{"type":"number","value":170}},"aspect":0.75,"view":[-0.9396926760673523,0.3419678807258606,-0.0059690629132092,0,0,0.017452381551265717,0.9998476505279541,0,0.3420199751853943,0.9395495057106018,-0.016399875283241272,0,2.9103830456733704e-11,-5.820766091346741e-11,-0.05000000074505806,1],"projection":[0.26794931292533875,0,0,0,0,0.20096199214458466,0,0,0,0,-1.0000250339508057,-1,0,0,-0.05000125244259834,0],"eye":[-0.00029845317476429045,0.049992386251688004,-0.0008199938456527889]},{"name":"steep","values":{"cameraDistance":{"type":"number","value":0.01},"cameraPitch":{"type":"number","value":95},"cameraYaw":{"type":"number","value":200},"fieldOfView":{"type":"number","value":170}},"aspect":1.600000023841858,"view":[-0.9396926760673523,0.3419678807258606,-0.0059690629132092,0,0,0.017452381551265717,0.9998476505279541,0,0.3420199751853943,0.9395495057106018,-0.016399875283241272,0,2.9103830456733704e-11,-5.820766091346741e-11,-0.05000000074505806,1],"projection":[0.1674683392047882,0,0,0,0,0.26794934272766113,0,0,0,0,-1.0000250339508057,-1,0,0,-0.05000125244259834,0],"eye":[-0.00029845317476429045,0.049992386251688004,-0.0008199938456527889]}],"placement":{"matrix":[0.7371750473976135,0.9966943860054016,0.8444955348968506,0,-0.3666473925113678,0.3322314918041229,-0.07205481082201004,0,-0.7047694325447083,-0.5130301713943481,1.2206965684890747,0,0.30000001192092896,-1,2,1],"values":{"rotationX":{"type":"number","value":20},"rotationY":{"type":"number","value":-30},"rotationZ":{"type":"number","value":45},"scale":{"type":"number","value":1.5},"scaleY":{"type":"number","value":0.5},"x":{"type":"number","value":0.3},"y":{"type":"number","value":-1},"z":{"type":"number","value":2}}}} as {
  cameras: Array<{ name: string; values: Record<string, { type: string; value: unknown }>; aspect: number; view: number[]; projection: number[]; eye: number[] }>;
  placement: { values: Record<string, { type: string; value: unknown }>; matrix: number[] };
};

function close(actual: ArrayLike<number>, expected: ArrayLike<number>, tolerance: number, what: string): void {
  assert.equal(actual.length, expected.length, what);
  for (let i = 0; i < expected.length; i++) {
    assert.ok(Math.abs(actual[i]! - expected[i]!) <= tolerance * Math.max(1, Math.abs(expected[i]!)), `${what}[${i}]: ${actual[i]} is not ${expected[i]}`);
  }
}

function toBase64(bytes: Uint8Array): string {
  let text = "";
  for (const b of bytes) text += String.fromCharCode(b);
  return btoa(text);
}

async function deflated(bytes: Uint8Array): Promise<SceneBlob> {
  const stream = new Blob([bytes as BlobPart]).stream().pipeThrough(new CompressionStream("deflate-raw"));
  const out = new Uint8Array(await new Response(stream).arrayBuffer());
  return { bytes: bytes.byteLength, deflated: true, data: toBase64(out) };
}

test("the camera and placements are the Mac's", () => {
  for (const c of MAC.cameras) {
    const scene = parseScene(JSON.stringify({ objects: [], values: c.values }))!;
    close(viewMatrix(scene), c.view, 1e-5, `${c.name} view`);
    close(projectionMatrix(scene, c.aspect), c.projection, 1e-5, `${c.name} projection at ${c.aspect}`);
    close(cameraPosition(scene), c.eye, 1e-5, `${c.name} eye`);
  }
  const scene = parseScene(JSON.stringify({ objects: [{ id: "a", name: "a", shape: "box", values: MAC.placement.values }], values: {} }))!;
  close(placement(scene.objects[0]!), MAC.placement.matrix, 1e-5, "placement");
});

test("an orthographic camera shows the target's plane as the perspective does, and can look straight down", () => {
  const scene = (more: object): NonNullable<ReturnType<typeof parseScene>> =>
    parseScene(JSON.stringify({ objects: [], values: { cameraPitch: { type: "number", value: 0 }, ...more } }))!;
  const flat = { cameraOrthographic: { type: "bool", value: true } };
  const at = (m: Float32Array, p: number[]): number[] => {
    const row = (i: number): number => m[i]! * p[0]! + m[4 + i]! * p[1]! + m[8 + i]! * p[2]! + m[12 + i]!;
    return [row(0) / row(3), row(1) / row(3)];
  };
  const along = [0.3, 0.2, -3];
  close(at(projectionMatrix(scene(flat), 0.75), along), at(projectionMatrix(scene({}), 0.75), along), 1e-6, "on the target's plane");
  close(at(projectionMatrix(scene(flat), 0.75), [0.3, 0.2, -9]), at(projectionMatrix(scene(flat), 0.75), along), 1e-6, "further away");
  const down = scene({ ...flat, cameraPitch: { type: "number", value: 90 } });
  close(cameraPosition(down), [0, 3, 0], 1e-6, "above");
  assert.ok(viewMatrix(down).every(Number.isFinite));
  assert.equal(surroundings("Softbox").profile, 1);
  assert.equal(surroundings("Alpenglow").profile, 2);
});

test("a scene reads from the frame's JSON with its defaults", () => {
  assert.equal(parseScene("not json"), null);
  const scene = parseScene('{"objects":[{"id":"x","name":"X","shape":"spaceship","values":{"scale":{"type":"number","value":2}}}],"values":{}}')!;
  // A shape this page does not know is left out, not drawn as a box.
  assert.equal(scene.objects.length, 0);
  assert.equal(shapeNamed("Rounded Box"), "roundedBox");
  assert.equal(shapeNamed("torus"), "torus");
  assert.equal(shapeNamed("teapot"), null);
  close(linear([1, 0.5, 0]), [1, 0.21404114, 0], 1e-6, "linear");
});

test("a group places and hides what is in it, and the camera turns round its target", () => {
  const n = (value: number): { type: string; value: number } => ({ type: "number", value });
  const scene = parseScene(JSON.stringify({
    objects: [
      { id: "g", name: "G", shape: "group", values: { x: n(2), scale: n(3), scaleX: n(9) } },
      { id: "b", name: "B", shape: "box", parentID: "g", values: { x: n(1) } },
      { id: "h", name: "H", shape: "group", parentID: "g", values: { visible: { type: "bool", value: false } } },
      { id: "c", name: "C", shape: "box", parentID: "h", values: {} },
      { id: "loop", name: "L", shape: "group", parentID: "loop", values: {} },
      { id: "sea", name: "Sea", shape: "ocean", values: {} },
      { id: "m", name: "M", shape: "material", values: {} },
    ],
    values: { cameraTargetX: n(5), cameraTargetY: n(1), cameraYaw: n(0), cameraPitch: n(0), cameraDistance: n(4) },
  }))!;
  const placed = placements(scene);
  // The box is at x 1 inside a group at x 2 scaled 3 times, evenly (its Scale X is not read).
  const box = placed.get("b")!;
  close([box.world[12]!, box.world[13]!, box.world[14]!], [5, 0, 0], 1e-6, "box in a group");
  close([box.world[0]!, box.world[5]!, box.world[10]!], [3, 3, 3], 1e-6, "the group's scale");
  assert.equal(box.visible, true);
  assert.equal(placed.get("c")!.visible, false);
  assert.equal(placed.get("loop")!.visible, true);
  assert.equal(placed.has("m"), false);
  // Only the two boxes are drawn, and only one shows.
  const drawn = plan(scene, 1, resolver());
  assert.equal(drawn.solid.length + drawn.clear.length, 1);
  close(cameraPosition(scene), [5, 1, 4], 1e-6, "eye");
  const view = viewMatrix(scene);
  // The target is straight ahead of the camera, 4 away.
  close([view[0]! * 5 + view[4]! * 1 + view[12]!, view[1]! * 5 + view[5]! * 1 + view[13]!, view[2]! * 5 + view[6]! * 1 + view[14]!], [0, 0, -4], 1e-5, "target");
});

test("a mesh blob inflates and reads back its points", async () => {
  // Two points, three indices: as SceneBake.packed writes them.
  const bytes = new Uint8Array(2 * MESH_STRIDE + 3 * 2);
  const view = new DataView(bytes.buffer);
  const put = (at: number, values: number[], signed = false): void =>
    values.forEach((v, i) => (signed ? view.setInt16(at + i * 2, v, true) : view.setUint16(at + i * 2, v, true)));
  put(0, [0, 65535, 32768]);
  put(8, [32767, 0, -32767], true);
  put(16, [0, 65535]);
  put(20, [65535, 0, 0]);
  put(28, [0, 32767, 0], true);
  put(36, [65535, 0]);
  put(40, [1, 0, 1]);
  const mesh: SceneMeshData = { vertices: 2, indices: 3, index32: false, low: [-0.5, -1, 0], high: [0.5, 1, 2], uvLow: [0, -1], uvHigh: [2, 1], data: await deflated(bytes) };
  const decoded = decodeMesh(mesh, await blobBytes(mesh.data));
  assert.deepEqual(Array.from(decoded.indices), [1, 0, 1]);
  const a = meshPoint(decoded, 0), b = meshPoint(decoded, 1);
  close(a.position, [-0.5, 1, 1.0000153], 1e-5, "position");
  close(a.normal, [1, 0, -1], 1e-6, "normal");
  close(a.uv, [0, 1], 1e-6, "uv");
  close(b.position, [0.5, -1, 0], 1e-6, "position");
  close(b.uv, [2, -1], 1e-6, "uv");
  // Stored as it is when deflating does not help.
  assert.deepEqual(await blobBytes({ bytes: 3, deflated: false, data: toBase64(new Uint8Array([1, 2, 3])) }), new Uint8Array([1, 2, 3]));
  await assert.rejects(blobBytes({ ...mesh.data, bytes: 7 }), /inflated/);
  assert.throws(() => decodeMesh({ ...mesh, vertices: 9 }, bytes), /shorter/);
});

test("an environment reads back as RGB9_E5 light, level by level", () => {
  // SceneBake.rgb9e5(1, 0.5, 0.25): exponent 16, mantissas 256, 128, 64.
  const word = 256 | (128 << 9) | (64 << 18) | (16 << 27);
  close(rgb9e5(word >>> 0), [1, 0.5, 0.25], 1e-7, "rgb9e5");
  close(rgb9e5(0), [0, 0, 0], 0, "rgb9e5 zero");
  const levels = [32 * 16, 16 * 8, 8 * 4];
  const blurred = new Uint8Array(levels.reduce((a, b) => a + b) * 4);
  new DataView(blurred.buffer).setUint32((32 * 16 + 5) * 4, word >>> 0, true);
  const radiance = new Uint8Array(8 * 4 * 4);
  const decoded = decodeEnvironment(
    { format: "rgb9e5", width: 8, height: 4, radiance: { bytes: 0, deflated: false, data: "" }, blurredWidth: 32, blurredHeight: 16, levels: 3, blurred: { bytes: 0, deflated: false, data: "" } },
    radiance,
    blurred,
  );
  assert.deepEqual(decoded.levels.map((l) => [l.width, l.height]), [[32, 16], [16, 8], [8, 4]]);
  close(rgb9e5(decoded.levels[1]!.pixels[5]!), [1, 0.5, 0.25], 1e-7, "level 1");
});

test("bytes dealt into planes are put back", async () => {
  const bytes = Uint8Array.from({ length: 64 }, (_, i) => (i * 37 + (i >> 2)) & 255);
  const dealt = new Uint8Array(64);
  for (let plane = 0; plane < 4; plane++) {
    let last = 0;
    for (let i = 0; i < 16; i++) {
      const v = bytes[i * 4 + plane]!;
      dealt[plane * 16 + i] = (v - last) & 255;
      last = v;
    }
  }
  assert.deepEqual(await blobBytes({ ...(await deflated(dealt)), bytes: 64, planes: 4 }), bytes);
});

test("base64 reads as bytes", () => {
  assert.deepEqual(base64Bytes("AAEC/w=="), new Uint8Array([0, 1, 2, 255]));
  assert.equal(isSceneBundle({}), false);
  assert.equal(isSceneBundle({ version: 1, meshes: {}, shapes: {} }), true);
});

const resolver = (models: Record<string, number> = {}): Resolver => ({
  shape: (shape) => `shape.${shape}`,
  model: (name) =>
    name in models
      ? Array.from({ length: models[name]! }, (_, i) => ({ mesh: `m${i}`, transform: identity(), color: [0.5, 0.5, 0.5] as [number, number, number], metalness: 0.2, roughness: 0.3, picture: "p", normalMap: null, armMap: null, isOpen: false }))
      : null,
  material: (name) => (name === "wood" ? { baseColor: "wood.jpg", normal: "wood-n.jpg", arm: "wood-arm.jpg" } : null),
  modelMaps: () => null,
  hasEnvironment: (name) => name === "polyhaven:studio@1k",
});

const n = (value: number) => ({ type: "number", value });
const c = (red: number, green: number, blue: number) => ({ type: "color", value: { red, green, blue, alpha: 1 } });

test("a scene plans as the Mac draws it: solid first, nearest first; clear after, furthest first", () => {
  const scene = parseScene(
    JSON.stringify({
      objects: [
        { id: "far", name: "far", shape: "box", values: { z: n(-3) } },
        { id: "near", name: "near", shape: "sphere", values: { z: n(1) } },
        { id: "glass", name: "glass", shape: "capsule", values: { transmission: n(0.8), z: n(-1) } },
        { id: "fog", name: "fog", shape: "cloud", values: { seed: n(-3), drift: n(12345) } },
        { id: "snow", name: "snow", shape: "particles", values: { count: n(1e9), particle: { type: "text", value: "Plane" }, opacity: n(0.5) } },
        { id: "gone", name: "gone", shape: "torus", values: { visible: { type: "bool", value: false } } },
        { id: "none", name: "none", shape: "torus", values: { opacity: n(0) } },
        { id: "lamp", name: "lamp", shape: "sphere", values: { emission: n(4), emissionColor: c(1, 0.5, 0), scale: n(0.5), x: n(2) } },
      ],
      values: { environment: { type: "text", value: "polyhaven:studio@1k" }, bloom: n(20), cameraDistance: n(5) },
    }),
  )!;
  const p = plan(scene, 0.5, resolver());
  assert.deepEqual(p.solid.map((i) => i.part.mesh), ["shape.sphere", "shape.sphere", "shape.box"]);
  assert.ok(p.solid.every((i) => isSolid(i.uniforms)));
  assert.deepEqual(p.clear.map((i) => (i.cloud ? "cloud" : i.particles ? "particles" : i.part.mesh)).sort(), ["cloud", "particles", "shape.capsule"]);
  const snow = p.clear.find((i) => i.particles)!;
  assert.equal(snow.count, 20_000);
  assert.equal(snow.part.mesh, "shape.plane");
  assert.ok(snow.part.isOpen);
  const fog = p.clear.find((i) => i.cloud)!;
  assert.equal(fog.part.mesh, "shape.box");
  assert.equal(fog.uniforms.surface[2], 65533);
  assert.equal(fog.uniforms.volume[3], 2345);
  assert.equal(p.bloom, 10);
  assert.equal(p.clouds, true);
  assert.equal(p.scene.environment[0], 1);
  // The glowing ball lights the others: one glow, where it stands, as large as half of it.
  assert.equal(p.scene.settings[2], 1);
  close(p.scene.glowPlace.slice(0, 4), [2, 0, 0, 0.25], 1e-6, "glow place");
  close(p.scene.glowColor.slice(0, 3), [4, 0.8571, 0], 1e-3, "glow light");
});

test("what a model, a texture and an ARM map give an object", () => {
  const scene = parseScene(
    JSON.stringify({
      objects: [
        { id: "plain", name: "plain", shape: "model", model: "statue.usdz", values: {} },
        { id: "set", name: "set", shape: "model", values: { model: { type: "text", value: "statue.usdz" }, color: c(1, 0, 0), roughness: n(0.9) } },
        { id: "wood", name: "wood", shape: "box", values: { texture: { type: "text", value: "wood" }, color: c(1, 1, 1) } },
        { id: "missing", name: "missing", shape: "model", model: "nowhere.usdz", values: {} },
      ],
      values: {},
    }),
  )!;
  const p = plan(scene, 1, resolver({ "statue.usdz": 2 }));
  // Two parts of each model found, one box; the model that is not there draws nothing.
  assert.equal(p.solid.length, 5);
  const plain = p.solid.filter((i) => i.part.picture === "p");
  assert.equal(plain.length, 2);
  // The file's own material, unless the object sets it.
  close(plain[0]!.uniforms.color, [0.5, 0.5, 0.5, 1], 1e-6, "file color");
  close(plain[0]!.uniforms.material.slice(0, 2), [0.2, 0.3], 1e-6, "file finish");
  const set = p.solid.filter((i) => i.uniforms.color[0] === 1 && i.uniforms.color[1] === 0);
  assert.equal(set.length, 2);
  assert.ok(set.every((i) => i.part.picture === null && Math.abs(i.uniforms.material[1]! - 0.9) < 1e-6));
  const wood = p.solid.find((i) => i.part.picture === "wood.jpg")!;
  assert.equal(wood.part.normalMap, "wood-n.jpg");
  // The ARM map gives the roughness and metalness the object does not set.
  assert.deepEqual(wood.uniforms.maps.slice(0, 2), [1, 1]);
  assert.equal(wood.uniforms.maps[3], 3);
  assert.equal(p.scene.environment[0], 0);
});

test("the preset surroundings are the Mac's", () => {
  assert.deepEqual(surroundings("Night").zenith, [0.01, 0.015, 0.04]);
  assert.equal(surroundings("anything").lamps.length, 3);
  assert.equal(surroundings("DAYLIGHT").lamps[0]!.tightness, 200);
});
