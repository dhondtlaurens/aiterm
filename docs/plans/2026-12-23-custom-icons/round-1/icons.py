"""Shared by the drawers' tool and the renderer: what a set may hold."""
import json, re, xml.etree.ElementTree as ET
SIGNS = "branch merge prompt done signal clock agents folder archive chat plug panels backpack divider shield".split()
TOKENS = {"text":"#ECEDEF","muted":"#A1A4AC","tertiary":"#6E717A","control-active":"#383A41","button":"#2F3137","menu":"#2A2C31",
 "surface-raised":"#26272C","surface":"#1E1F23","sidebar":"#17181B","field":"#141518","sidebar-footer":"#131416",
 "border":"rgba(255,255,255,.07)","border-strong":"rgba(255,255,255,.12)","keycap-fill":"rgba(255,255,255,.22)",
 "keycap-stroke":"rgba(255,255,255,.16)","on-accent":"#FFFFFF"}
GRADIENTS = ["g-face","g-lip"]
TAGS = "g path circle ellipse line polyline polygon rect".split()
ATTRS = set("d cx cy r rx ry x y x1 y1 x2 y2 width height points transform fill stroke opacity fill-opacity stroke-opacity stroke-width "
            "stroke-linecap stroke-linejoin stroke-dasharray stroke-miterlimit fill-rule".split())
PAINT = re.compile(r"none|var\(--(%s)\)|url\(#(%s)\)" % ("|".join(TOKENS), "|".join(GRADIENTS)))
def check(data):
    out = []
    for key in ("name", "idea"):
        if not isinstance(data.get(key), str) or not data[key].strip(): out.append(f"'{key}' is missing")
    signs = data.get("signs") or {}
    out += [f"sign missing: {s}" for s in SIGNS if s not in signs] + [f"unknown sign: {s}" for s in signs if s not in SIGNS]
    for name, layers in signs.items():
        if not isinstance(layers, dict) or not layers or set(layers) - {"face", "canvas"}:
            out.append(f"{name}: an object with 'face' and/or 'canvas'"); continue
        for layer, text in layers.items():
            try: root = ET.fromstring(f"<g>{text}</g>")
            except ET.ParseError as e: out.append(f"{name}.{layer}: not valid XML, {e}"); continue
            for el in list(root.iter())[1:]:
                if el.tag not in TAGS: out.append(f"{name}.{layer}: <{el.tag}> is not allowed")
                for k, v in el.attrib.items():
                    if k not in ATTRS: out.append(f"{name}.{layer}: attribute {k} is not allowed")
                    if k in ("fill", "stroke") and not PAINT.fullmatch(v): out.append(f"{name}.{layer}: {k}={v!r} is not a token")
                    if k not in ("fill", "stroke") and re.search(r"url|:|&", v): out.append(f"{name}.{layer}: {k}={v!r} is not allowed")
    return sorted(set(out), key=out.index)
