import itertools
import json
import math
from pathlib import Path

import cadquery as cq


folder = Path(__file__).resolve().parent
source = cq.Assembly.load(str(folder.parent / "compact-lamp/system_REFERENCE.step"))
baseline = {}
parts = {}
colors = {}
assembly = cq.Assembly(name="depth_fit")
screen_shift = 8
front_shift = -8
rear_edge, front_edge = 4.5, 122


def box(width, depth, height, horizontal, forward, vertical):
    return cq.Solid.makeBox(width, depth, height, (horizontal-width/2, forward-depth/2, vertical-height/2))


def cylinder(radius, length, horizontal, forward, vertical):
    return cq.Solid.makeCylinder(radius, length, (horizontal, forward, vertical))


def base():
    plate = cq.Workplane("XY").rect(170, front_edge-rear_edge).extrude(6).edges("|Z").fillet(3)
    plate = plate.translate((0, (front_edge+rear_edge)/2, 0)).val()
    for columns, rows, radius in (
        ((-67.5, 67.5), (18, 28), 2.2), ((-20, 20), (50, 80), 2.2),
        ((-37, 37), (79.7, 103.7+front_shift), 2.2),
        ((46.35, 63.65), (51.35, 68.65), 1.1)
    ):
        for horizontal, forward in itertools.product(columns, rows):
            plate = plate.cut(cylinder(radius, 8, horizontal, forward, -1))
    return plate


def reshape_foot(original):
    foot = original.translate((0, front_shift, 0))
    foot = foot.fuse(box(90, 42, 5, 0, 94.7+front_shift, 8.5))
    for horizontal in (-37, 37):
        for forward in (79.7, 103.7+front_shift):
            foot = foot.cut(cylinder(2.2, 7, horizontal, forward, 5))
    for horizontal in (-20, 20):
        foot = foot.cut(cylinder(5.5, 7, horizontal, 80, 5))
        foot = foot.cut(box(11, 16, 7, horizontal, 72, 8.5))
    foot = foot.cut(cylinder(4.6, 8, 46.35, 68.65, 5))
    return foot.clean()


def cable():
    route = [(-29,61,50.5), (-39,69,50.5), (-44,69,46), (-65,69,46), (-76,75,46),
             (-76,83.7,46), (-40,87.7,50.5), (-28,87.7,50.5), (-18,87.7,46),
             (-18,113.2,46), (0,113.2,49)]
    segments = []
    for point, following in zip(route, route[1:]):
        tangent = cq.Vector(*following)-cq.Vector(*point)
        lateral = cq.Vector(-tangent.y, tangent.x, 0).normalized().multiply(.15)
        center = cq.Vector(*point)
        tall = cq.Vector(0,0,8)
        section = cq.Wire.makePolygon([center+lateral+tall, center+lateral-tall,
                                      center-lateral-tall, center-lateral+tall], close=True)
        segments.append(cq.Solid.extrudeLinear(section, [], tangent))
    ribbon = segments[0].fuse(*segments[1:]).clean()
    assert ribbon.Volume() > 0 and ribbon.isValid()
    return ribbon


for shape, path, location, color in source:
    name = path.rsplit("/", 1)[-1]
    part = shape.moved(location)
    baseline[name] = part
    if name == "A02_base":
        part = base()
    elif name.startswith("P01_"):
        cutter = cq.Workplane("YZ").polyline([(0,11),(19.8,11),(31.1,94),(0,94)]).close()
        part = part.cut(cutter.extrude(170).translate((-85,0,0)).val()).clean()
        toe = cq.Workplane("YZ").polyline([(10,7),(13,7),(19,11),(10,11)]).close()
        outer = -76 if name.endswith("_0") else 72
        part = part.cut(toe.extrude(4).translate((outer,0,0)).val()).clean()
    elif name.startswith("LCD_direct_"):
        name = name.replace("L30", "L22")
        part = part.intersect(box(180, 22, 180, 0, 24.1, 70))
    elif name.startswith(("REF_LCD", "LCD_insulating", "LCD_front_")):
        part = part.translate((0, screen_shift, 0))
    elif name.startswith("P02_"):
        part = reshape_foot(part)
    elif name.startswith(("camera_", "REF_camera_", "REF_OV9281", "IMU_", "REF_IMU_", "REF_VL49",
                          "REF_lamp_", "REF_two_point_", "REF_low_head_", "REF_insert_")):
        travel = front_shift + (6 if name.startswith("camera_base_") and part.BoundingBox().center.y < 90 else 0)
        part = part.translate((0, travel, 0))
    elif name.startswith("REF_FPC_ROUTE"):
        part = cable()
    parts[name], colors[name] = part, color

for index, (horizontal, forward) in enumerate(itertools.product((-20,20), (50,80))):
    washer = cylinder(4.5,.8,horizontal,forward,6).cut(cylinder(2.2,.8,horizontal,forward,6))
    screw = cylinder(3.5,4,horizontal,forward,6.8).fuse(cylinder(2,6.8,horizontal,forward,0),
                                                       cylinder(1.6,5.2,horizontal,forward,-5.2))
    for prefix, part in (("washer", washer), ("M4x12_thread_proxy", screw)):
        name = f"REF_tripod_{prefix}_{index}"
        parts[name], colors[name] = part, cq.Color(.55,.61,.66)

boxes = {name: shape.BoundingBox() for name, shape in parts.items()}
checks = []


def check(label, shape, targets):
    bracket = shape.BoundingBox()
    for name in targets:
        other = boxes[name]
        if all(getattr(bracket,axis+"min") < getattr(other,axis+"max")-1e-6 and
               getattr(other,axis+"min") < getattr(bracket,axis+"max")-1e-6 for axis in "xyz"):
            volume = abs(shape.intersect(parts[name]).Volume())
            if volume > 1e-4:
                raise ValueError((label, name, volume))
    checks.append(label)


def sweep(shape, delta):
    bracket = shape.BoundingBox()
    return box(*(length+abs(move) for length, move in zip((bracket.xlen,bracket.ylen,bracket.zlen),delta)),
               *(mid+move/2 for mid,move in zip(bracket.center.toTuple(),delta)))


names = list(parts)
for index, name in enumerate(names):
    check("static:"+name, parts[name], names[index+1:])
lamp = {name for name in parts if name.startswith(("REF_lamp_", "REF_VL49"))}
cover = {name for name in parts if name.startswith(("A03_", "fan_cover_", "REF_2510"))}
removed = {name for name in parts if name.startswith("cover_removable_")}
for name in lamp:
    check("slide50:"+name, sweep(parts[name], (0,50,0)), parts.keys()-lamp)
    check("lift50:"+name, sweep(parts[name].translate((0,50,0)), (0,0,50)), parts.keys()-lamp)
for name in cover:
    check("cover_lift150:"+name, sweep(parts[name], (0,0,150)), parts.keys()-lamp-cover-removed)
for name, bracket in boxes.items():
    if name.startswith(("cover_removable_M3", "camera_front_M2", "IMU_front_M2")):
        check("driver_Y:"+name, cq.Solid.makeCylinder(2, 90 if name in removed else 40,
              (bracket.center.x, bracket.ymax, bracket.center.z), (0,1,0)), parts.keys()-lamp-{name})
    if name.startswith(("REF_low_head_", "camera_base_M4x18")):
        ignore = {other for other in parts if other.startswith("REF_FPC_ROUTE")}
        check("driver_Z_FPC_aside:"+name, cylinder(2.5, 40 if name.startswith("REF_low") else 80,
              bracket.center.x, bracket.center.y, bracket.zmax), parts.keys()-lamp-ignore-{name})
for width, center, height, direction in ((50.8,27.5,106.013,1),(25.4,-17.8,105.987,-1)):
    for action, tool in (("withdraw",box(width,46.2,5.08,center,86.9,height)),
                         ("exit",box(width+80,26.2,5.08,center+40*direction,96.9,height))):
        check(f"GPIO:{width}:{action}",tool,parts)

manufactured = [name for name in parts if name.startswith(("P01_", "P02_", "A02_"))]
for name in manufactured:
    assert parts[name].isValid() and len(parts[name].Solids()) == 1, name
    cq.exporters.export(parts[name], str(folder/f"{name}.step"))
    if name.startswith("P"):
        cq.exporters.export(parts[name], str(folder/f"{name}.stl"))
    else:
        top = cq.Workplane(obj=parts[name]).faces(">Z").val()
        assert len(top.innerWires()) == 16
        cq.exporters.exportDXF(cq.Workplane(obj=top), str(folder/"A02_base_worldXY_mm.dxf"))
for name, shape in parts.items():
    assembly.add(shape, name=name, color=colors[name])
assembly.save(str(folder/"system_REFERENCE.step"))


def dimensions(items):
    bound = cq.Compound.makeCompound(list(items.values())).BoundingBox()
    return [round(value,3) for value in (bound.xlen,bound.ylen,bound.zlen)]


frame = next(parts[name] for name in manufactured if name.startswith("P02"))
near = {"LCD_to_each_P01": [round(parts["REF_LCD_exact_STEP"].distance(parts[name]),3)
                           for name in manufactured if name.startswith("P01")],
        "P02_to_relay_column": round(frame.distance(parts["relay_hex_M2_AF4_L6_1"]),3),
        "P02_to_FPC": round(frame.distance(next(s for n,s in parts.items() if n.startswith("REF_FPC_ROUTE"))),3)}
report = {"baseline_WDH_mm":dimensions(baseline),"new_WDH_mm":dimensions(parts),"parts":len(parts),
          "pair_count":math.comb(len(parts),2),"clearances_mm":near,"checks":checks}
(folder/"geometry-checks.json").write_text(json.dumps(report, indent=2)+"\n")
print(report["new_WDH_mm"],near)
