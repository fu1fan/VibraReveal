import json
from pathlib import Path

import cadquery as cq


folder = Path(__file__).resolve().parent
source = cq.Assembly.load(str(folder.parent / "lamp-fit/system_REFERENCE.step"))
baseline = {}
parts = {}
colors = {}
shift = (-50, 17, -43)
frame = "P02_compact_lamp_trial"
lamp_prefix = ("REF_lamp_", "REF_VL49_")
mount_prefix = ("REF_two_point_", "REF_low_head_", "REF_insert_")


def box(width, depth, height, horizontal, forward, vertical):
    return cq.Workplane("XY").box(width, depth, height).translate((horizontal, forward, vertical)).val()


def bounds(solids):
    bound = cq.Compound.makeCompound(list(solids)).BoundingBox()
    return [round(value, 3) for value in (bound.xlen, bound.ylen, bound.zlen)]


def modify_frame(original):
    web = original.cut(box(36, 36, 6, 0, 115.7, 90))
    for forward in (100.7, 125.7):
        web = web.cut(box(36, 20, 4, 0, forward, 85))
    web = web.fuse(box(34, 5, 4, 0, 113.2, 85))
    wing = cq.Workplane("XZ").polyline([
        (-38.5, 10), (-40.5, 10), (-66, 42), (-66, 48), (-38.5, 48)
    ]).close().extrude(5).translate((0, 115.7, 0)).val()
    web = web.fuse(wing, box(38, 37, 4, -47, 129.2, 46))
    for horizontal in (-59, -43):
        rib = cq.Workplane("YZ").polyline([
            (113.7, 35), (113.7, 45), (146.7, 45), (146.7, 43)
        ]).close().extrude(3).translate((horizontal-1.5, 0, 0)).val()
        web = web.fuse(rib)
    for forward in (126.7, 138.7):
        web = web.fuse(cq.Solid.makeCylinder(4, 5, (-50, forward, 40)))
        web = web.cut(cq.Solid.makeCylinder(2, 8, (-50, forward, 41)))
    result = web.clean()
    assert result.isValid() and len(result.Solids()) == 1
    return result


for shape, path, location, color in source:
    name = path.rsplit("/", 1)[-1]
    piece = shape.moved(location)
    baseline[name] = piece
    if name == "P02_two_insert_trial":
        name, piece = frame, modify_frame(piece)
    elif name.startswith(lamp_prefix + mount_prefix):
        piece = piece.translate(shift)
    parts[name], colors[name] = piece, color

assert frame in parts and len(parts) == len(baseline)
boxes = {name: shape.BoundingBox() for name, shape in parts.items()}
tests = {}


def check(label, shape, names):
    region = shape.BoundingBox()
    hits = []
    for name in names:
        other = boxes[name]
        if all(getattr(region, axis+"min") < getattr(other, axis+"max")-1e-6 and
               getattr(other, axis+"min") < getattr(region, axis+"max")-1e-6 for axis in "xyz"):
            volume = shape.intersect(parts[name]).Volume()
            if volume > 1e-4:
                hits.append((name, round(volume, 5)))
    if hits:
        raise ValueError((label, hits))
    tests[label] = "pass"


def sweep(shape, travel):
    bound = shape.BoundingBox()
    return box(*(span + abs(delta) for span, delta in zip(
        (bound.xlen, bound.ylen, bound.zlen), travel)),
        *(mid + delta/2 for mid, delta in zip(bound.center.toTuple(), travel)))


changed = {name for name in parts if name == frame or name.startswith(lamp_prefix + mount_prefix)}
for name in changed:
    check("static:"+name, parts[name], parts.keys()-{name})
lamp = {name for name in parts if name.startswith(lamp_prefix)}
for name in lamp:
    check("lamp_slide_50:"+name, sweep(parts[name], (0, 50, 0)), parts.keys()-lamp)
    check("lamp_lift_50:"+name, sweep(parts[name].translate((0, 50, 0)), (0, 0, 50)), parts.keys()-lamp)
cover = {name for name in parts if name.startswith(("REF_2510", "fan_cover_", "A03_"))}
removed = {name for name in parts if name.startswith("cover_removable_")}
for name in cover:
    check("cover_lift_150:"+name, sweep(parts[name], (0, 0, 150)), parts.keys()-cover-removed-lamp)
for name in removed:
    if "M3x8" in name:
        bound = boxes[name]
        check("cover_driver_unlit:"+name, cq.Solid.makeCylinder(2, 90, (
            bound.center.x, bound.ymax, bound.center.z), (0, 1, 0)), parts.keys()-lamp-{name})
for name in parts:
    if name.startswith("REF_low_head_"):
        bound = boxes[name]
        check("shoe_driver_unlit:"+name, cq.Solid.makeCylinder(2.5, 40, (
            bound.center.x, bound.center.y, bound.zmax)), parts.keys()-lamp-{name})
for bank, width, center, height, direction in (("2x20", 50.8, 27.5, 106.013, 1),
                                               ("2x10", 25.4, -17.8, 105.987, -1)):
    for movement, corridor in (
        ("withdraw", box(width, 46.2, 5.08, center, 86.9, height)),
        ("side_exit", box(width+80, 26.2, 5.08, center+direction*40, 96.9, height))
    ):
        check(bank+":"+movement, corridor, parts)

assembly = cq.Assembly(name="compact_lamp")
for name, shape in parts.items():
    assembly.add(shape, name=name, color=colors[name])
assembly.save(str(folder / "system_REFERENCE.step"))
for extension in ("step", "stl"):
    cq.exporters.export(parts[frame], str(folder / f"{frame}.{extension}"))
report = {"units": "mm", "translation_XYZ": shift, "baseline_WDH": bounds(baseline.values()),
          "compact_WDH": bounds(parts.values()), "components": len(parts),
          "lamp_to_lens_clearance": round(min(parts[name].distance(parts["REF_OV9281_lens_PROVISIONAL"])
                                               for name in lamp), 3),
          "checks": dict(sorted(tests.items()))}
(folder / "geometry-checks.json").write_text(json.dumps(report, indent=2)+"\n")
print(report["baseline_WDH"], report["compact_WDH"], len(tests), "checks")
