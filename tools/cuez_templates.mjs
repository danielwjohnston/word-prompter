// Turns Cuez episode templates into the TEMPLATES block of Show.html.
//   node tools/cuez_templates.mjs cuez-templates.json
// The JSON comes from tools/cuez_export.js, run on the Cuez templates in a signed-in browser.
// Each Cuez part becomes a block and each item a story. Items that float in Cuez are skipped here.
// Producer and switcher rows are left out. Pre-show items and floating parts go into one last block, all skipped.
import fs from "node:fs";
import path from "node:path";

const [source] = process.argv.slice(2);
if (!source) { console.error("Give the JSON exported from Cuez."); process.exit(1); }
const cuez = JSON.parse(fs.readFileSync(source, "utf8"));
const page = path.join(path.dirname(new URL(import.meta.url).pathname.replace(/^\/(\w:)/, "$1")), "..", "Show.html");

// What Show.html calls each layout, and the Cuez template it comes from. "parts" keeps only those parts, in that order.
const LAYOUTS = [
  ["Early Sunrise 5am", "KWES EARLY SUNRISE 5A"],
  ["Sunrise 6am", "KWES SUNRISE 6A"],
  ["7am Streaming Show", "KWES SUNRISE STREAMING 7A"],
  ["7:26am cut-in", "MORNING CUTTIN 7:26AM"],
  ["7:56am cut-in", "MORNING CUTTIN 7:56AM"],
  ["8am and noon cut-ins", "KWES MORNING CUTINS TEMPLATE", ["8:26 CUTIN", "8:56 CUTIN", "NOON CUTIN PT1", "NOON CUTIN PT2"]],
  ["Weather cut-ins", "KWES MORNING CUTINS TEMPLATE", ["WX CUTINS"]],
  ["First News at 4", "KWES 4PM"],
  ["5pm", "KWES 5PM"],
  ["6pm", "KWES 6PM"],
  ["6:30pm", "KWES 630PM"],
  ["10pm", "KWES 10PM"],
  ["Saturday 6pm", "KWES SAT 6PM"],
  ["Weekend 10pm", "KWES WEEKEND 10PM"],
];
const PRODUCTION = /^(SHOW PRODUCER:?|PCR PRODUCER:?|PRESHOW CONFIG|MASTER CONFIG|PRE SHOW BLACK)$/i;
const clean = text => String(text || "").replace(/[ \t]{2,}/g, " ").replace(/[ \t]+$/gm, "").trim();

function story(s, skip) {
  // [slug, format, talent, script, notes, skip], with the empty ones at the end left off.
  const notes = clean(s.notes).split("\n").filter(line => line && !line.startsWith("Cuez:")).join("\n");
  const row = [clean(s.slug), clean(s.format), clean(s.talent), clean(s.script), notes, skip || s.skip === true ? 1 : 0];
  while (row.length && !row.at(-1)) row.pop();
  return row;
}

const out = {};
for (const [name, title, only] of LAYOUTS) {
  const t = cuez[title];
  if (!t) throw new Error(`${title} is not in ${source}`);
  const parts = only ? only.map(p => t.parts.find(x => x.part === p) || (() => { throw new Error(`${title} has no ${p}`); })()) : t.parts;
  const blocks = [], extra = [];
  for (const p of parts) {
    const stories = p.stories.filter(s => !PRODUCTION.test(clean(s.slug)));
    const aside = p.floating || /^PRE SHOW/i.test(p.part);
    if (aside) extra.push(...stories.filter(s => s.slug || s.script).map(s => story(s, true)));
    else if (stories.length) blocks.push(stories.map(s => story(s)));
  }
  if (extra.length) blocks.push(extra);
  out[name] = blocks;
}

const json = JSON.stringify(out).replace(/\],\[/g, "],\n  [").replace(/^\{/, "{\n  ").replace(/\}$/, "\n}");
const block = `// ---------- Cuez templates ----------\n// Made by tools/cuez_templates.mjs from the station's Cuez episode templates. Each story is [slug, format, talent, script, notes, skip].\nconst TEMPLATES = ${json};\n// ---------- End of Cuez templates ----------`;
const html = fs.readFileSync(page, "utf8");
const at = /\/\/ ---------- Cuez templates ----------[\s\S]*?\/\/ ---------- End of Cuez templates ----------/;
if (!at.test(html)) throw new Error("Show.html has no Cuez templates block to replace.");
fs.writeFileSync(page, html.replace(at, () => block));
for (const [name, blocks] of Object.entries(out)) {
  const all = blocks.flat();
  console.log(`${name}: ${blocks.length} blocks, ${all.length} stories, ${all.filter(s => s[5]).length} skipped`);
}
