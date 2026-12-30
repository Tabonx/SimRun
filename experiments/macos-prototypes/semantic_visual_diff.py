#!/usr/bin/env python3
"""
Semantic Visual Regression Diff:
Pixel Diff -> Diff Bounding Box -> Overlapping AX Element -> AttributeGraph Subgraph -> SwiftUI View -> DWARF File.swift:line
Also saves an annotated PNG highlighting the blamed region!
"""
import json, re, subprocess, sys
from PIL import Image, ImageChops, ImageDraw

before_prefix, after_prefix, bin_path, out_png = sys.argv[1:5]

img_b = Image.open(before_prefix + ".png").convert("RGBA")
img_a = Image.open(after_prefix + ".png").convert("RGBA")
ax_b = json.load(open(before_prefix + ".ax.json"))
ax_a = json.load(open(after_prefix + ".ax.json"))

# 1. Pixel diff + bounding box in image pixels
diff = ImageChops.difference(img_b, img_a)
diff_gray = diff.convert("L")
# Threshold noise (>12)
mask = diff_gray.point(lambda p: 255 if p > 12 else 0)
bbox = mask.getbbox()
changed_px = sum(1 for p in mask.getdata() if p > 0)
total_px = mask.width * mask.height

# Map image pixels -> window pt coordinates (window capture includes shadow margin!)
# SLSHWCaptureWindowList includes window shadow padding evenly on left/right and top/bottom;
# compute shadow offset from (imgW/scale - winW)/2 and align to window frame.
scale = ax_a["scale"]
win_w, win_h = ax_a["winW"], ax_a["winH"]
pad_x = (ax_a["imgW"] / scale - win_w) / 2.0
# macOS window shadow is larger on bottom than top (~0.35 top, 0.65 bottom), approximate or use actual non-transparent bounds
alpha_bbox = img_a.split()[3].getbbox()
# Even better: actual window rect starts around pad_x horizontally and slightly above vertical center
pad_y = (ax_a["imgH"] / scale - win_h) * 0.35

if not bbox:
    print("[SEMANTIC-DIFF] PASS: 0 changed pixels.")
    sys.exit(0)

dx0, dy0, dx1, dy1 = bbox
pt_x0, pt_y0 = dx0 / scale - pad_x, dy0 / scale - pad_y
pt_x1, pt_y1 = dx1 / scale - pad_x, dy1 / scale - pad_y
print(f"[SEMANTIC-DIFF] {changed_px} changed pixels ({100.0*changed_px/total_px:.2f}%)")
print(f"  Diff pixel bbox: ({dx0}, {dy0})..({dx1}, {dy1}) -> window pt: ({pt_x0:.1f}, {pt_y0:.1f})..({pt_x1:.1f}, {pt_y1:.1f})")

# 2. Build User View -> DWARF File.swift:line map from app binary
nm_out = subprocess.check_output(["nm", "-n", bin_path], text=True)
user_views = {}
for line in nm_out.splitlines():
    parts = line.split()
    if len(parts) == 3 and parts[2].endswith("4bodyQrvg"):
        dem = subprocess.check_output(["swift", "demangle", "--compact", parts[2]], text=True).strip()
        m = re.match(r"[^.]+\.([^.]+)\.body\.getter", dem)
        if m:
            src = subprocess.check_output(["atos", "-o", bin_path, "0x" + parts[0]], text=True).strip()
            user_views[m.group(1)] = src

# 3. Load AttributeGraph JSON for subgraph parent resolution
ag = json.load(open(after_prefix + ".ag.json"))["graphs"][0]
nodes_list, types_list, sgs_list = ag["nodes"], ag["types"], ag["subgraphs"]
id_to_idx = {n["id"]: i for i, n in enumerate(nodes_list)}
node_idx_to_sg_idx, sg_child_to_parents = {}, {}
for si, sg in enumerate(sgs_list):
    for ni in sg.get("nodes", []):
        node_idx_to_sg_idx[ni] = si
    for ci in sg.get("children", []):
        sg_child_to_parents.setdefault(ci, []).append(si)

def resolve_view_source(ag_attr_id, elem_title):
    # Match nearest AG node to agAttr (or by text value fallback)
    target_ni = None
    if ag_attr_id > 0 and nodes_list:
        near_id = min((n["id"] for n in nodes_list), key=lambda x: abs(x - ag_attr_id))
        if abs(near_id - ag_attr_id) < 500:
            target_ni = id_to_idx[near_id]
    if target_ni is None and elem_title:
        for ni, n in enumerate(nodes_list):
            if elem_title in str(n.get("value", "")):
                target_ni = ni
                break
    if target_ni is None:
        return None
    # First walk exact AG dependency edges backwards (dst -> src) to find the exact owning ViewBodyAccessor!
    in_edges = {}
    for edge in ag.get("edges", []):
        in_edges.setdefault(edge["dst"], []).append(edge["src"])
    seen_n, qn = set(), [(target_ni, 0)]
    while qn:
        ni, depth = qn.pop(0)
        if ni in seen_n or depth > 40:
            continue
        seen_n.add(ni)
        ti = nodes_list[ni].get("type")
        tname = types_list[ti]["name"] if isinstance(ti, int) and ti < len(types_list) else ""
        for vname, src in user_views.items():
            if f"ViewBodyAccessor<{vname}>" in tname:
                return (vname, src, depth)
        for src_ni in in_edges.get(ni, []):
            qn.append((src_ni, depth + 1))

    # Fallback: walk subgraph parents
    si = node_idx_to_sg_idx.get(target_ni)
    seen, q = set(), [(si, 0)]
    while q:
        cur, depth = q.pop(0)
        if cur is None or cur in seen or depth > 30:
            continue
        seen.add(cur)
        for sni in sgs_list[cur].get("nodes", []):
            ti = nodes_list[sni].get("type")
            tname = types_list[ti]["name"] if isinstance(ti, int) and ti < len(types_list) else ""
            for vname, src in user_views.items():
                if f"ViewBodyAccessor<{vname}>" in tname:
                    return (vname, src, depth)
        for p in sg_child_to_parents.get(cur, []):
            q.append((p, depth + 1))
    return None

# 4. Find overlapping AX elements + geometry/text deltas vs before!
before_by_id = {e["id"]: e for e in ax_b["elements"] if e["id"]}
blamed = []
for e in ax_a["elements"]:
    if not e["id"] and e["role"] not in ("AXButton", "AXStaticText"):
        continue
    ex0, ey0, ex1, ey1 = e["x"], e["y"], e["x"] + e["w"], e["y"] + e["h"]
    # Check overlap with visual diff bbox (with small 20pt tolerance for shadow/pad estimation)
    if ex1 >= pt_x0 - 20 and ex0 <= pt_x1 + 20 and ey1 >= pt_y0 - 20 and ey0 <= pt_y1 + 20:
        prev = before_by_id.get(e["id"])
        delta_notes = []
        if prev:
            dx = e["x"] - prev["x"]
            dy = e["y"] - prev["y"]
            dw = e["w"] - prev["w"]
            if abs(dx) > 0.5 or abs(dy) > 0.5:
                delta_notes.append(f"moved ({dx:+.1f}pt, {dy:+.1f}pt)")
            if abs(dw) > 0.5:
                delta_notes.append(f"width {prev['w']:.0f}->{e['w']:.0f}pt")
            if e["title"] != prev["title"]:
                delta_notes.append(f"title {prev['title']!r}->{e['title']!r}")
        src_info = resolve_view_source(e["agAttr"], e["title"] or e["value"])
        blamed.append((e, delta_notes, src_info))

print("\n=== SEMANTIC BLAME (Visual Diff -> AX -> AttributeGraph -> Swift Source) ===")
for e, notes, src in blamed:
    label = f"#{e['id']}" if e["id"] else f"{e['role']}({e['title'] or e['value']})"
    src_str = f"{src[0]} @ {src[1]} (AG depth={src[2]})" if src else "unresolved"
    note_str = ", ".join(notes) if notes else "pixels changed in-place"
    print(f"  * {label}: {note_str}  -->  {src_str}")

# 5. Save annotated visual diff PNG!
annot = img_a.copy()
draw = ImageDraw.Draw(annot)
draw.rectangle([dx0 - 4, dy0 - 4, dx1 + 4, dy1 + 4], outline=(255, 60, 60, 255), width=4)
annot.save(out_png)
print(f"\n[SEMANTIC-DIFF] Annotated PNG saved -> {out_png}")
