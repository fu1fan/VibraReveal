"""Linear Kirchhoff plate check in N and mm. Requires cadquery, triangle, scikit-fem."""
from pathlib import Path
import cadquery as cq
import numpy as np
import triangle
from skfem import Basis, BilinearForm, ElementTriMorley, MeshTri, asm, condense, solve
from skfem.helpers import dd, ddot, trace

folder = Path(__file__).resolve().parent
shape = cq.importers.importStep(str(folder/"A03_cover_2p8.step")).val()
face = min((f for f in shape.Faces() if f.BoundingBox().ylen < 1e-5), key=lambda f: f.Center().y)
vertices, segments, holes = [], [], []
for wire in [face.outerWire(), *face.innerWires()]:
    offset = len(vertices)
    points, _ = wire.sample(max(32, round(wire.Length()/.45)))
    vertices.extend((p.x, p.z) for p in points)
    segments.extend((offset+i, offset+(i+1)%len(points)) for i in range(len(points)))
    if offset:
        pts, cells = cq.Face.makeFromWires(wire).tessellate(.05)
        largest = max(cells, key=lambda t: (pts[t[1]]-pts[t[0]]).cross(pts[t[2]]-pts[t[0]]).Length)
        holes.append(np.mean([[pts[i].x, pts[i].z] for i in largest], axis=0))

@BilinearForm
def bending(u, v, w):
    nu = .35
    return (1-nu)*ddot(dd(u), dd(v)) + nu*trace(dd(u))*trace(dd(v))

for max_area in (2., 1.):
    data = triangle.triangulate(dict(vertices=vertices, segments=segments, holes=holes),
                                f"pq25a{max_area}")
    mesh = MeshTri(data["vertices"].T, data["triangles"].T).remove_unused_nodes()
    basis = Basis(mesh, ElementTriMorley())
    assert abs(basis.dx.sum() - face.Area()) < 5, basis.dx.sum()
    def rim(x, z, radius):
        nodes = np.flatnonzero(abs(np.hypot(mesh.p[0]-x, mesh.p[1]-z)-radius)<1e-5)
        assert len(nodes) >= 32
        return basis.nodal_dofs[0, nodes]
    supports = np.concatenate([rim(x,z,1.75) for x in (-34.1,56.5) for z in (38,106)])
    force = np.zeros(basis.N)
    for x in (-10,10):
        for z in (62,82):
            nodes = rim(x,z,1.4)
            force[nodes] = .25/len(nodes)
    assert np.isclose(force.sum(),1)
    for thickness in (3.,2.8):
        stiffness = 2500*thickness**3/(12*(1-.35**2))
        delta = solve(*condense(stiffness*asm(bending,basis),force,D=supports))
        assert np.isfinite(delta).all()
        print(f"mesh {max_area:g} mm2; t={thickness:g} mm; max |w| per N: "
              f"{np.max(abs(delta[basis.nodal_dofs])):.5f} mm",flush=True)
