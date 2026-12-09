r"""Lists the rundowns in one month folder of an ENPS archive, with their air time in Central time.
Usage: python enps_list.py <month folder, e.g. \\<server>\F\<server>\S_ARCHIVE\P_<group>\202605>"""
import datetime, os, re, sys

def central(utc):   # US Central time, with daylight time from the 2nd Sunday of March to the 1st Sunday of November
    def sunday(year, month, n):
        d = datetime.datetime(year, month, 1)
        return d + datetime.timedelta(days=(6 - d.weekday()) % 7 + 7 * (n - 1))
    start, end = sunday(utc.year, 3, 2) + datetime.timedelta(hours=8), sunday(utc.year, 11, 1) + datetime.timedelta(hours=7)
    return utc - datetime.timedelta(hours=5 if start <= utc < end else 6)

def field(text, name):
    m = re.search(rf"<{name}>(.*?)</{name}>", text, re.S)
    return m.group(1).strip() if m else ""

def rundowns(month):
    for name in sorted(os.listdir(month)):
        path = os.path.join(month, name)
        if not name.upper().endswith(".XML") or not os.path.isfile(path): continue
        text = open(path, encoding="utf-8", errors="replace").read()
        if field(text, "Type") != "2": continue
        start = field(text, "StartTime")
        if not start: continue
        utc = datetime.datetime.strptime(start, "%Y%m%dT%H%M%SZ")
        yield dict(file=path, title=field(text, "ENPSTitle"), guid=field(text, "GUID"), air=central(utc),
                   length=field(text, "RundownDuration"), stories=len([g for g in field(text, "Sequence").split("~C16~") if len(g) > 30]))

if __name__ == "__main__":
    for r in sorted(rundowns(sys.argv[1]), key=lambda r: r["air"]):
        print(f'{r["air"]:%a %Y-%m-%d %H:%M}  {r["title"]:28} {r["length"]:>6} {r["stories"]:3} rows  R_{r["guid"]}')
