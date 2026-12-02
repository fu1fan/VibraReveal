"""Build the bottom-entry insert variant from the KF46923 assembly (mm)."""
from pathlib import Path
from math import cos, pi
import cadquery as cq
import ezdxf

folder = Path(__file__).resolve().parent
source = cq.Assembly.load(str(folder.parent / "kf46923/system_REFERENCE.step"))
parts = {}
colors = {}
for shape, path, loc, color in source:
    name = path.rsplit("/", 1)[-1]
    if not name.startswith(("angle_base_", "camera_base_")):
        parts[name] = shape.moved(loc)
        colors[name] = color


def cylinder(x, y, z, radius, height):
    return cq.Solid.makeCylinder(radius, height, (x, y, z))


def overlaps(a, b):
    ba, bb = a.BoundingBox(), b.BoundingBox()
    if any(getattr(ba, axis+"max") <= getattr(bb, axis+"min")+1e-6 or
           getattr(bb, axis+"max") <= getattr(ba, axis+"min")+1e-6 for axis in "xyz"):
        return False
    return abs(a.intersect(b).Volume()) > 1e-4


def hex_prism(x, y, z, flats, height):
    return (cq.Workplane("XY").polygon(6, flats/cos(pi/6)).extrude(height)
            .translate((x,y,z)).val())


targets = [n for n in parts if n.startswith(("P01_", "P02_"))]
assert len(targets) == 3
changed = set()
drivers = []
nut_tools = []
rear_drivers = []
printed_names = []
for name in targets:
    if name.startswith("P01_"):
        # The original through-holes accept standard fasteners and spread load
        # through a washer on each face of the printed foot.
        x = -67.5 if name.endswith("_0") else 67.5
        for y in (18, 28):
            label = f"{x:g}_{y:g}"
            nut = hex_prism(x,y,-2,7,3.2).cut(cylinder(x,y,-2,2,3.2))
            screw = cylinder(x,y,11.8,3.5,4).fuse(cylinder(x,y,-4.2,2,16))
            top = cylinder(x,y,11,4.5,.8).cut(cylinder(x,y,11,2.2,.8))
            bottom = top.translate((0,0,-9.8))
            for prefix, solid in (("P01_HW_nut",nut),("P01_HW_M4x16",screw),
                                  ("P01_HW_top_washer",top),("P01_HW_bottom_washer",bottom)):
                key = f"{prefix}_{label}"
                parts[key], colors[key] = solid, cq.Color(.65,.66,.68)
                changed.add(key)
            rear_drivers.append(cylinder(x,y,15.8,2.5,25))
            nut_tools.append((cylinder(x,y,-23.8,4.75,25), label))
        new = name + "_M4_through"
        parts[new], colors[new] = parts.pop(name), colors.pop(name)
        changed.add(new)
        printed_names.append(new)
        continue

    xs, ys = [-37, 37], [79.7, 95.7]
    body = parts.pop(name)
    new = name + "_M4_insert"
    colors[new] = colors.pop(name)
    for x in xs:
        for y in ys:
            pad = cq.Solid.makeBox(14.4, 14.4, 8, (x-7.2, y-7.2, 6))
            body = body.fuse(pad)
    for x in xs:
        for y in ys:
            body = body.cut(cylinder(x, y, 6, 2.3, 6))
            seat = cq.Solid.makeBox(14, 14, .01, (x-7, y-7, 6))
            wall = cylinder(x,y,6,5.51,6)
            pilot = cylinder(x,y,6,2.3,6)
            for required in (seat.cut(pilot), wall.cut(pilot), cylinder(x,y,12,2.3,1)):
                assert required.cut(body).Volume() < 1e-5, (name, x, y, required.cut(body).Volume())
            label = f"{x:g}_{y:g}"
            # Installed envelope clipped to pilot diameter; knurl interference omitted.
            insert = cylinder(x,y,6,2.3,4).cut(cylinder(x,y,6,2,4))
            washer = cylinder(x,y,1.2,4.5,.8).cut(cylinder(x,y,1.2,2.2,.8))
            screw = cylinder(x,y,-2.8,3.5,4).fuse(cylinder(x,y,1.2,2,10))
            for prefix, solid, rgb in (("insert",insert,(.82,.60,.24)),
                                       ("washer",washer,(.65,.65,.67)),
                                       ("M4x10",screw,(.55,.56,.59))):
                key = f"{prefix}_{label}"
                parts[key], colors[key] = solid, cq.Color(*rgb)
                changed.add(key)
            drivers.append(cylinder(x,y,-32.8,3,30))
    parts[new] = body.clean()
    assert parts[new].isValid() and len(parts[new].Solids()) == 1
    changed.add(new)
    printed_names.append(new)

# Retain the brace/LCD contact plane and top of the base so the optics stay registered.
def box_at(origin, size):
    return cq.Solid.makeBox(*size, origin)

a01, a02 = "A01_H_board_adapter", "A02_base"
parts[a01] = parts[a01].cut(box_at((-110,39.1,-20),(220,10,200))).clean()
# Trim 0.5 mm at the free front edge while retaining the four R3 corners.
base_depth = 117.0
base_outline = (cq.Workplane("XY").rect(170, base_depth).extrude(4)
                .edges("|Z").fillet(3).translate((0, 4.5 + base_depth/2, 2)).val())
old_base = parts[a02]
parts[a02] = old_base.intersect(base_outline).clean()
base_top = cq.Workplane(obj=parts[a02]).faces(">Z").val()
old_top = cq.Workplane(obj=old_base).faces(">Z").val()
def hole_geometry(face):
    return sorted(tuple(round(value, 5) for value in (*wire.Center().toTuple(), wire.Length()))
                  for wire in face.innerWires())
assert len(base_top.innerWires()) == 16
assert hole_geometry(base_top) == hole_geometry(old_top)
foot_slice = box_at((-100,4.5,6), (200,140,.02))
for name in printed_names:
    foot = parts[name].intersect(foot_slice)
    assert foot.translate((0,0,-.02)).cut(parts[a02]).Volume() < 1e-5, name
assert abs(parts[a01].BoundingBox().ylen-4) < 1e-6
assert abs(parts[a02].BoundingBox().zlen-4) < 1e-6
changed.update((a01,a02))
for name in list(parts):
    solid = parts[name]
    b = solid.BoundingBox()
    x,y,z = b.center.toTuple()
    new_name = name
    if name.startswith("board_nylon_spacer_"):
        # A longer spacer bridges the removed stock without moving the board.
        solid = solid.fuse(solid.translate((0,-2,0))).clean()
        new_name = name.replace("spacer_", "spacer_L14_")
    elif name.startswith("LCD_adapter_M3_head_shank"):
        solid = solid.translate((0,-2,0)).cut(box_at((-110,11.6,-15),(220,20,180))).clean()
        new_name = name.replace("M3_head_shank", "M3x8")
    elif name.startswith("board_carrier_M3x10"):
        solid = solid.cut(box_at((-110,43.1,-15),(220,10,180))).clean()
        new_name = name.replace("x10","x8")
    elif name.startswith("brace_vertical_M4x16"):
        solid = solid.cut(box_at((-110,44.3,-15),(220,10,180))).clean()
        new_name = name.replace("x16","x14")
    elif (name.startswith(("LCD_adapter_steel_washer","brace_vertical_M4_nut")) or
          (name.startswith("brace_vertical_washer") and name.endswith("_1"))):
        solid = solid.translate((0,-2,0))
    elif name.startswith("relay_bottom_M2x8"):
        solid = solid.translate((0,0,2)).cut(box_at((-100,0,8),(200,150,10))).clean()
        new_name = name.replace("x8","x6")
    elif name == "REF_tripod_plate" or name.startswith("REF_tripod_M4x12"):
        del parts[name], colors[name]
        continue
    else:
        continue
    parts.pop(name)
    colors[new_name] = colors.pop(name)
    parts[new_name] = solid
    changed.add(new_name)

# P12 fits the original A02 pattern. The central nut drops in from the top;
# the base closes that pocket. The four perimeter nuts are fitted from below.

bottom = -6.2
seat = (cq.Workplane("XY").rect(60,52).extrude(8.2).edges("|Z").fillet(3)
        .translate((0,65,bottom)).val())
seat = seat.cut(cylinder(0,65,bottom,3.45,8.2))
seat = seat.cut(hex_prism(0,65,-3.8,11.6,5.8))
def hardware(name, solid):
    parts[name] = solid
    colors[name] = cq.Color(.65,.68,.71)
    changed.add(name)

hardware("P12_HW_quarter20_nut", hex_prism(0,65,-3.8,11.11,5.56)
         .cut(cylinder(0,65,-3.8,3.175,5.56)))
for x in (-20,20):
    for y in (50,80):
        # Nut bears on the counterbore roof. All hardware clears the mating face.
        seat = seat.cut(cylinder(x,y,bottom,2.2,8.2)).cut(hex_prism(x,y,bottom,7.5,4.2))
        hardware(f"P12_HW_M4nut_{x}_{y}",hex_prism(x,y,-5.2,7,3.2)
                 .cut(cylinder(x,y,-5.2,2,3.2)))
        hardware(f"P12_HW_M4x12_{x}_{y}",cylinder(x,y,-5.2,2,12)
                 .fuse(cylinder(x,y,6.8,3.5,4)).clean())
        assert abs(parts[f"P12_HW_M4x12_{x}_{y}"].BoundingBox().zmin-bottom-1) < 1e-6
p12 = "P12_tripod_UNC_quarter20"
parts[p12] = seat.clean()
assert parts[p12].isValid() and len(parts[p12].Solids()) == 1
colors[p12] = cq.Color(.23,.38,.44)
changed.add(p12)
# Geometric insertion paths before fastening to A02, and a 7 mm screw projection.
for key in [k for k in parts if k.startswith("P12_HW_") and "nut" in k]:
    dz = 1 if "quarter" in key else -1
    assert all(not overlaps(parts[key].translate((0,0,dz*step)),seat) for step in (1,3,6,9))
probe = cylinder(0,65,bottom,3.175,7)
assert not any(overlaps(probe,body) for body in parts.values())

# Keep the standoff contact plane fixed; remove stock on the fan side.
cover = "A03_ELF2_transparent_cover"
front_face_y = 70.7 + 2.8
parts[cover] = parts[cover].cut(cq.Solid.makeBox(200, 10, 200, (-100, front_face_y, 0))).clean()
assert abs(parts[cover].BoundingBox().ylen - 2.8) < 1e-6
changed.add(cover)
for name in parts:
    if name.startswith(("REF_2510_fan_", "fan_cover_M2p5x16_", "cover_removable_")):
        parts[name] = parts[name].translate((0, -.2, 0))
        changed.add(name)
for i in range(4):
    screw = parts[f"fan_cover_M2p5x16_{i}"]
    sink = parts["REF_sink_keepout40x36_APPROX_height12_MEASURED"]
    assert abs(screw.distance(sink) - .8) < 1e-5
    tip = parts[f"cover_removable_M3x8_{i}"].BoundingBox().ymin
    assert abs((70.7 - tip) - 4.7) < 1e-5

for name in changed:
    for other in parts.keys()-{name}:
        assert not overlaps(parts[name],parts[other]), (name,other)
for driver in drivers:
    hits = [name for name, part in parts.items() if overlaps(driver, part)]
    assert not hits, hits

# Fasten the rear feet before installing the brace-to-A01 bolts.
for driver in rear_drivers:
    hits = [name for name, part in parts.items()
            if not name.startswith("brace_vertical_") and overlaps(driver, part)]
    assert not hits, hits

# Check straight insertion of a socket onto each nut below A02.
for tool, label in nut_tools:
    assert all(not overlaps(tool, part) for name, part in parts.items()
               if not (name.startswith("P01_HW_") and name.endswith(label))), label

assembly = cq.Assembly(name="JLC_insert_trial")
for name, part in parts.items():
    assembly.add(part, name=name, color=colors[name])
    if name in printed_names or name == p12:
        for ext in ("stl","step"):
            cq.exporters.export(part, str(folder/f"{name}.{ext}"))
base_dxf = folder / "A02_base_170x117_4mm.dxf"
cq.exporters.exportDXF(cq.Workplane(obj=base_top), str(base_dxf))
drawing = ezdxf.readfile(base_dxf)
drawing.units = 4  # millimeters
drawing.saveas(base_dxf)
for name in (a01,a02):
    cq.exporters.export(parts[name], str(folder/f"{name}_4mm.step"))
cq.exporters.export(parts[cover], str(folder/"A03_cover_2p8.step"))
assembly.save(str(folder/"system_REFERENCE.step"))
print("Validated support inserts, P12 tripod interface and four printed parts.")
