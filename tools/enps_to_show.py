r"""Turns archived ENPS rundowns into show files that the show builder opens (Open a saved show...).

An ENPS archive month folder holds one XML file per rundown, whose <Sequence> lists its rows in order, and a folder
R_<rundown GUID> with one XML file per row (title "SLUG-SEGMENT", the script in <ENPSText>, anchor, times, break, float).

Usage: python enps_to_show.py <output folder> <rundown .XML file or a folder of them> ...
Nothing is written next to the input, which may be the archive itself: it is only read.
Show files hold real scripts: keep the output off OneDrive and out of the public repository.
"""
import datetime, html, json, os, re, sys
import xml.etree.ElementTree as ET

NAMES = {"EARLY SUNRISE": "Early Sunrise 5am", "SUNRISE": "Sunrise 6am", "SUNRISE CUT-INS": "Sunrise cut-ins",
         "7AM STREAMING SHOW": "7am Streaming Show", "FIRST NEWS AT 4": "First News at 4", "KWES 5 PM": "5pm",
         "KWES 6 PM": "6pm", "KWES 6:30 PM": "6:30pm", "KWES 10 PM": "10pm"}
GUID = re.compile(r"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}", re.I)


def central(utc):   # US Central time: daylight time from the 2nd Sunday of March to the 1st Sunday of November
    def sunday(month, n):
        d = datetime.datetime(utc.year, month, 1)
        return d + datetime.timedelta(days=(6 - d.weekday()) % 7 + 7 * (n - 1))
    daylight = sunday(3, 2) + datetime.timedelta(hours=8) <= utc < sunday(11, 1) + datetime.timedelta(hours=7)
    return utc - datetime.timedelta(hours=5 if daylight else 6)


def read(path):
    root = ET.parse(path).getroot()
    found = root.find("ENPSObjectProperties")
    props = {e.tag: (e.text or "").strip() for e in (found if found is not None else [])}
    return (root.findtext("ENPSTitle") or "").strip(), root.findtext("ENPSText") or "", props


def script_of(body):
    """ENPS keeps the script as HTML. Graphics and video (MOS) and the story settings are dropped; cues stay."""
    mos = re.compile(r"\[?\s*<mos>.*?</\s*mos>\s*\]?", re.S | re.I)   # a MOS item, sometimes as tags, sometimes as escaped text
    text = re.sub(r"<br\s*/?>|</p>|</div>", "\n", mos.sub("", body), flags=re.I)
    text = mos.sub("", html.unescape(re.sub(r"<[^>]+>", "", text)))
    text = re.sub(r"\[(?:Anchor|ReadRate)\s*:[^\]]*\]", "", text, flags=re.I)
    text = re.sub(r"~C(\d{1,3})~", lambda m: chr(int(m.group(1))), text)   # ENPS writes a tab as ~C9~, a line break as ~C13~~C10~
    lines = (re.sub(r"[ \t ​]+", " ", line).strip() for line in text.replace("\r", "").split("\n"))
    text = "\n".join(line for line in lines if line)
    # <angle brackets> mark what is not read on air, such as a package script. ENPS ends one left open at the end of the story.
    if text.rfind("<") > text.rfind(">"): text += " >"
    return text


def spoken(script):
    return re.sub(r"\{[^}]*\}|\[[^\]]*\]|<[^>]*>", " ", script).split()


def clock(seconds):
    return "%d:%02d" % divmod(int(seconds), 60)


def number(props, name):
    try: return int(float(props.get(name) or 0))
    except ValueError: return 0


def convert(rundown_file):
    title, _, props = read(rundown_file)
    guid = props["GUID"]
    folder = os.path.join(os.path.dirname(rundown_file), "R_" + guid)
    rows = {}
    for name in os.listdir(folder):
        found = GUID.search(name)
        if found and name.upper().endswith(".XML"): rows[found.group(0).upper()] = os.path.join(folder, name)
    order = [g.upper() for g in props.get("Sequence", "").split("~C16~") if GUID.fullmatch(g.strip())]
    floating = {g.upper() for g in props.get("Floaters", "").split("~C16~") if GUID.fullmatch(g.strip())}

    blocks, block, missing, words, enps_words = [], [], 0, 0, 0
    for g in order:
        if g not in rows: missing += 1; continue
        row_title, body, row = read(rows[g])
        slug, _, segment = row_title.rpartition("-") if "-" in row_title else (row_title, "", "")
        script = script_of(body)
        said = len(spoken(script)); words += said; enps_words += number(row, "ScriptWordCount")
        estimate, read_time = number(row, "Estimated"), number(row, "ReadTime")
        is_break = row.get("Break") not in (None, "", "0") or segment.strip().upper() == "BREAK"
        # A typed time only where ENPS had more than the reading time: video, packages, breaks, weather hits.
        time = clock(estimate) if estimate and (not said or estimate > read_time + 2) else ""
        notes = "; ".join(x for x in (row.get("Shot") and "SHOT " + row["Shot"], row.get("Camera") and "CAM " + row["Camera"]) if x)
        block.append(dict(id="e" + g.replace("-", "").lower()[:13], slug=(slug or row_title).strip()[:120],
                          format=(segment.strip() or ("BREAK" if is_break else ""))[:30], talent=row.get("ANCHOR", "")[:60],
                          time=time, hit="", notes=notes[:300], script=script, page="",
                          skip=g in floating or row.get("Float") not in (None, "", "0"), pos=len(block) + 1))
        if is_break: blocks.append(block); block = []
    if block: blocks.append(block)

    start = central(datetime.datetime.strptime(props["StartTime"], "%Y%m%dT%H%M%SZ"))
    length = [int(x) for x in props.get("RundownDuration", "0").split(":")]
    seconds = sum(v * 60 ** i for i, v in enumerate(reversed(length)))
    stop = start + datetime.timedelta(seconds=seconds)
    day = f"{start:%a %b} {start.day} {start.year}"
    show = dict(kind="show", id="e" + guid.replace("-", "").lower()[:13],
                name=f"{NAMES.get(title.upper(), title)} - {day}", saved=0,
                onAir=f"{start:%H:%M:%S}" if start.second else f"{start:%H:%M}", offAir=f"{stop:%H:%M}" if seconds else "",
                frozen=False, live=None, blocks=blocks)
    return show, dict(rows=len(order), missing=missing, words=words, enps_words=enps_words, start=start)


def main(out, inputs):
    os.makedirs(out, exist_ok=True)
    files = []
    for p in inputs:
        if os.path.isdir(p): files += [os.path.join(p, n) for n in sorted(os.listdir(p)) if n.upper().endswith(".XML")]
        else: files.append(p)
    for f in files:
        try:
            if read(f)[2].get("Type") != "2": continue
            show, info = convert(f)
        except (ET.ParseError, KeyError, FileNotFoundError) as problem:
            print(f"SKIPPED {os.path.basename(f)}: {problem!r}"); continue
        name = f"{info['start']:%Y-%m-%d %H%M} {re.sub(r'[\\/:*?\"<>|]+', '-', show['name'].split(' - ')[0])}.show.json"
        with open(os.path.join(out, name), "w", encoding="utf-8") as w: json.dump(show, w, ensure_ascii=False, indent=1)
        stories = [s for b in show["blocks"] for s in b]
        print(f"{name:44} blocks {len(show['blocks']):2}  rows {len(stories):3}/{info['rows']:3}  scripts {sum(bool(s['script']) for s in stories):3}"
              f"  words {info['words']:5} (ENPS {info['enps_words']:5})  floated {sum(s['skip'] for s in stories):2}")


if __name__ == "__main__":
    if len(sys.argv) < 3: sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2:])
