from pathlib import Path

import cadquery as cq


root = Path(__file__).resolve().parent
base = cq.importers.importStep(str(root.parent / "v7.3/drawings/acrylic/A02_base.step"))
holes = [(horizontal, forward) for horizontal in (-20, 20) for forward in (-15, 15)]
plate = (
    cq.Workplane("XY")
    .rect(60, 52)
    .extrude(-8)
    .faces("<Z").workplane().hole(5.1)
    .faces(">Z").workplane().pushPoints(holes).hole(3.3)
    .translate((0, 65, 0))
)

if not plate.val().isValid() or len(plate.solids().vals()) != 1:
    raise ValueError("Invalid reference plate")
if base.intersect(plate).val().Volume() > 1e-6:
    raise ValueError("Reference plate intersects A02")
for horizontal, forward in holes:
    probe = cq.Workplane("XY").circle(2.19).extrude(6).translate((horizontal, 65 + forward, 0))
    if base.intersect(probe).val().Volume() > 1e-6:
        raise ValueError("A02 mounting hole obstructed")

assembly = cq.Assembly(name="Tripod_fit_only")
assembly.add(base, name="A02_existing")
assembly.add(plate, name="REF_metal_plate_threads_not_modelled", color=cq.Color("gray"))
assembly.save(str(root / "A02_tripod_fit_REFERENCE.step"))
