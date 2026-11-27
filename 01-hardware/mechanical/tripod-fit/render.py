from pathlib import Path

import cadquery as cq
import numpy as np
from PIL import Image, ImageDraw, ImageFont


folder = Path(__file__).resolve().parent
parts = sorted(cq.importers.importStep(str(folder / "A02_tripod_fit_REFERENCE.step"))
               .solids().vals(), key=lambda solid: -solid.BoundingBox().xlen)
scale = 2
canvas = Image.new("RGB", (1440 * scale, 640 * scale), "#f4f6f8")
draw = ImageDraw.Draw(canvas)
right = np.array([0.86, 0.51, 0])
right /= np.linalg.norm(right)
up = np.array([-right[1] * .72, right[0] * .72, -.694])
eye = np.cross(right, up)
eye = -eye if eye[2] > 0 else eye


def label(position, message, size, color):
    draw.text(tuple(value * scale for value in position), message,
              font=ImageFont.load_default(size=size * scale), fill=color)


label((40, 24), "VibraReveal   /   Tripod interface", 34, "#182c3b")
label((41, 73), "A02 base and reference metal plate   |   Underside views", 19, "#476171")
for panel, separation in enumerate([0, 34]):
    faces = []
    for index, solid in enumerate(parts):
        vertices, triangles = solid.tessellate(.035, .08)
        coords = np.array([point.toTuple() for point in vertices]) - [0, 65, separation * index]
        origin = np.array([360 + 720 * panel, 352 + 18 * panel])
        pixels = (origin + 3.0 * np.column_stack((coords @ right, -coords @ up))) * scale
        for triangle in triangles:
            points = coords[list(triangle)]
            normal = np.cross(points[1] - points[0], points[2] - points[0])
            norm = np.linalg.norm(normal)
            if norm < 1e-10 or normal @ eye <= 0:
                continue
            brightness = .70 + .30 * max(0, normal @ [-.42, -.35, -.83] / norm)
            tint = [172, 204, 215] if index == 0 else [86, 106, 124]
            faces.append(((index, points.mean(axis=0) @ eye), [tuple(pixel) for pixel in pixels[list(triangle)]],
                          tuple(int(value * brightness) for value in tint)))
    for depth, polygon, color in sorted(faces, key=lambda face: face[0]):
        draw.polygon(polygon, fill=color)
    label((40 + panel * 720, 126), ["01   Assembled", "02   Exploded"][panel], 23, "#1e475c")
label((40, 585), "Light blue: existing A02     /     Slate: reference plate     /     Threads and fasteners not shown", 20, "#385265")
canvas.resize((1440, 640), Image.Resampling.LANCZOS).save(folder / "tripod-fit.png")
