import argparse
import json
from pathlib import Path

import cadquery as cq


parser = argparse.ArgumentParser()
parser.add_argument("--pilot", type=float, default=8, help="Insert manufacturer's pilot diameter, mm")
parser.add_argument("--insert-length", type=float, default=8)
parser.add_argument("--width", type=float, default=24.5, help="Measured width across the rails")
parser.add_argument("--pin", nargs=4, type=float, metavar=("DX", "DY", "HOLE_D", "DEPTH"))
args = parser.parse_args()
folder = Path(__file__).resolve().parent
source = cq.Assembly.load(str(folder.parent / "depth-fit/system_REFERENCE.step"))
center_x, center_y, deck = -50, 124.7, 48
assert 6.35 < args.pilot <= 9 and 6 <= args.insert_length <= 9 and 23 <= args.width <= 26.5


def cyl(radius, bottom, top, dx=0, dy=0):
    return cq.Solid.makeCylinder(radius, top-bottom, (center_x+dx, center_y+dy, bottom))


def box(width, depth, height, dx, dy, bottom):
    return cq.Solid.makeBox(width, depth, height,
                            (center_x+dx-width/2, center_y+dy-depth/2, bottom))


def interface(base):
    boss = cyl(args.pilot/2+3, deck-args.insert_length-2, deck)
    base = base.fuse(boss).cut(cyl(args.pilot/2, deck-args.insert_length-1, deck+1))
    for sign in (-1, 1):
        base = base.fuse(box(1.8, 17, 1.8, sign*(args.width/2+.3+.9), 0, deck))
    if args.pin:
        dx, dy, diameter, depth = args.pin
        assert 0 < diameter <= 5 and 0 < depth <= 3.5
        assert abs(dx)+diameter/2 < args.width/2 and abs(dy)+diameter/2 < 13
        assert (dx*dx+dy*dy)**.5 > (args.pilot+diameter)/2+2
        base = base.cut(cyl(diameter/2, deck-depth, deck+1, dx, dy))
    base = base.clean()
    assert base.isValid() and len(base.Solids()) == 1
    return base


parts, colors = {}, {}
for shape, path, location, color in source:
    name = path.split("/")[-1]
    part = shape.moved(location)
    if name.startswith(("REF_two_point_", "REF_low_head_", "REF_insert_")):
        continue
    if name.startswith("P02_"):
        for offset in (-6, 6):
            part = part.cut(cyl(4.01, 39, 44, dy=offset)).fuse(cyl(2.01, 44, deck, dy=offset))
        name, part = "P02_KF46923_trial", interface(part)
    if name.startswith(("REF_lamp_", "REF_VL49_")):
        part = part.translate((0, 0, 3.2))
    parts[name], colors[name] = part, color

shoe = box(args.width,26.5,6.2,0,0,deck)
for sign in (-1,1):
    for opening, bottom, height in ((18.8,54.2,2.5),(13,56.7,1.3)):
        shoe = shoe.fuse(box((args.width-opening)/2,26.5,height,
                             sign*(args.width+opening)/4,0,bottom))
shoe = shoe.fuse(box(18.8,1.5,2.5,0,-12.5,54.2)).cut(cyl(3.3,47,55)).cut(cyl(5.1,52.2,55))
for name, shape, color in (
    ("REF_KF46923_rail_and_seat_ASSUMED", shoe.clean(), (.28,.33,.38)),
    ("REF_quarter_screw_exposed5", cyl(3.175,43,52.2).fuse(cyl(5,52.2,54.2)), (.7,.72,.75)),
    ("REF_flush_insert_proxy", cyl(args.pilot/2,deck-args.insert_length,deck).cut(cyl(3.175,37,49)), (.8,.55,.2))
):
    parts[name], colors[name] = shape, cq.Color(*color)

lamp = {name for name in parts if name.startswith(("REF_lamp_", "REF_VL49_"))}
frame = "P02_KF46923_trial"
changed = lamp | {frame, "REF_KF46923_rail_and_seat_ASSUMED", "REF_quarter_screw_exposed5", "REF_flush_insert_proxy"}
bounds = {name: part.BoundingBox() for name, part in parts.items()}


def check(tool, targets):
    region = tool.BoundingBox()
    for name in targets:
        other = bounds[name]
        if all(getattr(region,axis+"max") > getattr(other,axis+"min")+1e-6 and
               getattr(other,axis+"max") > getattr(region,axis+"min")+1e-6 for axis in "xyz"):
            assert abs(tool.intersect(parts[name]).Volume()) < 1e-4, name


for name in changed:
    check(parts[name], parts.keys()-{name})
for name in lamp:
    bound = bounds[name]
    for advance, lift, extra_y, extra_z in ((0,0,50,0),(50,0,0,50)):
        sweep = cq.Solid.makeBox(bound.xlen,bound.ylen+extra_y,bound.zlen+extra_z,
                                 (bound.xmin,bound.ymin+advance,bound.zmin+lift))
        check(sweep,parts.keys()-lamp)
check(cyl(2.5,54.201,95),parts.keys()-lamp)
coupon = interface(box(32,30,4,0,0,44))
for name, shape in ((frame,parts[frame]), ("fit_coupon",coupon.translate((-center_x,-center_y,-(deck-args.insert_length-2))))):
    for ext in ("step","stl"):
        cq.exporters.export(shape,str(folder/f"{name}.{ext}"))
assembly = cq.Assembly(name="KF46923_trial")
for name, part in parts.items():
    assembly.add(part,name=name,color=colors[name])
assembly.save(str(folder/"system_REFERENCE.step"))
total = assembly.toCompound().BoundingBox()
print(json.dumps({"WDH_mm":[round(value,2) for value in (total.xlen,total.ylen,total.zlen)],
                  "lamp_lens_mm":round(min(parts[name].distance(parts["REF_OV9281_lens_PROVISIONAL"]) for name in lamp),2)}))
