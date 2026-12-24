// Writes what epaper-image-convert makes of a test image, for
// test/epaper_parity_test.dart to compare the Dart port with. Run it after
// a change to the library's processing:
//   node scripts/gen_epaper_fixture.mjs ../epaper-image-convert
import { writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const lib = resolve(process.argv[2] ?? "../epaper-image-convert");
const load = (file) => import(pathToFileURL(resolve(lib, file)).href);
const { createCanvas } = createRequire(resolve(lib, "package.json"))("canvas");
const { processImage } = await load("src/processor.js");
const { SPECTRA6, makeGrayscale } = await load("src/palettes.js");
const { PRESETS } = await load("src/presets.js");

const W = 40;
const H = 34;
const palettes = {
  spectra6: SPECTRA6,
  gray16: makeGrayscale({ levels: 16 }),
  gray4: makeGrayscale({ levels: 4 }),
  bw: makeGrayscale({ levels: 2 }),
};

// The same image as in the test
function testImage(height) {
  const canvas = createCanvas(W, height);
  const ctx = canvas.getContext("2d");
  const image = ctx.createImageData(W, height);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < W; x++) {
      image.data.set(
        [(x * 5 + 40) % 256, (y * 7 + 60) % 256, ((x + y) * 3 + 90) % 256, 255],
        (y * W + x) * 4,
      );
    }
  }
  ctx.putImageData(image, 0, 0);
  return canvas;
}

// The panel's 4-bit value of an output color, as one hex digit
const colors = [
  "0,0,0", "255,255,255", "255,255,0", "255,0,0", "", "0,0,255", "0,255,0",
];
const digit = (gray, [r, g, b]) =>
  (gray ? Math.round(r / 17) : colors.indexOf(`${r},${g},${b}`)).toString(16);

const cases = {};
function add(name, paletteName, options) {
  const { canvas } = processImage(testImage(options.height ?? H), {
    displayWidth: W,
    displayHeight: H,
    palette: palettes[paletteName],
    createCanvas,
    ...options,
  });
  const { data } = canvas.getContext("2d").getImageData(0, 0, W, H);
  cases[`${paletteName} ${name}`] = Array.from({ length: H }, (_, y) =>
    Array.from({ length: W }, (_, x) =>
      digit(paletteName !== "spectra6", data.subarray((y * W + x) * 4)),
    ).join(""),
  );
}
for (const paletteName of Object.keys(palettes)) {
  for (const [name, params] of Object.entries(PRESETS)) {
    add(name, paletteName, { params });
  }
  add("fit", paletteName, {
    params: PRESETS.balanced,
    scaleMode: "fit",
    height: 20,
  });
}
writeFileSync(
  fileURLToPath(new URL("../test/fixtures/epaper_parity.json", import.meta.url)),
  JSON.stringify(cases, null, 1) + "\n",
);
