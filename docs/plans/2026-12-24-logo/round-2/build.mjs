// Writes the page that compares the proposals: LOGO_CHROME=<chrome> node build.mjs out.html
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync, readdirSync, mkdtempSync, rmSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { icon, VARS } from "./frame.mjs";
const here = dirname(fileURLToPath(import.meta.url)), out = process.argv[2], tmp = mkdtempSync(join(tmpdir(), "logo-"));
if (!out || !process.env.LOGO_CHROME) throw new Error("usage: LOGO_CHROME=<chrome> node build.mjs out.html");
const WHO = { opus: "Opus 5.6", fable: "Fable 5.2, high", astra: "Astra 6.3, high" };
// The letters were drawn at random, so the page can be read without knowing who drew what.
const LETTERS = JSON.parse(readFileSync(join(here, "letters.json"), "utf8"));
const root = `<!doctype html><meta charset="utf-8"><style>:root{${Object.entries(VARS).map(([k, v]) => `--${k}:${v}`).join(";")}}body{margin:0}svg{display:block}</style>`;
const uri = (type, data) => `data:${type};base64,${Buffer.from(data).toString("base64")}`;
function png(logo, px) { const page = join(tmp, "i.html"), file = join(tmp, "i.png"); writeFileSync(page, root + icon(logo, px)); execFileSync(process.env.LOGO_CHROME, ["--headless", "--default-background-color=00000000", "--hide-scrollbars", `--window-size=${px},${px}`, `--screenshot=${file}`, `file://${page}`], { stdio: "ignore" }); return uri("image/png", readFileSync(file)); }
const imports = { frame: uri("text/javascript", readFileSync(join(here, "frame.mjs"))) }, logos = [];
for (const letter of Object.keys(LETTERS).sort()) { const who = LETTERS[letter], dir = join(here, "sets", who);
  for (const file of readdirSync(dir).filter((n) => n.endsWith(".mjs"))) { const code = readFileSync(join(dir, file), "utf8").replace(/from\s*["']\.\/(\w+)\.mjs["']/g, (_, n) => `from "${n === "frame" ? "frame" : who + "-" + n}"`);
    if (/\b(?:fetch|eval|Function|require|import)\s*\(|\b(?:document|window|process|globalThis|localStorage)\s*[.[]|XMLHttpRequest/.test(code)) throw new Error(`${who}/${file} reaches outside the drawing`);
    imports[`${who}-${file.slice(0, -4)}`] = uri("text/javascript", code); }
  for (const [n, name] of [[3, "header"]]) { const logo = (await import(join(dir, `${name}.mjs`))).default;
    logos.push({ id: letter + n, key: `${who}-${name}`, who: WHO[who], kind: "The header's mark", name: logo.name, idea: logo.idea, moves: logo.moves, px: Object.fromEntries([1024, 256, 128, 64, 32, 16].map((s) => [s, png(logo, s)])) }); } }
const today = uri("image/png", readFileSync(join(here, "today.png")));
const html = readFileSync(join(here, "page.html"), "utf8").replace("/*VARS*/", Object.entries(VARS).map(([k, v]) => `--${k}:${v}`).join(";")).replace("/*IMPORTS*/", JSON.stringify({ imports })).replace("/*LOGOS*/", () => JSON.stringify(logos).replace(/</g, "\\u003c")).replace("/*TODAY*/", today).replace("/*HEADER*/", uri("image/png", readFileSync(join(here, "refs/header-prompt.png"))));
writeFileSync(out, html); rmSync(tmp, { recursive: true }); console.log("written", out, Math.round(html.length / 1024), "KB");
