// node --test Web/page/qr.test.mjs
//
// The shared page's QR encoder (qr.js) against codes Core Image made (CIQRCodeGenerator,
// level M; qr-vectors.json, with the mask Core Image chose), and read back by a small reader
// here for every length it takes: format information, unmasking, de-interleaving, Reed-Solomon
// syndromes and the bytes themselves.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { readFileSync } from "node:fs";

const require = createRequire(import.meta.url);
const qr = require("./qr.js");
const vectors = JSON.parse(readFileSync(new URL("./qr-vectors.json", import.meta.url), "utf8"));

test("matches Core Image's codes module for module, at the mask it chose", () => {
  for (const vector of vectors) {
    const code = qr.encode(vector.text, { mask: vector.mask });
    assert.equal(code.version, vector.version, vector.text);
    const rows = code.modules.map((row) => row.map((dark) => (dark ? "1" : "0")).join(""));
    assert.deepEqual(rows, vector.rows, vector.text);
  }
});

// --- a reader, independent of the encoder's tables where it can be ---

const multiply = (x, y) => {
  let z = 0;
  for (let i = 7; i >= 0; i--) {
    z = (z << 1) ^ ((z >>> 7) * 0x11d);
    z ^= ((y >>> i) & 1) * x;
  }
  return z & 0xff;
};
const power = (exponent) => {
  let value = 1;
  for (let i = 0; i < exponent; i++) value = multiply(value, 2);
  return value;
};
/** All the block's syndromes are zero: the data and its error correction agree. */
function syndromesAreZero(block, eccLength) {
  for (let i = 0; i < eccLength; i++) {
    const alpha = power(i);
    let sum = 0;
    for (const byte of block) sum = multiply(sum, alpha) ^ byte;
    if (sum !== 0) return false;
  }
  return true;
}

// ISO 18004 table 9, level M: [error correction codewords per block, blocks], versions 1 to 10.
const LEVEL_M = [null, [10, 1], [16, 1], [26, 1], [18, 2], [24, 2], [16, 4], [18, 4], [22, 4], [22, 5], [26, 5]];
// Total codewords per version (ISO 18004 table 1).
const TOTAL = [null, 26, 44, 70, 100, 134, 172, 196, 242, 292, 346];

function read(code) {
  const { size, modules, version } = code;
  const at = (x, y) => modules[y][x];
  let bits = 0;
  for (let i = 0; i <= 5; i++) bits |= (at(8, i) ? 1 : 0) << i;
  bits |= (at(8, 7) ? 1 : 0) << 6;
  bits |= (at(8, 8) ? 1 : 0) << 7;
  bits |= (at(7, 8) ? 1 : 0) << 8;
  for (let i = 9; i < 15; i++) bits |= (at(14 - i, 8) ? 1 : 0) << i;
  // The second copy agrees.
  let second = 0;
  for (let i = 0; i < 8; i++) second |= (at(size - 1 - i, 8) ? 1 : 0) << i;
  for (let i = 8; i < 15; i++) second |= (at(8, size - 15 + i) ? 1 : 0) << i;
  assert.equal(second, bits, "the two copies of the format information");
  const format = bits ^ 0x5412;
  let check = format >> 10;
  for (let i = 0; i < 10; i++) check = (check << 1) ^ ((check >>> 9) * 0x537);
  assert.equal(check & 0x3ff, format & 0x3ff, "the format information's BCH code");
  assert.equal(format >> 13, 0, "level M");
  const mask = (format >> 10) & 7;
  assert.equal(mask, code.mask);

  // Which modules are not data: finders with separators and format areas, timing, alignment, version.
  const reserved = Array.from({ length: size }, () => new Array(size).fill(false));
  const reserve = (x0, y0, w, h) => {
    for (let y = y0; y < y0 + h; y++) for (let x = x0; x < x0 + w; x++) if (x >= 0 && y >= 0 && x < size && y < size) reserved[y][x] = true;
  };
  reserve(0, 0, 9, 9);
  reserve(size - 8, 0, 8, 9);
  reserve(0, size - 8, 9, 8);
  reserve(6, 0, 1, size);
  reserve(0, 6, size, 1);
  if (version >= 2) {
    const count = Math.floor(version / 7) + 2;
    const last = version * 4 + 10;
    const positions = [6];
    const step = Math.ceil((version * 4 + 4) / (count * 2 - 2)) * 2;
    for (let p = last; positions.length < count; p -= step) positions.splice(1, 0, p);
    for (const cx of positions) for (const cy of positions) {
      if ((cx === 6 && cy === 6) || (cx === 6 && cy === last) || (cx === last && cy === 6)) continue;
      reserve(cx - 2, cy - 2, 5, 5);
    }
  }
  if (version >= 7) {
    reserve(size - 11, 0, 3, 6);
    reserve(0, size - 11, 6, 3);
  }
  const masks = [
    (x, y) => (x + y) % 2 === 0, (x, y) => y % 2 === 0, (x) => x % 3 === 0, (x, y) => (x + y) % 3 === 0,
    (x, y) => (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0, (x, y) => ((x * y) % 2) + ((x * y) % 3) === 0,
    (x, y) => (((x * y) % 2) + ((x * y) % 3)) % 2 === 0, (x, y) => (((x + y) % 2) + ((x * y) % 3)) % 2 === 0,
  ];
  const stream = [];
  for (let right = size - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let v = 0; v < size; v++) {
      for (let j = 0; j < 2; j++) {
        const x = right - j;
        const y = ((right + 1) & 2) === 0 ? size - 1 - v : v;
        if (!reserved[y][x]) stream.push(at(x, y) !== masks[mask](x, y) ? 1 : 0);
      }
    }
  }
  const bytes = [];
  for (let i = 0; i + 8 <= stream.length && bytes.length < TOTAL[version]; i += 8) {
    let byte = 0;
    for (let j = 0; j < 8; j++) byte = (byte << 1) | stream[i + j];
    bytes.push(byte);
  }
  assert.equal(bytes.length, TOTAL[version]);

  // De-interleave: data codewords of every block in turn, short blocks first, then the ECC.
  const [eccLength, blockCount] = LEVEL_M[version];
  const dataTotal = TOTAL[version] - eccLength * blockCount;
  const shortData = Math.floor(dataTotal / blockCount);
  const longBlocks = dataTotal % blockCount;
  const lengths = Array.from({ length: blockCount }, (_, i) => shortData + (i >= blockCount - longBlocks ? 1 : 0));
  const blocks = lengths.map(() => []);
  let k = 0;
  for (let i = 0; i < shortData + 1; i++) for (let b = 0; b < blockCount; b++) if (i < lengths[b]) blocks[b].push(bytes[k++]);
  for (let i = 0; i < eccLength; i++) for (let b = 0; b < blockCount; b++) blocks[b].push(bytes[k++]);
  for (const block of blocks) assert.ok(syndromesAreZero(block, eccLength), "Reed-Solomon");
  const data = blocks.flatMap((block, b) => block.slice(0, lengths[b]));

  // Byte mode: 0100, the count, the bytes.
  let bit = 0;
  const take = (n) => {
    let value = 0;
    for (let i = 0; i < n; i++, bit++) value = (value << 1) | ((data[bit >> 3] >> (7 - (bit & 7))) & 1);
    return value;
  };
  assert.equal(take(4), 0b0100, "byte mode");
  const count = take(version < 10 ? 8 : 16);
  return Buffer.from(Array.from({ length: count }, () => take(8))).toString("utf8");
}

test("reads back every length it takes, at the mask it chose", () => {
  const largest = qr.capacity(qr.MAX_VERSION);
  assert.equal(largest, 213);
  for (let length = 1; length <= largest; length++) {
    const text = "https://example.com/" + "abcdefghijklmnopqrstuvwxyz0123456789".repeat(8).slice(0, Math.max(0, length - 20));
    const exact = text.slice(0, length);
    const code = qr.encode(exact);
    assert.equal(read(code), exact, `length ${length}`);
  }
});

test("reads back UTF-8 and every mask", () => {
  for (let mask = 0; mask < 8; mask++) {
    const text = `https://tango.example/sharé/✓/${mask}`;
    assert.equal(read(qr.encode(text, { mask })), text);
  }
});

test("picks the smallest version", () => {
  assert.equal(qr.encode("a".repeat(14)).version, 1);
  assert.equal(qr.encode("a".repeat(15)).version, 2);
  assert.equal(qr.encode("a".repeat(213)).version, 10);
});

test("refuses what does not fit", () => {
  assert.throws(() => qr.encode("a".repeat(214)), RangeError);
});

test("draws an SVG of one path", () => {
  const svg = qr.svg("https://example.com/");
  assert.match(svg, /^<svg [^>]*viewBox="0 0 33 33"/);
  assert.equal((svg.match(/<path /g) ?? []).length, 1);
});
