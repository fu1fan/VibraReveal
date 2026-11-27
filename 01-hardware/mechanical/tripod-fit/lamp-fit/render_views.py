from pathlib import Path
import argparse

import cadquery as cq
import vtk
from PIL import Image
from vtk.util.numpy_support import vtk_to_numpy


parser = argparse.ArgumentParser()
parser.add_argument("--folder", type=Path, default=Path(__file__).resolve().parent)
parser.add_argument("--compact", action="store_true")
parser.add_argument("--profiles", type=Path)
options = parser.parse_args()
folder = options.folder
assembly = cq.Assembly.load(str(folder / "system_REFERENCE.step"))
scene = vtk.vtkRenderer()
scene.SetBackground(.94, .96, .97)
scene.SetUseDepthPeeling(True)
scene.SetMaximumNumberOfPeels(80)
window = vtk.vtkRenderWindow()
window.SetOffScreenRendering(True)
window.SetMultiSamples(0)
window.SetAlphaBitPlanes(1)
window.SetSize(1800, 1500)
window.AddRenderer(scene)
actors = {}
for shape, path, location, color in assembly:
    name = path.split("/")[-1]
    mapper = vtk.vtkPolyDataMapper()
    mapper.SetInputData(shape.moved(location).toVtkPolyData(.05, .14))
    mapper.ScalarVisibilityOff()
    actor = vtk.vtkActor()
    actor.SetMapper(mapper)
    tint = color.toTuple() if color else (.65, .69, .73, 1)
    if name.startswith("REF_low_head_M3x6"):
        tint = (1, .54, .12, 1)
    if name.startswith("REF_VL49_emitting"):
        tint = (.88, .91, .88, 1)
    prop = actor.GetProperty()
    prop.SetColor(*tint[:3])
    prop.SetOpacity(tint[3])
    prop.SetAmbient(.24)
    prop.SetDiffuse(.76)
    prop.SetSpecular(.18)
    prop.SetSpecularPower(28)
    scene.AddActor(actor)
    actors[name] = actor


def render(filename, center, direction, scale):
    camera = scene.GetActiveCamera()
    camera.SetFocalPoint(*center)
    camera.SetPosition(*(value + offset for value, offset in zip(center, direction)))
    camera.SetViewUp(0, 0, 1)
    camera.ParallelProjectionOn()
    camera.SetParallelScale(scale)
    scene.ResetCameraClippingRange()
    window.Render()
    capture = vtk.vtkWindowToImageFilter()
    capture.SetInput(window)
    capture.ReadFrontBufferOff()
    capture.Update()
    pixels = vtk_to_numpy(capture.GetOutput().GetPointData().GetScalars())
    Image.fromarray(pixels.reshape(1500, 1800, 3)[::-1]).resize(
        (1200, 1000), Image.Resampling.LANCZOS
    ).save(folder / filename)


if options.profiles:
    folder = options.profiles
    render("profile.png", (0, 73, 65), (500, 0, 0), 84)
    for name, actor in actors.items():
        if name.startswith(("P01_", "LCD_direct_", "P02_")):
            actor.GetProperty().SetColor(*((.13,.52,.54) if name.startswith("P01_") else
                                           (.98,.61,.12) if name.startswith("LCD_direct_") else (.18,.28,.38)))
    render("assembly.png", (0, 66, 68), (290, 390, 175), 98)
    for name, actor in actors.items():
        actor.SetVisibility(name.startswith(("P01_", "LCD_direct_", "REF_LCD", "A01_", "A02_", "angle_base_")))
    render("screen-brace.png", (67, 20, 51), (460, 110, 95), 62)
    raise SystemExit

render("lamp-installed.png", (0, 57, 75), (270, 380, 160), 115)
for name, actor in actors.items():
    actor.SetVisibility(name.startswith(("P02_", "REF_two_point_shoe", "REF_insert_",
                                         "REF_low_head_", "REF_OV9281", "camera_stock_",
                                         "camera_front_", "camera_rear_M2", "camera_insulating_")))
if options.compact:
    render("shoe-access.png", (-38, 125, 50), (-200, 350, 300), 44)
    for actor in actors.values():
        actor.SetVisibility(True)
    render("lamp-front.png", (0, 75, 67), (0, 480, 0), 85)
else:
    render("shoe-access.png", (0, 118, 86), (340, 170, 470), 30)
