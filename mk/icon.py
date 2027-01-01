# icon.py <icon.json> <output> <Xcode's major version> [dev]: an Icon Composer document's icon.json for this build. SkyRoom
# Dev's is orange. Xcode 27 reads "features" and a string specular (outside/inside/...); Xcode 26's actool crashes on
# "features" and only accepts a boolean specular.
import json, sys

source_path, output_path, xcode, *kind = sys.argv[1:]
with open(source_path) as source_file:
    document = json.load(source_file)

def walk(node):
    if isinstance(node, dict):
        specular = node.get("specular")
        if isinstance(specular, str):
            node["specular"] = specular not in ("none", "off", "false")
        for child in node.values():
            walk(child)
    elif isinstance(node, list):
        for child in node:
            walk(child)

if int(xcode) < 27:
    document.pop("features", None)
    walk(document)
if kind:
    orange = lambda start, stop: {"linear-gradient": ["display-p3:" + start, "display-p3:" + stop]}
    document["fill-specializations"] = [
        {"value": orange("1.00000,0.72000,0.20000,1.00000", "0.93000,0.36000,0.08000,1.00000")},
        {"appearance": "dark", "value": orange("0.42000,0.20000,0.06000,1.00000", "0.12000,0.05000,0.02000,1.00000")},
    ]
with open(output_path, "w") as output_file:
    json.dump(document, output_file, indent=2)
    output_file.write("\n")
