// Keeps a station's shared shows in WinPlus-IP's Shared Directory folder, without a browser open.
// It reads the shows the way the show builder does, and writes the same files as its "WinPlus-IP Shared Directory" option.
//
//   node winplus-sync.mjs sign-in     once: asks for the email and password of an account at the station
//   node winplus-sync.mjs             keeps today's and tomorrow's shows up to date until stopped (Ctrl+C)
//
// Options: --folder C:\WordPrompter\Rundowns   --station KWES   --days 2 (today and tomorrow)
// The password is never stored, only the sign-in that Supabase gives back, in %LOCALAPPDATA%\WordPrompter.
import fs from "node:fs/promises";
import fsSync from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import readline from "node:readline";

const SERVER = "https://ukpoitzlguieopdhszxe.supabase.co", SERVER_KEY = "sb_publishable_JlQ_caS9W_Qeggc-pDIlRQ_6vHe5Q7Y";
const args = process.argv.slice(2);
const option = (name, fallback) => { const i = args.indexOf("--" + name); return i >= 0 && args[i + 1] ? args[i + 1] : fallback; };
const FOLDER = option("folder", "C:\\WordPrompter\\Rundowns");
const STATION = option("station", "KWES").toUpperCase();
const DAYS = Math.max(1, +option("days", 2) || 2);
const HOME = path.join(process.env.LOCALAPPDATA || path.join(process.env.HOME || ".", ".local"), "WordPrompter");
const SIGN_IN = path.join(HOME, "winplus-sync.json"), LOG = path.join(HOME, "winplus-sync.log");

const stamp = () => new Date().toLocaleString("en-US", { hour12: false });
async function log(text) {
  const line = `${stamp()}  ${text}`;
  console.log(line);
  await fs.appendFile(LOG, line + "\r\n").catch(() => {});
}
const sleep = ms => new Promise(r => setTimeout(r, ms));

// ---------- Signing in ----------
async function ask(pathname, body, token) {
  const reply = await fetch(SERVER + pathname, { method: "POST", signal: AbortSignal.timeout(15000), body: JSON.stringify(body || {}),
    headers: { apikey: SERVER_KEY, "Content-Type": "application/json", ...(token && { Authorization: "Bearer " + token }) } });
  const data = await reply.json().catch(() => null);
  if (!reply.ok) throw Object.assign(new Error(data?.message || data?.msg || data?.error_description || `HTTP ${reply.status}`), { status: reply.status });
  return data;
}
let session = null;
async function keep(data) {
  session = { token: data.access_token, refresh: data.refresh_token, email: data.user.email, until: Date.now() + data.expires_in * 1000 };
  await fs.mkdir(HOME, { recursive: true });
  // A refresh token works once, so the new one is written before it is needed.
  const temp = SIGN_IN + ".tmp";
  await fs.writeFile(temp, JSON.stringify({ refresh: session.refresh, email: session.email }));
  await fs.rename(temp, SIGN_IN);
}
async function token() {
  if (session && session.until - Date.now() > 60000) return session.token;
  // The file has the newest refresh token, even if it changed since this copy read it.
  const saved = JSON.parse(await fs.readFile(SIGN_IN, "utf8").catch(() => "null")) || session;
  if (!saved?.refresh) throw Object.assign(new Error("Not signed in. Run: node winplus-sync.mjs sign-in"), { status: 401 });
  await keep(await ask("/auth/v1/token?grant_type=refresh_token", { refresh_token: saved.refresh }));
  return session.token;
}
const call = async (name, body) => ask("/rest/v1/rpc/" + name, body, await token());

function hiddenQuestion(prompt) {
  return new Promise(resolve => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: true });
    rl._writeToOutput = text => { if (text.includes(prompt)) process.stdout.write(text); };
    rl.question(prompt, answer => { rl.close(); process.stdout.write("\n"); resolve(answer); });
  });
}
async function signIn() {
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  const email = (await new Promise(r => rl.question("Email of an account at " + STATION + ": ", r))).trim();
  rl.close();
  const password = await hiddenQuestion("Password (not shown): ");
  await keep(await ask("/auth/v1/token?grant_type=password", { email, password }));
  const me = await call("my_account");
  if (!me.stations.includes(STATION)) console.log(`Signed in, but ${email} is not at ${STATION}. Ask an admin to add it, or it will see no shows.`);
  else console.log(`Signed in as ${email}. Now run: node winplus-sync.mjs`);
}

// ---------- A show, as the show builder keeps it ----------
const FIELDS = ["slug", "format", "talent", "time", "hit", "notes", "script"];
const CUES = ["TAKE VO", "WIPE VO", "TAKE SOT", "VO CONT", "TAKE PKG", "TAKE LIVE", "BACK ON CAM"];
const CUE = /\[[^[\]]*\]|\{[^{}]*\}|<(?![ \t]*[=+-]?\d)[^<>]*>/g;
const letterOf = b => String.fromCharCode(65 + b);
const text = x => typeof x === "string" ? x : "";

function showFrom(state) {
  const info = state.info || {};
  const live = [...state.stories.values()].filter(s => !s.gone);
  const blocks = Array.from({ length: Math.min(26, Math.max(info.blocks | 0, 1, ...live.map(s => s.block + 1))) }, () => []);
  for (const s of live) blocks[Math.min(25, Math.max(0, s.block | 0))].push({ id: s.id, pos: +s.pos || 0, ...Object.fromEntries(FIELDS.map(f => [f, text(s.data?.[f])])),
    page: text(s.data?.page), skip: s.data?.skip === true });
  for (const block of blocks) block.sort((a, b) => a.pos - b.pos || (a.id < b.id ? -1 : 1));
  return { id: state.id, name: text(info.name) || "Show", onAir: text(info.onAir), offAir: text(info.offAir), frozen: info.frozen === true, blocks };
}
// The same page numbers as the show builder: a block that starts with the open or the weather starts at 0.
const pageOf = (show, b, i) => show.frozen && show.blocks[b][i].page || letterOf(b) + (i + (/^(OPEN|WX)$/i.test(show.blocks[b][0].format.trim()) ? 0 : 1));

function winPlusBlocks(story) {
  const blocks = [];
  const add = (type, value) => {
    for (const line of value.split(/\r\n|[\r\n\u0085\u2028\u2029]/)) { const t = line.trim(); if (t) blocks.push({ type, text: t }); }
  };
  const script = story.script || "";
  // The talent as a presenter cue, unless the script already starts with it, as Cuez scripts do ({***TRACEE***}).
  const opens = script.trimStart().match(/^\{\**([^{}*]*?)\**\}/)?.[1].trim().toUpperCase();
  if (story.talent && script.trim() && opens !== story.talent.trim().toUpperCase()) add(2, story.talent);
  let from = 0;
  for (const match of script.matchAll(CUE)) {
    const token = match[0], mark = token[0];
    let cue = token.slice(1, -1).trim();
    if (mark === "{") cue = cue.replace(/^\*+|\*+$/g, "").trim();
    if (!cue) continue;
    let type = 4;
    if (mark === "<") type = 5;
    if (mark === "{") {
      if (/^(?:TAKE\s+)?(?:SOT|PKG|PACKAGE)\b/i.test(cue)) type = 5;
      else if (!CUES.includes(cue.toUpperCase()) && !/^(?:TAKE|WIPE|CAM(?:ERA)?|VO|BACK ON CAM)\b/i.test(cue)) type = 2;
    }
    add(3, script.slice(from, match.index));
    add(type, cue);
    from = match.index + token.length;
  }
  add(3, script.slice(from));
  return blocks;
}
function snapshot(show) {
  const stories = [];
  show.blocks.forEach((block, b) => block.forEach((story, i) => {
    if (!story.skip && (story.slug.trim() || story.script.trim()))
      stories.push({ id: story.id, page: pageOf(show, b, i), slug: story.slug.trim() || "(no slug)", blocks: winPlusBlocks(story) });
  }));
  return { id: show.id, name: show.name, onAir: show.onAir, offAir: show.offAir, stories };
}

// ---------- Writing the Shared Directory (as Show.html's publishSharedDirectory) ----------
const field = value => String(value ?? "").replace(/[\t\r\n\u2028\u2029]+/g, " ").trim();
const hash = value => crypto.createHash("sha256").update(value, "utf8").digest("hex");
function times(day, onAir, offAir) {
  const date = new Date(day + "T00:00:00Z");
  const seconds = t => { const [h, m, s = 0] = t.split(":").map(Number); return 3600 * h + 60 * m + s; };
  const format = offset => {
    const d = new Date(date.getTime() + offset * 1000), h = d.getUTCHours();
    return `${d.getUTCMonth() + 1}/${d.getUTCDate()}/${d.getUTCFullYear()} ${h % 12 || 12}:${String(d.getUTCMinutes()).padStart(2, "0")}:${String(d.getUTCSeconds()).padStart(2, "0")} ${h < 12 ? "AM" : "PM"}`;
  };
  const start = seconds(onAir || "00:00"), end = offAir ? seconds(offAir) : start;
  return [format(start), format(end + (onAir && offAir && end <= start ? 86400 : 0))];
}
function storyFile(blocks) {
  const lines = blocks.flatMap(({ type, text: t }) => String(t).split(/\r\n|[\r\n\u2028\u2029]/).map(line => {
    if (+type === 5) return "<" + line.replace(/[<>]/g, "") + ">";
    if (+type === 2 || +type === 4) return "[" + line.replace(/[\[\]]/g, "") + "]";
    return line;
  }));
  return lines.length ? lines.join("\r\n") + "\r\n" : "";
}
const read = file => fs.readFile(file, "utf8").catch(e => { if (e.code === "ENOENT") return null; throw e; });
async function write(file, contents) {   // whole, or not at all: WinPlus-IP never sees half a file
  const temp = path.join(path.dirname(file), ".word-prompter-" + crypto.randomUUID() + ".tmp");
  await fs.writeFile(temp, contents, "utf8");
  await fs.rename(temp, file);
}

async function publish(root, show, airDate) {
  const base = "WP" + hash(show.id).slice(0, 16), indexName = base + ".DAT", folder = path.join(root, base), marker = path.join(folder, ".word-prompter.json");
  const when = times(airDate, show.onAir, show.offAir);
  const entries = show.stories.map(story => {
    const body = storyFile(story.blocks);
    return { id: "S" + hash(story.id).slice(0, 16), source: story.id, page: field(story.page), slug: field(story.slug), body, hash: hash(body) };
  });
  if (new Set(entries.map(e => e.id)).size !== entries.length) throw new Error("Two stories have the same ID.");
  const indexText = await read(path.join(root, indexName));
  const indexHash = indexText === null ? null : hash(indexText);
  const markerText = await read(marker);
  let state;
  if (markerText) {
    state = JSON.parse(markerText);
    if (state.version !== 1 || state.show !== show.id || !state.stories || typeof state.stories !== "object") throw new Error("Another rundown owns its folder.");
    if (indexText && indexHash !== state.index && indexHash !== state.previous) throw new Error("Its .DAT index was edited outside Word Prompter.");
  } else {
    if (indexText !== null) throw new Error(`${indexName} already exists and is not Word Prompter's.`);
    const there = await fs.readdir(folder).catch(() => []);
    if (there.length) throw new Error(`The folder ${base} has other files in it.`);
    await fs.mkdir(folder, { recursive: true });
    state = { version: 1, show: show.id, index: null, previous: null, stories: {} };
  }
  const recover = state.index !== indexHash;
  const listed = new Map();
  for (const row of (indexText || "").split(/\r?\n/).slice(1)) { const [id, , revision] = row.split("\t"); if (id) listed.set(id, Number(revision)); }
  const files = new Set((await fs.readdir(folder)).map(n => n.toLowerCase()));
  const changed = [], lines = [[field(show.name), ...when].join("\t")];
  for (const entry of entries) {
    const prior = state.stories[entry.id], exists = files.has(entry.id.toLowerCase());
    if (prior && prior.source !== entry.source) throw new Error("Two story IDs resolve to the same file.");
    if (!prior && exists) throw new Error("A story file already uses this name.");
    const restore = prior && !exists && listed.get(entry.id) === prior.revision;
    const revision = prior ? prior.revision + (prior.hash !== entry.hash || restore ? 1 : 0) : 0;
    state.stories[entry.id] = { source: entry.source, hash: entry.hash, revision };
    lines.push([entry.id, entry.page, revision, entry.slug].join("\t"));
    if (!exists || !prior || prior.hash !== entry.hash || recover || !listed.has(entry.id)) changed.push(entry);
  }
  const index = lines.join("\r\n") + "\r\n", nextHash = hash(index);
  if (state.index !== nextHash) { state.previous = indexHash; state.index = nextHash; await write(marker, JSON.stringify(state)); }
  let wrote = 0;
  for (const entry of changed) {
    const file = path.join(folder, entry.id);
    if (recover && await read(file) === entry.body) continue;
    await write(file, entry.body);
    wrote++;
  }
  if (index !== indexText) await write(path.join(root, indexName), index);
  return { indexName, wrote, indexChanged: index !== indexText };
}

// Rundowns Word Prompter made whose air date is two days gone go to Old, so the newsroom list stays short. Nothing is deleted.
async function tidyOld(root) {
  const cutoff = new Date(); cutoff.setHours(0, 0, 0, 0); cutoff.setDate(cutoff.getDate() - 1);
  for (const name of await fs.readdir(root)) {
    const m = name.match(/^(WP[0-9a-f]{16})\.DAT$/i);
    if (!m || !await read(path.join(root, m[1], ".word-prompter.json"))) continue;
    const first = (await read(path.join(root, name)) || "").split(/\r?\n/)[0].split("\t")[1] || "";
    const day = first.match(/^(\d+)\/(\d+)\/(\d{4})/);
    if (!day || new Date(+day[3], +day[1] - 1, +day[2]) >= cutoff) continue;
    const old = path.join(root, "Old");
    await fs.mkdir(old, { recursive: true });
    await fs.rename(path.join(root, name), path.join(old, name));
    await fs.rename(path.join(root, m[1]), path.join(old, m[1])).catch(() => {});
    await log(`Moved old rundown ${name} (${first.trim()}) to Old.`);
  }
}

// ---------- Which shows, and keeping them current ----------
// The day at the end of a show's name, such as "6pm - Thu Dec 10", in the year nearest to now.
function dayIn(name) {
  const found = String(name).match(/ - \w{3} (\w{3} \d{1,2})(?: (\d{4}))?$/), year = new Date().getFullYear();
  if (!found) return null;
  const pick = found[2] ? [Date.parse(`${found[1]} ${found[2]}`)] : [year - 1, year, year + 1].map(y => Date.parse(`${found[1]} ${y}`));
  const best = pick.filter(Boolean).sort((a, b) => Math.abs(a - Date.now()) - Math.abs(b - Date.now()))[0];
  return best ? new Date(best) : null;
}
const isoDay = d => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
function wanted(list) {
  const today = new Date(); today.setHours(0, 0, 0, 0);
  const last = new Date(today); last.setDate(last.getDate() + DAYS - 1);
  return list.filter(s => !s.archived && s.station === STATION).map(s => ({ ...s, day: dayIn(s.name) }))
    .filter(s => s.day && s.day >= today && s.day <= last);
}

const shows = new Map();   // id -> { id, seq, info, stories: Map, airDate, published, problem }
async function follow(entry) {
  let state = shows.get(entry.id);
  if (!state) shows.set(entry.id, state = { id: entry.id, seq: 0, info: null, stories: new Map(), airDate: isoDay(entry.day), published: null, problem: "" });
  state.airDate = isoDay(entry.day);
  const reply = await call("sync_show", { p_show: entry.id, p_since: state.seq, p_at: "", p_changes: null });
  for (const s of reply.stories) state.stories.set(s.id, s);
  if (reply.info) state.info = reply.info.value;
  state.seq = reply.seq;
  const snap = snapshot(showFrom(state)), key = hash(JSON.stringify([snap, state.airDate]));
  if (key === state.published) return;
  try {
    const { indexName, wrote, indexChanged } = await publish(FOLDER, snap, state.airDate);
    if (state.problem) await log(`"${snap.name}" is updating again.`);
    if (wrote || indexChanged) await log(`${state.published ? "Updated" : "Wrote"} "${snap.name}" (${indexName}): ${snap.stories.length} stories, ${wrote} files written.`);
    state.published = key; state.problem = "";
  } catch (e) {
    if (state.problem !== e.message) await log(`Can't write "${snap.name}": ${e.message}`);
    state.problem = e.message;
  }
}

// Only one copy may run: two would share a sign-in that works once per refresh, and both would raise the same revisions.
const LOCK = path.join(HOME, "winplus-sync.lock");
async function onlyCopy() {
  for (let tries = 0; tries < 2; tries++) {
    try { await fs.writeFile(LOCK, String(process.pid), { flag: "wx" }); break; }
    catch (e) {
      if (e.code !== "EEXIST") throw e;
      const pid = +(await read(LOCK)) || 0;
      let alive = false;
      try { process.kill(pid, 0); alive = pid > 0; } catch {}
      if (alive) throw new Error(`The syncer is already running (process ${pid}). Close that window first.`);
      await fs.rm(LOCK, { force: true });
    }
  }
  process.on("exit", () => { try { fsSync.rmSync(LOCK, { force: true }); } catch {} });
  for (const signal of ["SIGINT", "SIGTERM", "SIGBREAK", "SIGHUP"]) process.on(signal, () => process.exit(0));
}

async function run() {
  await fs.mkdir(FOLDER, { recursive: true });
  await fs.mkdir(HOME, { recursive: true });
  await onlyCopy();
  await token();
  await log(`Signed in as ${session.email}. Keeping ${STATION}'s shows for the next ${DAYS} day(s) in ${FOLDER}.`);
  let list = [], listedAt = 0, tidiedAt = 0, down = "";
  for (;;) {
    try {
      if (Date.now() - listedAt > 30000) {
        const before = new Set(list.map(s => s.id));
        list = wanted(await call("list_shows"));
        listedAt = Date.now();
        for (const s of list) if (!before.has(s.id)) await log(`Following "${s.name}".`);
        for (const id of before) if (!list.some(s => s.id === id)) { shows.delete(id); await log(`Stopped following a show (archived, or out of the ${DAYS}-day window).`); }
      }
      if (Date.now() - tidiedAt > 3600000) { await tidyOld(FOLDER); tidiedAt = Date.now(); }
      for (const entry of list) await follow(entry);
      if (down) { await log("Connected again."); down = ""; }
    } catch (e) {
      const why = e.status === 401 || e.status === 400 ? `Sign-in failed (${e.message}). Run: node winplus-sync.mjs sign-in` : e.status ? e.message : `Can't reach the shared shows (${e.cause?.code || e.message}).`;
      if (why !== down) await log(why + " Retrying.");
      down = why;
      if (e.status === 400 || e.status === 401) { session = null; await sleep(60000); continue; }
      await sleep(10000);
      continue;
    }
    await sleep(2000);
  }
}

export { showFrom, snapshot, publish, dayIn, wanted, call };
if (import.meta.main) {
  if (args[0] === "sign-in") signIn().catch(e => { console.error("Sign-in failed: " + e.message); process.exit(1); });
  else run().catch(async e => { await log("Stopped: " + e.message); process.exit(1); });
}
