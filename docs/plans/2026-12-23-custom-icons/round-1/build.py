#!/usr/bin/env python3
"""Writes the six sets onto the Proposals tab of docs/design/design-system.html: python3 build.py out.html"""
import json, re, sys
from pathlib import Path
import icons
here = Path(__file__).resolve().parent
page = here.parents[2] / "design/design-system.html"
# The letters were drawn at random, so the sheet can be read without knowing who drew what.
LETTERS = json.loads((here / "letters.json").read_text())
WHO = {"opus": "Opus 5.6", "fable": "Fable 5.2", "astra": "Astra 6.3"}
def load(file, id, who):
    data = json.loads((here / "sets" / file).read_text()); wrong = icons.check(data)
    if wrong: sys.exit(f"{file}:\n" + "\n".join(wrong))
    return {"id": id, "who": who, "name": data["name"], "idea": data["idea"], "signs": data["signs"]}
sets = [load("today.json", "Today", "in the app now")] + [load(f"{LETTERS[a]}-{kind}.json", f"{a}{n}", WHO[LETTERS[a]])
        for n, kind in ((1, "lying"), (2, "standing")) for a in sorted(LETTERS)]
forms = (here.parents[1] / "2026-12-22-design-choices/picked/forms.html").read_text()
claude = re.search(r'<symbol id="claude"[^>]*>(.*?)</symbol>', forms, re.S).group(1)
js = lambda v: json.dumps(v, ensure_ascii=False).replace("</", "<\\/")
part = (here / "proposal.html").read_text().replace("/*SETS*/[]", js(sets)).replace("/*CLAUDE*/''", js(claude))
html = page.read_text()
old = re.compile(r"    <!-- stack-signs:begin.*?<!-- stack-signs:end -->\n", re.S)
html = old.sub("", html)
html = html.replace('      <p class="no-proposals">No open proposals.</p>\n', "")
tab = html.index('<section id="proposals"'); end = html.index("  </section>", tab)
html = html[:end] + part + html[end:]
out = Path(sys.argv[1]) if len(sys.argv) > 1 else sys.exit("usage: python3 build.py out.html")
out.write_text(html); print("written", out, len(part) // 1024, "KB")
