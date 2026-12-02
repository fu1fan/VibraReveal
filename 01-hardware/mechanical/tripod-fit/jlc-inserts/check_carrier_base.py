"""Linear Kirchhoff plate check in N and mm. Requires cadquery, triangle, scikit-fem."""
from pathlib import Path
import cadquery as cq
import numpy as np
import triangle
from skfem import Basis, BilinearForm, ElementTriMorley, MeshTri, asm, condense, solve
from skfem.helpers import dd, ddot, trace

folder = Path(__file__).resolve().parent
@BilinearForm
def bending(u, v, w):
    nu = .35
    return (1-nu)*ddot(dd(u), dd(v)) + nu*trace(dd(u))*trace(dd(v))

def analyze(name, ordinate, supports_xy, load_cases):
    part = cq.importers.importStep(str(folder/f"{name}_4mm.step")).val()
    normal = 'ylen' if ordinate == 'z' else 'zlen'
    face = max((f for f in part.Faces() if getattr(f.BoundingBox(),normal)<1e-5), key=lambda f:f.Area())
    vertices, segments, holes = [], [], []
    for wire in [face.outerWire(), *face.innerWires()]:
        offset = len(vertices)
        points, _ = wire.sample(max(32, round(wire.Length()/.45)))
        vertices.extend((p.x, getattr(p, ordinate)) for p in points)
        segments.extend((offset+i, offset+(i+1)%len(points)) for i in range(len(points)))
        if offset:
            pts, cells = cq.Face.makeFromWires(wire).tessellate(.05)
            largest = max(cells, key=lambda t: (pts[t[1]]-pts[t[0]]).cross(pts[t[2]]-pts[t[0]]).Length)
            holes.append(np.mean([[pts[i].x, getattr(pts[i], ordinate)] for i in largest], axis=0))
    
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
        supports = np.concatenate([rim(x,y,2.2) for x,y in supports_xy])
        stiffness = 2500*4**3/(12*(1-.35**2))
        K = stiffness*asm(bending,basis)
        for title, loads in load_cases:
            f = np.zeros(basis.N)
            for x,y,r,load in loads:
                nodes = rim(x,y,r)
                f[nodes] += load/len(nodes)
            u = solve(*condense(K,f,D=supports))
            assert np.isfinite(u).all()
            print(name,title,max_area,"max mm",round(abs(u[basis.nodal_dofs]).max(),4),flush=True)

analyze("A01_H_board_adapter","z",[(x,z) for x in (-67,67) for z in (37,90)],
        [(f"touch 5N {z}",[(-78.5,z,1.7,5)]) for z in (14.55,129.45)]+
        [("touch 5N right upper",[(78.5,129.45,1.7,5)]),("touch 5N right lower",[(78.5,14.55,1.7,5)])])
analyze("A02_base","y",[(x,y) for x in (-20,20) for y in (50,80)],
        [("rear 6N, camera and side lamp 4N",
          [(x,y,2.2,1.5) for x in (-67.5,67.5) for y in (18,28)] +
          [(x,y,2.2,1.5 if x<0 else .5) for x in (-37,37) for y in (79.7,95.7)])])
