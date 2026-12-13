// Compares two pictures of a screen: the mean absolute difference of their colours (0-255,
// over RGB, each composited over white), the share of pixels off by more than 32, and a
// difference picture (red where they differ, the reference faded under it).
//   node tools/compare.mjs <reference.png> <candidate.png> [diff.png]
import { readFile, writeFile } from "node:fs/promises";
import { readPNG, writePNG } from "./png.mjs";

export function compare(a, b) {
  const width = Math.min(a.width, b.width);
  const height = Math.min(a.height, b.height);
  const diff = Buffer.alloc(width * height * 4);
  let total = 0;
  let off = 0;
  const over = (img, i, c) => {
    const alpha = img.data[i + 3] / 255;
    return img.data[i + c] * alpha + 255 * (1 - alpha);
  };
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const i = (y * a.width + x) * 4;
      const j = (y * b.width + x) * 4;
      let d = 0;
      for (let c = 0; c < 3; c++) d += Math.abs(over(a, i, c) - over(b, j, c));
      d /= 3;
      total += d;
      if (d > 32) off++;
      const k = (y * width + x) * 4;
      const faded = 255 - (255 - (over(a, i, 0) + over(a, i, 1) + over(a, i, 2)) / 3) * 0.25;
      const strength = Math.min(d * 3, 255) / 255;
      diff[k] = faded * (1 - strength) + 255 * strength;
      diff[k + 1] = faded * (1 - strength);
      diff[k + 2] = faded * (1 - strength);
      diff[k + 3] = 255;
    }
  }
  return { width, height, sizeMatches: a.width === b.width && a.height === b.height, mean: total / (width * height), offShare: off / (width * height), diff: { width, height, data: diff } };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const [reference, candidate, out] = process.argv.slice(2);
  if (!reference || !candidate) {
    console.error("usage: node tools/compare.mjs <reference.png> <candidate.png> [diff.png]");
    process.exit(2);
  }
  const result = compare(readPNG(await readFile(reference)), readPNG(await readFile(candidate)));
  if (out) await writeFile(out, writePNG(result.diff));
  console.log(JSON.stringify({ mean: +result.mean.toFixed(3), offShare: +result.offShare.toFixed(4), sizeMatches: result.sizeMatches, width: result.width, height: result.height }));
}
