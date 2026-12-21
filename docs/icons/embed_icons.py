"""Put Azure product icons (docs/icons/azure) into an SVG diagram, inline, so the diagram still shows them when GitHub
renders it as an image (an SVG shown through <img> cannot load other files).

  python docs/icons/embed_icons.py docs/architecture.svg

The diagram marks each place with an empty group: <g data-icon="logic-apps" transform="translate(x y)"/>, optionally
with data-size (default 24). This script fills those groups with <use> of a <symbol> it writes into <defs>, replacing
what an earlier run wrote, so it can run again after any edit. Ids inside each icon are renamed ic-<icon>-<n> to keep them unique.

The icons are Microsoft's Azure Architecture Icons (https://learn.microsoft.com/azure/architecture/icons/), which
Microsoft permits in architecture diagrams and documentation. Don't crop, recolor or distort them.
"""
import pathlib
import re
import sys

ICONS = pathlib.Path(__file__).resolve().parent / "azure"
START, END = "<!-- azure-icons:start -->", "<!-- azure-icons:end -->"


def symbol(name: str) -> str:
    svg = (ICONS / f"{name}.svg").read_text(encoding="utf-8")
    view_box = re.search(r'viewBox="([^"]+)"', svg).group(1)
    body = re.sub(r"^.*?<svg[^>]*>|</svg>\s*$", "", svg.strip(), flags=re.S)
    for i, old in enumerate(sorted(set(re.findall(r'id="([^"]+)"', body)))):
        new = f"ic-{name}-{i}"  # numbered, so two source ids can never end up the same
        body = body.replace(f'id="{old}"', f'id="{new}"').replace(f"url(#{old})", f"url(#{new})")
    return f'<symbol id="ic-{name}" viewBox="{view_box}">{body}</symbol>'


def main(path: str) -> None:
    p = pathlib.Path(path)
    s = p.read_text(encoding="utf-8")
    s = re.sub(re.escape(START) + ".*?" + re.escape(END) + r"\n?", "", s, flags=re.S)
    names = sorted(set(re.findall(r'data-icon="([a-z0-9-]+)"', s)))

    def fill(m: re.Match) -> str:
        attrs = m.group(1)
        name = re.search(r'data-icon="([a-z0-9-]+)"', attrs).group(1)
        size = (re.search(r'data-size="([0-9.]+)"', attrs) or [None, "24"])[1]
        return f'<g{attrs}><use href="#ic-{name}" width="{size}" height="{size}"/></g>'

    s = re.sub(r'<g( data-icon="[^"]+"[^>]*?)\s*(?:/>|>.*?</g>)', fill, s, flags=re.S)
    defs = START + "\n" + "\n".join(symbol(n) for n in names) + "\n" + END + "\n"
    s = s.replace("</defs>", defs + "</defs>", 1)
    p.write_text(s, encoding="utf-8", newline="\n")
    print(f"{p}: {len(names)} icons, {len(re.findall('data-icon=', s))} places")


if __name__ == "__main__":
    main(sys.argv[1])
