// Copies the open Cuez episode template, for tools/cuez_templates.mjs.
// In Cuez, open a template (Templates, then its name), press F12, choose Console, paste all of this and press Enter.
// Do it for each template the show builder uses (see LAYOUTS in tools/cuez_templates.mjs). Each one is kept in this browser.
// When all are done, run  cuezDownload()  in the Console to save cuez-templates.json.
(() => {
  const s = document.querySelector("#q-app").__vue_app__.config.globalProperties.$store, g = s.getters;
  const ep = s.state.episode.episodes[s.state.episode.currentId];
  if (!ep?.is_blueprint) { console.warn("Open a template first: Templates, then its name."); return; }
  const items = g["episode/item/items"], parts = g["episode/part/parts"], byPart = g["episode/item/orderedItemIdsByPart"];
  const ctxs = g["episode/context/contexts"], instances = g["episode/blockInstance/blockInstances"], blocks = g["episode/block/blocks"];
  const templateOf = Object.fromEntries(g["episode/template/blockTemplate/blockTemplates"].map(t => [t.identifier, t]));
  const columnOf = Object.fromEntries(s.state.episode.template.column.columns.map(c => [c.identifier, c.title]));
  const text = h => {
    if (!h) return "";
    if (typeof h === "object") h = h.html ?? h.text ?? h.value ?? "";
    const d = document.createElement("div");
    d.innerHTML = String(h).replace(/<\/p>|<br\s*\/?>/gi, "\n");
    return d.textContent.replace(/ /g, " ").replace(/\n{3,}/g, "\n\n").trim();
  };
  const column = (item, name) => {
    for (const [k, v] of Object.entries(ctxs[item.context]?.content || {})) if (columnOf[k] === name) return text(v.value);
    return "";
  };
  const out = [];
  for (const pid of g["episode/part/orderedPartIds"]) {
    const stories = (byPart[pid] || []).map(id => items[id]).filter(Boolean).map(item => {
      const script = [];
      for (const id of item.block_instances || []) {
        const block = blocks[instances[id]?.block_id], t = templateOf[block?.block_template_identifier];
        if (t?.type !== "text") continue;   // cues (camera, clip, lower thirds) stay in Cuez
        const body = Object.values(block.content || {}).map(v => text(v?.value)).filter(Boolean).join("\n");
        if (body) script.push(body);
      }
      return { skip: item.is_floating === true, slug: item.title || "", format: column(item, "Shot"), talent: column(item, "Anchor"),
        notes: column(item, "Producer Notes"), script: script.join("\n\n") };
    });
    out.push({ part: parts[pid].title, floating: !!parts[pid].is_floating, stories });
  }
  const all = JSON.parse(localStorage.getItem("wordPrompterCuez") || "{}");
  all[ep.title] = { title: ep.title, parts: out };
  localStorage.setItem("wordPrompterCuez", JSON.stringify(all));
  console.log(`Copied "${ep.title}". ${Object.keys(all).length} templates so far: ${Object.keys(all).join(", ")}`);
  window.cuezDownload = () => {
    const link = document.createElement("a");
    link.href = URL.createObjectURL(new Blob([localStorage.getItem("wordPrompterCuez")], { type: "application/json" }));
    link.download = "cuez-templates.json";
    link.click();
  };
})();
