from pathlib import Path
import cadquery as cq
import vtk
from vtk.util.numpy_support import vtk_to_numpy
from PIL import Image, ImageDraw, ImageFont

folder = Path(__file__).resolve().parent
assembly = cq.Assembly.load(str(folder / "system_REFERENCE.step"))
for frame, path, loc, _ in assembly:
    name = path.rsplit("/", 1)[-1]
    if not name.endswith("_M4_insert"):
        continue
    part = frame.moved(loc)
    bounds = part.BoundingBox()
    center = bounds.center
    renderer = vtk.vtkRenderer()
    renderer.SetBackground(1, 1, 1)
    mapper = vtk.vtkPolyDataMapper()
    mapper.SetInputData(part.toVtkPolyData(.03, .12))
    actor = vtk.vtkActor()
    actor.SetMapper(mapper)
    actor.GetProperty().SetColor(.58, .65, .69)
    renderer.AddActor(actor)
    window = vtk.vtkRenderWindow()
    window.SetOffScreenRendering(True)
    window.AddRenderer(renderer)
    window.SetSize(900, 650)
    camera = renderer.GetActiveCamera()
    camera.SetPosition(center.x, center.y, -500)
    camera.SetFocalPoint(center.x, center.y, center.z)
    camera.SetViewUp(0, 1, 0)
    camera.ParallelProjectionOn()
    camera.SetParallelScale(max(bounds.ylen*.72, bounds.xlen*.55))
    renderer.ResetCameraClippingRange()
    window.Render()
    capture = vtk.vtkWindowToImageFilter()
    capture.SetInput(window)
    capture.Update()
    pixels = vtk_to_numpy(capture.GetOutput().GetPointData().GetScalars())
    img = Image.fromarray(pixels.reshape(650,900,3)[::-1]).convert("RGB")
    draw = ImageDraw.Draw(img)
    xs, ys = ([-37,37], [79.7,95.7]) if name.startswith("P02") else (
        [-67.5 if "_0_" in name else 67.5], [18,28])
    for x in xs:
        for y in ys:
            renderer.SetWorldPoint(x,y,6,1)
            renderer.WorldToDisplay()
            u,v,_ = renderer.GetDisplayPoint()
            v = 649-v
            draw.ellipse((u-18,v-18,u+18,v+18), outline="#d52d18", width=4)
    draw.rectangle((0,0,900,55),fill="white")
    draw.text((12,6),name+"   |   BOTTOM FACE",fill="black",font=ImageFont.load_default(size=19))
    draw.text((12,31),f"{len(xs)*len(ys)} x M4*5*4   |   Install flush at circled holes only   |   Pilot D4.6 x 6 mm",fill="black",font=ImageFont.load_default(size=18))
    short = "P02" if name.startswith("P02") else ("P01-L" if "_0_" in name else "P01-R")
    img.save(folder/(short+"_M4.png"))
    window.Finalize()
