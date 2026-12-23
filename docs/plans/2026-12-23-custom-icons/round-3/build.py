#!/usr/bin/env python3
"""Writes the picked glass set, before and after its refinement, onto the Proposals tab of docs/design/design-system.html: python3 build.py out.html"""
import re, sys
from pathlib import Path
here = Path(__file__).resolve().parent
page = next(p for p in here.parents if (p / "docs/design").is_dir()) / "docs/design/design-system.html"
SETS = {"before": "E, as you picked it", "now": "E, refined"}
def module(path, result):
    """An ES module as one expression: its imports become the two shared objects, its default export (or named ones) the result."""
    t = path.read_text()
    t = re.sub(r'^import \* as (\w+) from "\./(\w+)\.mjs";?', lambda m: f"const {m[1]} = KIT_{m[2].upper()};", t, flags=re.M)
    t = re.sub(r'^import (\{[^}]*\}) from "\./(\w+)\.mjs";?', lambda m: f"const {m[1].replace(' as ', ': ')} = KIT_{m[2].upper()};", t, flags=re.M)
    names = re.findall(r"^export (?:const|function) (\w+)", t, flags=re.M)
    t = re.sub(r"^export default ", "const __set = ", t, flags=re.M); t = re.sub(r"^export ", "", t, flags=re.M)
    if re.search(r"^import |\b(?:fetch|eval|Function|import|require)\s*\(|\b(?:document|window|process|globalThis|self|localStorage)\s*[.\[]|XMLHttpRequest", t, flags=re.M): sys.exit(f"{path}: reaches outside the drawing")
    return f"(function () {{\n{t}\nreturn {'__set' if result == 'default' else '{ ' + ', '.join(names) + ' }'};\n}})()"
code = f"const KIT_ENGINE = {module(here / 'engine.mjs', 'names')};\nconst ENGINE = KIT_ENGINE, KIT_LOGOS = {module(here / 'logos.mjs', 'names')};\nconst SETS = ["
code += ",\n".join(f"{{ id: '{k}', title: '{title}', set: {module(here / 'sets' / (k + '.mjs'), 'default')} }}" for k, title in SETS.items()) + "];"
part = (here / "proposal.html").read_text().replace("/*CODE*/", code.replace("</script", "<\\/script"))
html = page.read_text()
html = re.sub(r"    <!-- stack-signs:begin.*?<!-- stack-signs:end -->\n", "", html, flags=re.S).replace('      <p class="no-proposals">No open proposals.</p>\n', "")
end = html.index("  </section>", html.index('<section id="proposals"'))
out = Path(sys.argv[1]) if len(sys.argv) > 1 else sys.exit("usage: python3 build.py out.html")
out.write_text(html[:end] + part + html[end:]); print("written", out, len(part) // 1024, "KB")
