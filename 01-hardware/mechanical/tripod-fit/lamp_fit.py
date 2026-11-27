from pathlib import Path

import cadquery as cq


folder = Path(__file__).resolve().parent
source = cq.Assembly.load(str(folder.parent / "v7.3/assembly/VibraReveal_V7_3_assembly.step"))
output = folder / "lamp-fit"
output.mkdir(exist_ok=True)
assembly = cq.Assembly(name="lamp_fit")
hardware = {}


def box(width, depth, height, horizontal, forward, vertical):
    return cq.Workplane("XY").box(width, depth, height).translate((horizontal, forward, vertical))


def cylinder(radius, bottom, top, forward):
    return cq.Workplane("XY").circle(radius).extrude(top-bottom).translate((0, forward, bottom))


axis = 115.7
centers = (axis-6, axis+6)
for shape, path, location, color in source:
    name = path.split("/")[-1]
    part = cq.Workplane(obj=shape.moved(location))
    if name.startswith(("P03_", "P04_", "P05_", "tripod_base_", "REF_shoe_quarter20", "shoe_metal_quarter20")) or name in ("REF_metal_1_4_20_nut", "REF_steel_load_washer"):
        continue
    if name.startswith("P02_"):
        area = box(16, 16, 14, 0, axis-.25, 80)
        part = part.cut(area).union(box(16, 5, 14, 0, axis-2.5, 80))
        part = part.union(cylinder(3.41, 87, 91, axis))
        for center in centers:
            part = part.union(cylinder(4, 83, 87, center)).cut(cylinder(2, 84, 92, center))
        name = "P02_two_insert_trial"
        assert len(part.solids().vals()) == 1 and part.val().isValid()
        for extension in ("step", "stl"):
            cq.exporters.export(part, str(output / f"{name}.{extension}"))
    if name.startswith("REF_pictured_purchased_shoe"):
        part = part.union(cylinder(5.11, 91, 94, axis))
        for center in centers:
            part = part.cut(cylinder(1.65, 90, 95, center)).cut(cylinder(3, 91.9, 95, center))
        name = "REF_two_point_shoe_not_for_manufacture"
    hardware[name] = part
    assembly.add(part, name=name, color=color)

for index, center in enumerate(centers):
    insert = cylinder(2, 85, 91, center).cut(cylinder(1.5, 84, 92, center))
    screw = cylinder(1.5, 85.9, 91.9, center).union(cylinder(2.75, 91.9, 93.9, center))
    for prefix, part in (("insert", insert), ("low_head_M3x6", screw)):
        name = f"REF_{prefix}_{index}"
        hardware[name] = part
        assembly.add(part, name=name)

for shape, path, location, color in cq.Assembly.load(str(folder / "A02_tripod_fit_REFERENCE.step")):
    if "REF_metal_plate" in path:
        assembly.add(shape.moved(location), name="REF_tripod_plate", color=color)

changed = [name for name in hardware if name.startswith(("P02_two", "REF_two_point", "REF_insert_", "REF_low_head_"))]
for name in changed:
    part = hardware[name]
    for other, obstacle in hardware.items():
        bounds = part.val().BoundingBox()
        nearby = obstacle.val().BoundingBox()
        if other != name and all(getattr(bounds, axis+"max") > getattr(nearby, axis+"min") + 1e-6 and
                                 getattr(nearby, axis+"max") > getattr(bounds, axis+"min") + 1e-6
                                 for axis in ("x", "y", "z")):
            assert part.intersect(obstacle).val().Volume() < .001, (name, other)
for center in centers:
    driver = cylinder(2.5, 93.9, 130, center)
    for name, part in hardware.items():
        if not name.startswith(("REF_VL49", "REF_lamp_")):
            assert driver.intersect(part).val().Volume() < .001, name
assembly.save(str(output / "system_REFERENCE.step"))
