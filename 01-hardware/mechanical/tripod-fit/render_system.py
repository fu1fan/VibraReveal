from pathlib import Path

import cadquery as cq
import numpy as np
from PIL import Image, ImageDraw, ImageFont


folder = Path(__file__).resolve().parent
source = cq.Assembly.load(str(folder.parent / "v7.3/assembly/VibraReveal_V7_3_assembly.step"))
meshes = []


def add(shape, color):
    vertices, triangles = shape.tessellate(.08, .16)
    meshes.append((np.array([vertex.toTuple() for vertex in vertices])[triangles], color))


for shape, path, location, color in source:
    name = path.split("/")[-1]
    if name.startswith(("P03_", "P04_", "P05_", "tripod_base_")) or name in (
        "REF_metal_1_4_20_nut", "REF_steel_load_washer"
    ):
        continue
    add(shape.moved(location), color.toTuple() if color else (.46, .49, .52, 1))
variant = cq.Assembly.load(str(folder / "A02_tripod_fit_REFERENCE.step"))
for shape, path, location, color in variant:
    if "REF_metal_plate" in path:
        add(shape.moved(location), (.90, .46, .13, 1))

sheet = Image.new("RGB", (2240, 1100), "#f0f5f7")
draw = ImageDraw.Draw(sheet)
for index, (title, direction) in enumerate([
    ("01   Camera side", (240, 360, 185)),
    ("02   Display side / underside", (-220, -350, -225)),
]):
    eye = direction / np.linalg.norm(direction)
    right = np.cross([0, 0, 1], eye)
    right /= np.linalg.norm(right)
    up = np.cross(eye, right)
    faces = []
    for coords, color in meshes:
        normal = np.cross(coords[:,1] - coords[:,0], coords[:,2] - coords[:,0])
        normal /= np.maximum(np.linalg.norm(normal, axis=1)[:,None], 1e-12)
        visible = normal @ eye > 0
        points = coords[visible] - [0, 55, 80]
        shading = .56 + .44 * np.clip(normal[visible] @ (.7*eye + .5*up - .3*right), 0, 1)
        colors = np.clip((np.array(color[:3])*.83+.12) * shading[:,None]*255, 0, 255).astype(int)
        projected = np.stack((560+4.3*(points@right), 500-4.3*(points@up)), axis=2)
        faces.extend(zip(points.mean(axis=1)@eye, projected.tolist(), colors.tolist(), [int(255*color[3])]*len(points)))
    view = Image.new("RGB", (1120,1000), "#f0f5f7")
    painter = ImageDraw.Draw(view, "RGBA")
    for depth, polygon, tint, opacity in sorted(faces, key=lambda item: item[0]):
        painter.polygon([tuple(pixel) for pixel in polygon], fill=(*tint,opacity))
    sheet.paste(view, (index * 1120, 72))
    draw.text((index * 1120 + 44, 25), title, font=ImageFont.load_default(size=34), fill="#284155")
sheet.save(folder / "system-fit.png")
