// A QR code encoder for the shared page's "open on your phone" code (docs/web-player.md):
// byte mode, error correction level M, versions 1 to 10 (up to 213 bytes, plenty for a
// page's address). No dependencies; inlined into the page by `SharePage` as a classic
// script, where it defines `TangoQR`, and loaded by Node's `require` in its test.
//
// It follows ISO/IEC 18004: the data's codewords, Reed-Solomon error correction per block,
// interleaved; finder, timing and alignment patterns, version and format information; the
// eight masks, keeping the one with the lowest penalty.
(function (root) {
  "use strict";

  // Level M, by version (index 0 unused): error correction codewords per block, and blocks.
  const ECC_PER_BLOCK = [0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26];
  const BLOCKS = [0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5];
  const MAX_VERSION = 10;
  // The format information's two bits for level M.
  const LEVEL_M = 0;

  /** The modules a version has for data and error correction, remainder bits included. */
  function rawModules(version) {
    let result = (16 * version + 128) * version + 64;
    if (version >= 2) {
      const align = Math.floor(version / 7) + 2;
      result -= (25 * align - 10) * align - 55;
      if (version >= 7) result -= 36;
    }
    return result;
  }

  function dataCodewords(version) {
    return Math.floor(rawModules(version) / 8) - ECC_PER_BLOCK[version] * BLOCKS[version];
  }

  /** The most bytes a version holds in byte mode at level M. */
  function capacity(version) {
    return Math.floor((dataCodewords(version) * 8 - 4 - (version < 10 ? 8 : 16)) / 8);
  }

  // Reed-Solomon over GF(256) with the polynomial x^8 + x^4 + x^3 + x^2 + 1.
  function multiply(x, y) {
    let z = 0;
    for (let i = 7; i >= 0; i--) {
      z = (z << 1) ^ ((z >>> 7) * 0x11d);
      z ^= ((y >>> i) & 1) * x;
    }
    return z & 0xff;
  }

  function divisor(degree) {
    const result = new Array(degree).fill(0);
    result[degree - 1] = 1;
    let root = 1;
    for (let i = 0; i < degree; i++) {
      for (let j = 0; j < degree; j++) {
        result[j] = multiply(result[j], root);
        if (j + 1 < degree) result[j] ^= result[j + 1];
      }
      root = multiply(root, 0x02);
    }
    return result;
  }

  function remainder(data, by) {
    const result = by.map(() => 0);
    for (const byte of data) {
      const factor = byte ^ result.shift();
      result.push(0);
      for (let i = 0; i < by.length; i++) result[i] ^= multiply(by[i], factor);
    }
    return result;
  }

  function utf8(text) {
    if (typeof TextEncoder !== "undefined") return Array.from(new TextEncoder().encode(text));
    return Array.from(unescape(encodeURIComponent(text)), (c) => c.charCodeAt(0));
  }

  /** The data codewords for `bytes` at `version`: mode, count, bytes, terminator, padding. */
  function codewords(bytes, version) {
    const bits = [];
    const put = (value, length) => {
      for (let i = length - 1; i >= 0; i--) bits.push((value >>> i) & 1);
    };
    put(0b0100, 4);
    put(bytes.length, version < 10 ? 8 : 16);
    for (const byte of bytes) put(byte, 8);
    const room = dataCodewords(version) * 8;
    put(0, Math.min(4, room - bits.length));
    put(0, (8 - (bits.length % 8)) % 8);
    for (let pad = 0xec; bits.length < room; pad ^= 0xec ^ 0x11) put(pad, 8);
    const result = [];
    for (let i = 0; i < bits.length; i += 8) {
      let byte = 0;
      for (let j = 0; j < 8; j++) byte = (byte << 1) | bits[i + j];
      result.push(byte);
    }
    return result;
  }

  /** Splits the data into blocks, adds each one's error correction, and interleaves them. */
  function interleaved(data, version) {
    const blocks = BLOCKS[version];
    const eccLength = ECC_PER_BLOCK[version];
    const raw = Math.floor(rawModules(version) / 8);
    const shortBlocks = blocks - (raw % blocks);
    const shortLength = Math.floor(raw / blocks);
    const by = divisor(eccLength);
    const all = [];
    for (let i = 0, k = 0; i < blocks; i++) {
      const block = data.slice(k, k + shortLength - eccLength + (i < shortBlocks ? 0 : 1));
      k += block.length;
      const ecc = remainder(block, by);
      if (i < shortBlocks) block.push(0);
      all.push(block.concat(ecc));
    }
    const result = [];
    for (let i = 0; i < all[0].length; i++) {
      for (let j = 0; j < all.length; j++) {
        // The padding byte of a short block is not sent.
        if (i !== shortLength - eccLength || j >= shortBlocks) result.push(all[j][i]);
      }
    }
    return result;
  }

  function alignmentPositions(version) {
    if (version === 1) return [];
    const count = Math.floor(version / 7) + 2;
    const step = Math.ceil((version * 4 + 4) / (count * 2 - 2)) * 2;
    const result = [6];
    for (let position = version * 4 + 17 - 7; result.length < count; position -= step) result.splice(1, 0, position);
    return result;
  }

  const MASKS = [
    (x, y) => (x + y) % 2 === 0,
    (x, y) => y % 2 === 0,
    (x) => x % 3 === 0,
    (x, y) => (x + y) % 3 === 0,
    (x, y) => (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0,
    (x, y) => ((x * y) % 2) + ((x * y) % 3) === 0,
    (x, y) => (((x * y) % 2) + ((x * y) % 3)) % 2 === 0,
    (x, y) => (((x + y) % 2) + ((x * y) % 3)) % 2 === 0,
  ];

  /**
   * The QR code of `text`: `{ version, mask, size, modules }`, `modules[y][x]` true for dark.
   * `options.mask` (0 to 7) uses that mask instead of the best one. Throws when the text is
   * longer than version 10 holds.
   */
  function encode(text, options) {
    const bytes = utf8(String(text));
    let version = 1;
    while (version <= MAX_VERSION && bytes.length > capacity(version)) version++;
    if (version > MAX_VERSION) throw new RangeError(`Too long for a QR code here: ${bytes.length} bytes, at most ${capacity(MAX_VERSION)}.`);
    const size = version * 4 + 17;
    const modules = Array.from({ length: size }, () => new Array(size).fill(false));
    const fixed = Array.from({ length: size }, () => new Array(size).fill(false));
    const set = (x, y, dark) => {
      modules[y][x] = dark;
      fixed[y][x] = true;
    };

    // Timing patterns, then the finders over them, then alignment patterns.
    for (let i = 0; i < size; i++) {
      set(6, i, i % 2 === 0);
      set(i, 6, i % 2 === 0);
    }
    for (const [cx, cy] of [[3, 3], [size - 4, 3], [3, size - 4]]) {
      for (let dy = -4; dy <= 4; dy++) {
        for (let dx = -4; dx <= 4; dx++) {
          const x = cx + dx, y = cy + dy;
          if (x < 0 || y < 0 || x >= size || y >= size) continue;
          const distance = Math.max(Math.abs(dx), Math.abs(dy));
          set(x, y, distance !== 2 && distance !== 4);
        }
      }
    }
    const positions = alignmentPositions(version);
    const last = positions.length - 1;
    positions.forEach((cx, i) => {
      positions.forEach((cy, j) => {
        if ((i === 0 && j === 0) || (i === 0 && j === last) || (i === last && j === 0)) return;
        for (let dy = -2; dy <= 2; dy++) {
          for (let dx = -2; dx <= 2; dx++) set(cx + dx, cy + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1);
        }
      });
    });

    const drawFormat = (mask) => {
      const data = (LEVEL_M << 3) | mask;
      let rem = data;
      for (let i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >>> 9) * 0x537);
      const bits = ((data << 10) | rem) ^ 0x5412;
      const bit = (i) => ((bits >>> i) & 1) !== 0;
      for (let i = 0; i <= 5; i++) set(8, i, bit(i));
      set(8, 7, bit(6));
      set(8, 8, bit(7));
      set(7, 8, bit(8));
      for (let i = 9; i < 15; i++) set(14 - i, 8, bit(i));
      for (let i = 0; i < 8; i++) set(size - 1 - i, 8, bit(i));
      for (let i = 8; i < 15; i++) set(8, size - 15 + i, bit(i));
      set(8, size - 8, true);
    };
    drawFormat(0);
    if (version >= 7) {
      let rem = version;
      for (let i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >>> 11) * 0x1f25);
      const bits = (version << 12) | rem;
      for (let i = 0; i < 18; i++) {
        const dark = ((bits >>> i) & 1) !== 0;
        const a = size - 11 + (i % 3), b = Math.floor(i / 3);
        set(a, b, dark);
        set(b, a, dark);
      }
    }

    // The codewords, in two-module columns from the bottom right, up and down in turn.
    const data = interleaved(codewords(bytes, version), version);
    let index = 0;
    for (let right = size - 1; right >= 1; right -= 2) {
      if (right === 6) right = 5;
      for (let vertical = 0; vertical < size; vertical++) {
        for (let j = 0; j < 2; j++) {
          const x = right - j;
          const upward = ((right + 1) & 2) === 0;
          const y = upward ? size - 1 - vertical : vertical;
          if (!fixed[y][x] && index < data.length * 8) {
            modules[y][x] = ((data[index >>> 3] >>> (7 - (index & 7))) & 1) !== 0;
            index++;
          }
        }
      }
    }

    const applyMask = (mask) => {
      const test = MASKS[mask];
      for (let y = 0; y < size; y++) {
        for (let x = 0; x < size; x++) if (!fixed[y][x] && test(x, y)) modules[y][x] = !modules[y][x];
      }
    };
    let mask = options && Number.isInteger(options.mask) && options.mask >= 0 && options.mask < 8 ? options.mask : -1;
    if (mask < 0) {
      let best = Infinity;
      for (let candidate = 0; candidate < 8; candidate++) {
        applyMask(candidate);
        drawFormat(candidate);
        const score = penalty(modules, size);
        if (score < best) {
          best = score;
          mask = candidate;
        }
        applyMask(candidate);
      }
    }
    applyMask(mask);
    drawFormat(mask);
    return { version, mask, size, modules };
  }

  /** ISO 18004's penalty: runs, two-by-two blocks, finder-like patterns, imbalance. */
  function penalty(modules, size) {
    let result = 0;
    const addHistory = (run, history) => {
      if (history[0] === 0) run += size;
      history.pop();
      history.unshift(run);
    };
    const countPatterns = (history) => {
      const n = history[1];
      const core = n > 0 && history[2] === n && history[3] === n * 3 && history[4] === n && history[5] === n;
      return (core && history[0] >= n * 4 && history[6] >= n ? 1 : 0) + (core && history[6] >= n * 4 && history[0] >= n ? 1 : 0);
    };
    const terminate = (color, run, history) => {
      if (color) {
        addHistory(run, history);
        run = 0;
      }
      addHistory(run + size, history);
      return countPatterns(history);
    };
    for (const read of [(a, b) => modules[a][b], (a, b) => modules[b][a]]) {
      for (let a = 0; a < size; a++) {
        let color = false, run = 0;
        const history = [0, 0, 0, 0, 0, 0, 0];
        for (let b = 0; b < size; b++) {
          if (read(a, b) === color) {
            run++;
            if (run === 5) result += 3;
            else if (run > 5) result++;
          } else {
            addHistory(run, history);
            if (!color) result += countPatterns(history) * 40;
            color = read(a, b);
            run = 1;
          }
        }
        result += terminate(color, run, history) * 40;
      }
    }
    let dark = 0;
    for (let y = 0; y < size; y++) {
      for (let x = 0; x < size; x++) {
        if (modules[y][x]) dark++;
        if (y < size - 1 && x < size - 1) {
          const c = modules[y][x];
          if (c === modules[y][x + 1] && c === modules[y + 1][x] && c === modules[y + 1][x + 1]) result += 3;
        }
      }
    }
    const total = size * size;
    result += (Math.ceil(Math.abs(dark * 20 - total * 10) / total) - 1) * 10;
    return result;
  }

  /** The code as an SVG element's markup: one path, `quiet` modules of margin, `currentColor`. */
  function svg(text, quiet) {
    const code = encode(text);
    const margin = quiet === undefined ? 4 : quiet;
    const side = code.size + margin * 2;
    let d = "";
    for (let y = 0; y < code.size; y++) {
      for (let x = 0; x < code.size; x++) if (code.modules[y][x]) d += `M${x + margin} ${y + margin}h1v1h-1z`;
    }
    return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${side} ${side}" shape-rendering="crispEdges" role="img"><path fill="currentColor" d="${d}"/></svg>`;
  }

  const api = { encode, svg, capacity, MAX_VERSION };
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.TangoQR = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
