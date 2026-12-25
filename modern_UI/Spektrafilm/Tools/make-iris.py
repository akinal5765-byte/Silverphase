"""Generate the optional Silverphase Iris.icon. All coordinates are in points."""
import json
import xml.etree.ElementTree as ET
from math import sqrt
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "Spektrafilm"
out = root / "Iris.icon"
assets = out / "Assets"
assets.mkdir(parents=True, exist_ok=True)
doc = json.loads((root / "Silverphase.icon/icon.json").read_text())
silver, film = doc["groups"]
paper = root / "Silverphase.icon/Assets" / silver["layers"][0]["image-name"]
silver_colors = tuple(stop.attrib["stop-color"].lstrip("#") for stop in ET.parse(paper).iterfind(".//{*}stop"))
assert len(silver_colors) == 2, "Expected the two stops of the silver print gradient"


def layer(name, path, transform, colors, opacity):
    direction = ('x1="0" y1="0" x2="0.65" y2="1"' if name == "Film"
                 else 'x1="0.53" y1="0.52" x2="0.06" y2="0.06"')
    svg = f"""<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs><linearGradient id="ink" {direction}>
    <stop offset="0" stop-color="#{colors[0]}"/><stop offset="1" stop-color="#{colors[1]}"/>
  </linearGradient></defs>
  <path fill="url(#ink)" fill-rule="evenodd" transform="{transform}" d="{path}"/>
</svg>
"""
    (assets / f"{name}.svg").write_text(svg)
    return {"image-name": f"{name}.svg", "name": name, "fill": "automatic",
            "glass": True, "opacity": opacity}


def rect(x, y, w, h, r):
    a, b = w - 2*r, h - 2*r
    corner = f"a{r} {r} 0 0 1"
    return (f"M{x+r} {y} h{a} {corner} {r} {r} v{b} {corner} -{r} {r} "
            f"h-{a} {corner} -{r} -{r} v-{b} {corner} {r} -{r} Z")


strip = rect(126, 185, 595, 650, 109)
for i in range(4):
    strip += " " + rect(169, 284 + 130*i, 62, 62, 14)
film["layers"] = [layer("Film", strip, "translate(9 3) rotate(9 442 510)", ("FFB128", "F3610D"), 1)]

# Keep the six inner edges tangent to the original hexagon's incircle.
# Offset only the return seam, leaving a narrow, parallel gap between blades.
radius, side, gap = 316, 123, 2.0
h = side * sqrt(3) / 2
x = sqrt(radius**2 - h**2)
# Rotate a parallel chord back 60 degrees to locate the other arc endpoint.
offset = h - gap
end = sqrt(radius**2 - offset**2)
u, v = (end - offset*sqrt(3))/2, -(end*sqrt(3) + offset)/2
start = -side/2 + 2*gap/sqrt(3)
blade = f"M{start:.5f} {-h:.5f} H{x:.5f} A{radius} {radius} 0 0 0 {u:.5f} {v:.5f} Z"
silver["lighting"] = "combined"
silver["name"] = "Silver iris"
silver["layers"] = [
    layer(f"Blade-{i+1}", blade, f"translate(599 507) rotate({60*i})",
          silver_colors, 0.8)
    for i in range(6)
]
silver["translucency"]["value"] = 0.51
silver["blur-material"] = 0.145
silver["refractivity"] = {"enabled": True, "strength": 0.28, "depth": 0.09}
silver["shadow"] = {"kind": "neutral", "opacity": 0.24}
(out / "icon.json").write_text(json.dumps(doc, indent=2) + "\n")

# With Xcode selected, pass --previews to refresh the settings thumbnails
# and review images. Only the .icon documents supply Home Screen artwork.
if __name__ == "__main__":
    import argparse
    import subprocess

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previews", action="store_true")
    if parser.parse_args().previews:
        repo = root.parents[2]
        developer = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip())
        tool = developer.parent / "Applications/Icon Composer.app/Contents/Executables/ictool"

        def render(icon, appearance, size, dest):
            subprocess.run([tool, root / f"{icon}.icon", "--export-image", "--output-file",
                            dest, "--platform", "iOS", "--rendition", appearance,
                            "--width", str(size), "--height", str(size), "--scale", "1"],
                           check=True)

        for mode in ("Default", "Dark", "ClearLight", "TintedDark"):
            render("Iris", mode, 512, repo / f"design/app-icon/previews/iris-{mode}.png")
        for icon in ("Silverphase", "Iris"):
            render(icon, "Default", 180, repo / f"ios/Silverphase/Resources/{icon}Preview.png")
