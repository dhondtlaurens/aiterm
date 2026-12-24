// Renders icon.mjs as the app's icon: LOGO_CHROME=<a Chromium> node render.mjs <out.icns>
// Every size is drawn for itself, on whole pixels, and carries the sRGB profile, so a wide-gamut screen shows the same colours.
import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { icon, VARS } from "./round-3/sets/sunk/frame.mjs";
import logo from "./icon.mjs";
// No 16 and 32 px pictures: macOS 27 puts a grey frame around those, and scales the 64 px one down without.
const SIZES = [[32, 2], [128, 1], [128, 2], [256, 1], [256, 2], [512, 1], [512, 2]];
const out = process.argv[2], chrome = process.env.LOGO_CHROME;
if (!out || !chrome) throw new Error("usage: LOGO_CHROME=<a Chromium> node render.mjs <out.icns>");
const tmp = mkdtempSync(join(tmpdir(), "icon-")), set = join(tmp, "AiTerm.iconset"), page = join(tmp, "icon.html");
const style = `:root{${Object.entries(VARS).map(([k, v]) => `--${k}:${v}`).join(";")}}body{margin:0}svg{display:block}`;
mkdirSync(set);
try {
  for (const [points, scale] of SIZES) {
    const px = points * scale, file = join(set, `icon_${points}x${points}${scale === 2 ? "@2x" : ""}.png`);
    writeFileSync(page, `<!doctype html><meta charset="utf-8"><style>${style}</style>${icon(logo, px)}`);
    execFileSync(chrome, ["--headless", "--force-color-profile=srgb", "--force-device-scale-factor=1", "--default-background-color=00000000", "--hide-scrollbars", `--window-size=${px},${px}`, `--screenshot=${file}`, `file://${page}`], { stdio: "ignore" });
    execFileSync("sips", ["--embedProfile", "/System/Library/ColorSync/Profiles/sRGB Profile.icc", file], { stdio: "ignore" });
  }
  execFileSync("iconutil", ["-c", "icns", "-o", resolve(out), set]);
} finally { rmSync(tmp, { recursive: true }); }
console.log("written", out);
