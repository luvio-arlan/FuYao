"""Original synthetic footage for FuYao editing trials. Blender 4.3, no assets."""

import bpy, bmesh, random, math, os
from math import pi, sin, cos, sqrt
from mathutils import Vector, Euler
from pathlib import Path
import numpy as np

if not bpy.app.background or not os.environ.get("RENDER"):
    raise RuntimeError("Use background Blender with RENDER set to a new output directory")
random.seed(143)
uniform = random.uniform
pick = random.choice
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.cycles.samples = int(os.getenv("SAMPLES", "6"))
scene.cycles.use_denoising = False
scene.cycles.use_adaptive_sampling = False
scene.cycles.sample_clamp_indirect = 2
scene.cycles.use_animated_seed = False
scene.cycles.max_bounces = 1
scene.cycles.diffuse_bounces = 0
scene.cycles.glossy_bounces = 1
scene.cycles.transmission_bounces = 0
scene.render.resolution_x = int(os.getenv("WIDTH", "896"))
scene.render.resolution_y = scene.render.resolution_x * 9 // 16
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = "JPEG"
scene.render.image_settings.quality = 98
scene.render.use_persistent_data = True
scene.render.dither_intensity = 0.45
scene.view_settings.view_transform = "Khronos PBR Neutral"
scene.render.fps = int(os.getenv("FPS", "60"))
root = Path(os.environ["RENDER"])
root.mkdir(parents=True, exist_ok=True)
world = bpy.data.worlds.new("Morning at sea")
world.use_nodes = True
scene.world = world
world.node_tree.nodes["Background"].inputs["Strength"].default_value = 0.0001


def linear(h):
    return tuple(((int(h[i : i + 2], 16) / 255 + 0.055) / 1.055) ** 2.4 for i in (0, 2, 4)) + (1.0,)


def mat(name, color, ambient=0.55, light=0.64):
    a = bpy.data.materials.new(name)
    a.cycles.emission_sampling = "NONE"
    a.use_nodes = True
    n = a.node_tree.nodes
    n.clear()
    join = a.node_tree.links.new
    out = n.new("ShaderNodeOutputMaterial")
    em = n.new("ShaderNodeEmission")
    em.inputs[0].default_value = linear(color)
    em.inputs[1].default_value = ambient
    if light:
        node = n.new("ShaderNodeBsdfDiffuse")
        node.inputs["Color"].default_value = tuple(x * light for x in linear(color))
        add = n.new("ShaderNodeAddShader")
        join(node.outputs[0], add.inputs[0])
        join(em.outputs[0], add.inputs[1])
        join(add.outputs[0], out.inputs[0])
    else:
        join(em.outputs[0], out.inputs[0])
    return a


def pure(name, color, power=1):
    return mat(name, color, power, 0)


def make(name, mesh, xyz=(0, 0, 0), parent=None):
    ob = bpy.data.objects.new(name, mesh)
    scene.collection.objects.link(ob)
    if parent:
        ob.parent = parent
    ob.location = xyz
    return ob


def shape(name, v, faces, m, xyz=(0, 0, 0), parent=None):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(v, [], faces)
    mesh.update()
    if m:
        mesh.materials.append(m)
    return make(name, mesh, xyz, parent)


cache = {}


def blob(xyz, scale, m, sub=2, parent=None, rot=None):
    k = (m.name, sub)
    if k not in cache:
        bm = bmesh.new()
        bmesh.ops.create_icosphere(bm, subdivisions=sub, radius=1.0)
        data = bpy.data.meshes.new(m.name)
        bm.to_mesh(data)
        bm.free()
        data.materials.append(m)
        cache[k] = data
    ob = make(m.name, cache[k], xyz, parent)
    ob.scale = scale
    if rot:
        ob.rotation_euler = rot
    return ob


def cylinder(p, r, h, m, n=20, top=None, parent=None):
    a = 2 * pi / n
    v = [
        (cos(a * i) * radius, sin(a * i) * radius, z)
        for radius, z in [(r, 0), (r if top == None else top, h)]
        for i in range(n)
    ]
    f = [(i, (i + 1) % n, (i + 1) % n + n, i + n) for i in range(n)]
    f.extend([tuple(reversed(range(n))), tuple(range(n, n * 2))])
    return shape(m.name, v, f, m, p, parent)


def box(xyz, scale, m, parent=None, az=0):
    v = [
        (x * scale[0] * 0.5, y * scale[1] * 0.5, z * scale[2] * 0.5)
        for z in (-1, 1)
        for x, y in [(-1, -1), (1, -1), (1, 1), (-1, 1)]
    ]
    f = [(i, (i + 1) % 4, 4 + (i + 1) % 4, 4 + i) for i in range(4)] + [(3, 2, 1, 0), (4, 5, 6, 7)]
    ob = shape(m.name, v, f, m, xyz, parent)
    ob.rotation_euler.z = az
    return ob


def cord(points, r, m, parent=None):
    data = bpy.data.curves.new("line", "CURVE")
    data.dimensions = "3D"
    data.bevel_depth = r
    data.bevel_resolution = 1
    s = data.splines.new("POLY")
    s.points.add(len(points) - 1)
    for a, b in zip(s.points, points):
        a.co = (*b, 1)
    data.materials.append(m)
    return make(m.name, data, parent=parent)


def lerp(a, b, f):
    return a * (1 - f) + b * f


def ramp(name, colors):
    a = bpy.data.materials.new(name)
    a.cycles.emission_sampling = "NONE"
    a.use_nodes = True
    n = a.node_tree.nodes
    n.clear()
    join = a.node_tree.links.new
    out = n.new("ShaderNodeOutputMaterial")
    em = n.new("ShaderNodeEmission")
    pos = n.new("ShaderNodeNewGeometry")
    xyz = n.new("ShaderNodeSeparateXYZ")
    mapping = n.new("ShaderNodeMapRange")
    mapping.inputs[1].default_value = -15
    mapping.inputs[2].default_value = 120
    c = n.new("ShaderNodeValToRGB")
    cr = c.color_ramp
    cr.elements.remove(cr.elements[1])
    for i, (position, hx) in enumerate(colors):
        e = cr.elements.new(position) if i else cr.elements[0]
        e.position = position
        e.color = linear(hx)
    join(pos.outputs["Position"], xyz.inputs[0])
    join(xyz.outputs["Z"], mapping.inputs[0])
    join(mapping.outputs[0], c.inputs[0])
    join(c.outputs[0], em.inputs[0])
    join(em.outputs[0], out.inputs[0])
    return a


# Camera and golden directional light
camera_data = bpy.data.cameras.new("Lens")
camera_data.sensor_width = 36
camera = make("Drift", camera_data)
scene.camera = camera
camera_data.clip_end = 600
camera_data.clip_start = 0.045
light = bpy.data.lights.new("Coastal sun", "SUN")
light.energy = 4.04
light.angle = 0.02
light.color = (1.0, 0.85, 0.68)
sun = make("Summer", light, (-10, -4, 13))
sun.rotation_euler = Vector((10, 1.5, -10)).to_track_quat("-Z", "Y").to_euler()
sky = blob(
    (0, 0, 0),
    (250, 250, 250),
    ramp("Sky", [(0, "f9b28a"), (0.135, "ffe1af"), (0.285, "ffebd3"), (0.55, "8fd9e7"), (1, "4484ce")]),
    4,
)
sky.visible_shadow = False
solar = blob((-68, 180, 22), (10, 10, 10), pure("Disk", "ffe799", 2.6), 4)
solar.visible_shadow = False
# Scattered banks of clouds and layers of distant cliffs.
cloud = mat("Cream", "FFEDD7", 0.8, 0.29)
for x, y, z, size in [
    (-47, 73, 17, 5),
    (-18, 92, 23, 7),
    (7, 62, 13, 4),
    (36, 79, 11, 5),
    (-68, 48, 22, 7),
    (70, 33, 16, 7),
    (38, 89, 25, 3),
    (60, -8, 19, 4),
    (-85, 14, 9, 4),
    (-55, -62, 18, 6),
]:
    for i in range(10):
        a = uniform(0.3, 1.1) * size
        ob = blob(
            (x + uniform(-1, 1) * size, y + uniform(-0.7, 0.7) * size, z + 0.44 * a),
            (1.34 * a, 0.72 * a, 0.54 * a),
            cloud,
            2,
        )
        ob.visible_shadow = False
for d, col in [(108, "F3C8A8"), (85, "D0B8AC"), (59, "939FAC"), (39, "597E91")]:
    m = mat("Cape" + col, col, 0.87, 0.20)
    for i in range(24):
        angle = 2 * pi * i / 24 + uniform(-0.07, 0.07)
        if i in (5, 6, 7, 8) and d <= 59:
            continue
        a = uniform(0.07, 0.195) * d
        z = a * uniform(0.5, 1.1)
        ob = blob(
            (cos(angle) * d, sin(angle) * d, -0.45 * z),
            (a * 1.72, a, z),
            m,
            2,
            rot=(0, uniform(-0.6, 0.6), angle + 1.5),
        )
        ob.visible_shadow = False


# Ocean surface, world-space waves and shallow water by the rocks.
def seawater():
    a = bpy.data.materials.new("Water")
    a.cycles.emission_sampling = "NONE"
    a.use_nodes = True
    n = a.node_tree.nodes
    n.clear()
    join = a.node_tree.links.new
    out = n.new("ShaderNodeOutputMaterial")
    col = n.new("ShaderNodeAttribute")
    col.attribute_name = "tide"
    glow = n.new("ShaderNodeEmission")
    join(col.outputs[0], glow.inputs[0])
    glow.inputs[1].default_value = 0.83
    reflect = n.new("ShaderNodeBsdfAnisotropic")
    reflect.inputs["Roughness"].default_value = 0.018
    reflect.inputs["Color"].default_value = (0.15, 0.225, 0.26, 1)
    add = n.new("ShaderNodeAddShader")
    join(glow.outputs[0], add.inputs[0])
    join(reflect.outputs[0], add.inputs[1])
    join(add.outputs[0], out.inputs[0])
    return a


N = 274
axes = np.linspace(-1, 1, N)
axes = axes * 13 + axes**9 * 90
xx, yy = np.meshgrid(axes, axes)
x = xx.ravel()
y = yy.ravel() + 2.0
verts = np.stack((x, y, np.zeros(N * N)), axis=1).astype(np.float32)
faces = [(k, k + 1, k + N + 1, k + N) for j in range(N - 1) for k in range(j * N, (j + 1) * N - 1)]
sea = shape("Tide", verts.tolist(), faces, seawater())
mesh = sea.data
mesh.polygons.foreach_set("use_smooth", np.ones(len(faces), dtype=bool))
depth = mesh.color_attributes.new(name="tide", type="FLOAT_COLOR", domain="POINT")


def gradient(a, b, t):
    return np.array(linear(a))[None, :] * (1.0 - t[:, None]) + np.array(linear(b))[None, :] * t[:, None]


zdist = np.sqrt(((x - 3.2) / 1.18) ** 2 + ((y - 5.6) / 0.94) ** 2)
shallow = np.exp(-np.maximum(zdist - 3, 0) * 0.696)
bank = np.exp(-np.sqrt(((x + 6) / 1.3) ** 2 + ((y - 6) / 1.1) ** 2) * 0.73)
haze = np.clip((y + 3.0) / 30.0, 0, 1)
tint = gradient("006891", "3ECDCB", np.clip(0.23 + 0.19 * np.sin(x * 0.26 + y * 0.46) + 0.25 * haze, 0, 1))
tint = lerp(tint, np.array(linear("82EFDC"))[None, :], np.clip(shallow + bank, 0, 1)[:, None])
tint = lerp(tint, np.array(linear("C8D1BE"))[None, :], np.clip((y - 15) / 30.0, 0, 1)[:, None])


def wavex(x, y, t):
    return (
        0.079 * np.sin(1.46 * x + 1.74 * y - 1.40 * t)
        + 0.048 * np.sin(-0.67 * x + 2.88 * y + 1.26 * t)
        + 0.026 * np.sin(3.9 * x - 3.2 * y - 2.3 * t)
        + 0.012 * np.sin(5.38 * x + 7.67 * y - 3.57 * t)
    )


def ocean(t, bx, by):
    verts[:, 2] = wavex(x, y, t)
    dist = np.hypot((x - bx) / 1.58, (y - by) * 1.3)
    dark = 1.0 - 0.55 * np.clip((1.20 - dist) * 2.0, 0.0, 1.0)
    foam = np.clip((verts[:, 2] - 0.075) * 4.0, 0.0, 0.32)
    foam += np.clip(np.cos(zdist * 12 + 5 * t) * 0.7 + 0.16, 0, 0.8) * np.exp(-((zdist - 3.16) ** 2) * 3.3)
    foam += (
        np.exp(-np.abs((0.25 * (bx - x) + 0.28) - np.abs(y - by)) * 11.0)
        * np.clip(0.8 * (bx - x), 0, 1)
        * np.clip(0.99 - (bx - x) * 0.14, 0, 1)
    )
    color = lerp(tint * dark[:, None], np.array(linear("E4FDFB"))[None, :], np.clip(foam, 0, 1)[:, None])
    color[:, 3] = 1
    mesh.vertices.foreach_set("co", verts.ravel())
    depth.data.foreach_set("color", np.ascontiguousarray(color, np.float32).ravel())
    mesh.update()


# Granite headlands and pines.
stone = [mat("Stone" + h, h) for h in ("34465C", "526273", "536671", "435062", "735E5E", "72777B")]
leaf = [mat("Leaf" + h, h, 0.42, 0.82) for h in ("094846", "196961", "287D63", "528A61", "849C60", "8DB969")]
grass = mat("Moss", "A4C66D")
sand = mat("Shell", "FCC87C")
wood = mat("Oak", "965047")
isle = (3.25, 5.6)


def rock(x, y, z, r, h):
    return blob(
        (x, y, z),
        (r * uniform(0.72, 1.17), r * uniform(0.7, 1.13), h),
        pick(stone),
        1 if r < 0.46 else 2,
        rot=(uniform(-0.32, 0.30), uniform(-0.4, 0.3), uniform(0, pi)),
    )


def pine(x, y, z, h):
    cylinder((x, y, z - 0.12 * h), 0.065 * h, 0.55 * h, wood, 7)
    for lev in range(3):
        cylinder(
            (x, y, z + h * (0.18 + 0.188 * lev)),
            h * (0.26 - 0.05 * lev),
            h * (0.48 - 0.03 * lev),
            leaf[min(5, lev + idx)],
            7,
            top=0.008,
        )


for cx, cy, r in [(3.25, 5.6, 3.33), (-6.4, 6.3, 1.52), (-11.25, 2.6, 2.15), (12, 0, 1.33)]:
    blob((cx, cy, -0.13), (1.13 * r, 0.97 * r, 0.51 * r), sand, 3)
    blob((cx, cy, 0.15), (1.03 * r, 0.84 * r, 0.56 * r), grass, 3)
    for i in range(int(17 * r)):
        a = 2 * pi * i / (int(17 * r))
        q = uniform(0.9, 1.09) * r
        if 0.12 < sin(a + 2.5) < 0.63 and cos(a + 2.5) > 0:
            continue
        rock(
            cx + 1.04 * q * cos(a),
            cy + 0.88 * q * sin(a),
            0.035,
            uniform(0.14, 0.32) * r,
            uniform(0.117, 0.33) * r,
        )
    for i in range(int(15 * r)):
        a = uniform(0, 2 * pi)
        q = uniform(1.08, 1.38) * r
        rock(cx + 1.05 * q * cos(a), cy + 0.83 * q * sin(a), -0.015, uniform(0.08, 0.44), uniform(0.11, 0.28))
    for i in range(int(9 * r)):
        a = uniform(0, 2 * pi)
        q = uniform(0.41, 0.85)
        if r > 3 and sin(a) < 0.08:
            continue
        idx = pick([0, 0, 1, 2, 3])
        pine(
            cx + r * q * cos(a),
            cy + 0.8 * r * q * sin(a),
            r * 0.52 * sqrt(1 - q * q),
            uniform(0.22, 0.65) * r,
        )
    for i in range(int(14 * r)):
        a = uniform(0, 2 * pi)
        q = uniform(0.52, 0.92)
        if r > 3 and sin(a) < -0.04 and abs(cos(a)) < 0.937:
            continue
        blob(
            (cx + r * q * cos(a), cy + 0.8 * r * q * sin(a), r * 0.56 * sqrt(1 - q * q)),
            (0.41, 0.38, 0.34),
            pick(leaf[2:]),
            2,
        )
# Keeper's house, masonry, lantern and a small jetty.
cream = mat("Limestone", "FFF3D4", 0.49, 0.62)
red = mat("Signal vermilion", "ED4328", 0.51, 0.81)
warm = mat("Sun sail", "FFB847", 0.76, 0.71)
metal = mat("Rail", "153047", 0.55, 0.67)
trim = mat("Trim", "076674", 0.54, 0.68)
lens = pure("Fresnel lamp", "FFCA5C", 3.7)
lit = pure("Glow", "FFE294", 1.45)
cx, cy = 3.4, 5.65
cz = 1.96
base = make("Beacon", None, (cx, cy, cz))
base.rotation_euler.z = -0.22


def drum(z, r, h, m, top=None, n=32):
    return cylinder((0, 0, z), r, h, m, n, top, base)


drum(-0.42, 1.15, 0.66, stone[1], 1.0)
drum(0.15, 1.0, 0.15, cream, 0.96)
for i in range(5):
    drum(0.3 + i * 0.73, 0.91 - 0.062 * i, 0.73, cream if i % 2 == 0 else red, 0.91 - 0.062 * (i + 1))
drum(3.94, 0.65, 0.29, cream, 0.89)
drum(4.20, 0.95, 0.13, metal)
drum(4.32, 0.57, 0.16, red)
drum(4.46, 0.508, 0.82, lens)
drum(5.255, 0.67, 0.08, metal)
drum(5.335, 0.74, 0.59, red, 0.095)
drum(5.885, 0.10, 0.19, metal, 0.05)
drum(6.065, 0.034, 0.38, metal, 0.02, 8)
blob((0, 0, 6.47), (0.082, 0.082, 0.082), warm, 2, base)
for i in range(12):
    a = i * pi / 6
    if i % 2 == 0:
        cylinder((0.5 * cos(a), 0.5 * sin(a), 4.45), 0.052, 0.84, metal, 6, parent=base)
    cylinder((0.855 * cos(a), 0.855 * sin(a), 4.31), 0.026, 0.39, metal, 6, parent=base)
for z in [4.50, 4.69]:
    cord([(0.86 * cos(i * pi / 12), 0.86 * sin(i * pi / 12), z) for i in range(25)], 0.024, metal, base)
for i in range(6):
    a = pi / 3 * i
    for z, r in [(1.75, 0.795), (3.44, 0.636)]:
        box((r * cos(a), r * sin(a), z), (0.08, 0.25, 0.34), metal, base, a)
        box(((r + 0.035) * cos(a), (r + 0.035) * sin(a), z), (0.06, 0.163, 0.255), lit, base, a)
box((0, -0.865, 0.68), (0.51, 0.12, 0.76), trim, base)
box((0, -0.934, 0.69), (0.34, 0.038, 0.64), wood, base)
for i in range(7):
    box((0, -1.0 - 0.168 * i, 0.26 - 0.107 * i), (0.65, 0.18, 0.125), cream, base)


def cabin(x, y, z, angle):
    a = make("Keeper", None, (x, y, z))
    a.rotation_euler.z = angle
    box((0, 0, 0.38), (1.68, 1.14, 1.18), cream, a)
    shape(
        "End",
        [(-0.84, y, h) for y, h in [(-0.57, 0.955), (0.57, 0.955), (0, 1.42)]]
        + [(0.84, y, h) for y, h in [(-0.57, 0.955), (0.57, 0.955), (0, 1.42)]],
        [(0, 1, 2), (3, 5, 4)],
        cream,
        parent=a,
    )
    for v in [-1, 1]:
        ob = box((0, 0.33 * v, 1.17), (1.98, 0.865, 0.12), red, a)
        ob.rotation_euler.x = -v * 0.665
        box((v * 0.53, -0.57, 0.65), (0.32, 0.06, 0.35), metal, a)
        box((v * 0.53, -0.61, 0.65), (0.245, 0.04, 0.27), lit, a)
    box((0, -0.6, 0.40), (0.32, 0.084, 0.73), trim, a)
    box((0.54, 0.25, 1.56), (0.23, 0.24, 0.65), cream, a)
    box((0.54, 0.25, 1.9), (0.295, 0.29, 0.09), metal, a)


cabin(1.55, 4.93, 1.43, 0.29)
cabin(5.24, 4.61, 1.23, -0.65)
for i in range(15):
    box((2.6, 2.42 - i * 0.18, 0.50), (0.95, 0.173, 0.126), wood)
    if i % 4 == 0:
        for v in [-1, 1]:
            cylinder((2.6 + 0.421 * v, 2.42 - i * 0.18, -0.22), 0.059, 0.99, metal, 9)
            cylinder((2.6 + 0.421 * v, 2.42 - i * 0.18, 0.76), 0.063, 0.077, cream, 9)
# Breakwater path and fence.
for i in range(7):
    box((2.99 - 0.056 * i, 3.61 - i * 0.184, 1.66 - i * 0.169), (0.72, 0.213, 0.185), sand)
for side in [-1, 1]:
    ps = []
    for i in range(5):
        a = side * (0.58 + 0.26 * i)
        x0, y0 = 3.27 + 2.92 * sin(a), 5.41 - 2.24 * cos(a)
        cylinder((x0, y0, 0.685), 0.053, 0.60, wood, 8)
        ps.append((x0, y0, 1.21))
    cord(ps, 0.032, wood)
# A clinker-built hull and wind-filled sails. All parts ride the same
# local water height and slope, with a damped pitch and slight heel.
hull = mat("Enamel", "075064", 0.47, 0.76)
pink = mat("Canvas", "F63A28", 0.63, 0.72)
ivory = mat("Canvas white", "FFF6D4", 0.58, 0.70)
marigold = mat("Twill", "FFA12E", 0.56, 0.82)
boat = make("Tern", None)


def plank(z, h, size0, size1, m):
    V = []
    for height, f in [(z, size0), (z + h, size1)]:
        for j in range(48):
            a = 2 * pi * j / 48
            u = cos(a)
            V.append((1.61 * f * u, 0.568 * f * sin(a) * (1 - 0.31 * u), height + (0.085 * u**4 + 0.038 * u)))
    faces = [(i, (i + 1) % 48, (i + 1) % 48 + 48, i + 48) for i in range(48)]
    faces.append(tuple(range(48, 96)))
    return shape(m.name, V, faces, m, parent=boat)


plank(-0.31, 0.47, 0.66, 0.98, hull)
plank(0.16, 0.075, 0.98, 1.01, warm)
plank(0.235, 0.135, 1.01, 1.065, ivory)
plank(0.37, 0.038, 1.065, 1.07, wood)
plank(0.404, 0.015, 0.926, 0.929, sand)
for side in [-1, 1]:
    for j in range(3):
        x0 = 0.32 + j * 0.26
        y0 = side * (0.574 - 0.147 * x0)
        blob((x0, y0, 0.309), (0.05, 0.022, 0.052), metal, 2, boat)
box((-0.44, 0.025, 0.535), (0.78, 0.73, 0.27), ivory, boat)
box((-0.46, 0.025, 0.688), (0.85, 0.809, 0.065), hull, boat)
for i in range(3):
    box((-0.677 + 0.227 * i, -0.35, 0.567), (0.158, 0.026, 0.118), metal, boat)
cylinder((0.138, 0, 0.387), 0.047, 3.22, wood, 10, top=0.029, parent=boat)
cord([(0.14, 0, 3.53), (1.66, 0, 0.5)], 0.012, metal, boat)
cord([(0.14, 0, 3.51), (-1.45, 0, 0.502)], 0.012, metal, boat)
cord([(0.15, 0, 1), (-1.42, 0.106, 0.929)], 0.034, wood, boat)


def sail(back=True):
    v = []
    f = []
    inds = []
    n, m = 18, 18
    for i in range(n + 1):
        t = i / n
        for j in range(m + 1):
            s = j / m
            if back:
                x = 0.084 - s * 1.52 * (1 - t)
                y = -0.30 * sin(pi * s) * (1 - t) ** 0.67 + 0.109 * s * (1 - t)
                z = 1.039 + t * 2.32 - 0.072 * s * (1 - t)
            else:
                x = 0.218 + s * 1.328 * (1 - t)
                y = -0.048 - 0.189 * sin(pi * s) * (1 - t) ** 0.58
                z = 0.748 + t * 2.451 - 0.078 * s * (1 - t)
            v.append((x, y, z))
            if j > 0 and i > 0:
                k = i * (m + 1) + j
                f.append((k - m - 2, k - m - 1, k, k - 1))
                if back:
                    inds.append(1 if i in (5, 6) else 2 if i == 4 else 0)
                else:
                    inds.append(1 if i in (3, 4) else 0)
    ob = shape("Full sail", v, f, None, parent=boat)
    for ma in [pink, ivory, marigold] if back else [ivory, marigold]:
        ob.data.materials.append(ma)
    for face, idx in zip(ob.data.polygons, inds):
        face.material_index = idx
        face.use_smooth = True
    return ob


aft = sail()
jib = sail(False)
pennant = shape(
    "Pennant", [(0.138, 0, 3.6), (-0.485, 0.021, 3.51), (0.138, 0.021, 3.395)], [(0, 1, 2)], red, parent=boat
)
blob((0.138, 0, 3.62), (0.063, 0.063, 0.063), warm, 2, boat)
spray = mat("Sea spray", "BCF8F6", 0.93, 0.25)
splashes = []
for i in range(94):
    phase = uniform(0, 2.2)
    splashes.append(
        (blob((0, 0, 0), (0.1, 0.1, 0.1), spray, 1, boat), phase, (-1 if i % 2 else 1), uniform(0.035, 0.095))
    )
# Gulls are built from jointed tapered wings.
flock = []
for k in range(6):
    bird = make("Gull", None)
    blob((0, 0, 0), (0.205, 0.069, 0.078), cream, 2, bird)
    blob((0.154, 0, 0.052), (0.081, 0.066, 0.078), cream, 2, bird)
    blob((0.24, 0, 0.044), (0.081, 0.033, 0.021), marigold, 1, bird)
    shape(
        "Tapered tail",
        [(-0.12, 0, 0), (-0.3, 0.08, 0.04), (-0.307, -0.08, 0.04)],
        [(0, 1, 2)],
        cream,
        parent=bird,
    )
    wings = []
    for sgn in (-1, 1):
        wing = shape(
            "Wing",
            [(0.113, 0, 0.03), (0.096, sgn * 0.306, 0.073), (-0.096, sgn * 0.31, 0.068), (-0.146, 0, 0)],
            [(0, 1, 2, 3)],
            ivory,
            parent=bird,
        )
        ext = make("Elbow", None, (0, sgn * 0.31, 0.07), wing)
        shape(
            "Primary",
            [(0.096, 0, 0), (-0.012, sgn * 0.216, -0.117), (-0.144, sgn * 0.248, -0.144), (-0.096, 0, 0)],
            [(0, 1, 2, 3)],
            cream,
            parent=ext,
        )
        shape(
            "Tip",
            [(-0.008, sgn * 0.213, -0.114), (-0.218, sgn * 0.396, -0.261), (-0.144, sgn * 0.245, -0.14)],
            [(0, 1, 2)],
            metal,
            parent=ext,
        )
        wings.append((wing, ext, sgn))
    flock.append((bird, wings))


def cast(t, bx, by):
    elev = wavex(bx, by, t)
    slope = (wavex(bx + 1, by, t) - wavex(bx - 1, by, t)) / 2
    boat.location = (bx, by, 0.061 + 0.6 * elev)
    boat.rotation_euler = Euler(
        (-0.073 + 0.047 * sin(1.7 * t), -0.71 * slope + 0.017 * cos(1.8 * t), 0.114 + 0.033 * sin(0.86 * t))
    )
    aft.rotation_euler.z = 0.057 * sin(2.501 * t)
    jib.rotation_euler.z = 0.059 * sin(1.96 * t + 0.7)
    pennant.rotation_euler.z = 0.23 * sin(t * 4.1) + 0.04 * sin(t * 6.7)
    for ob, phase, sgn, a in splashes:
        u = (phase + 0.7 * t) % 2.2
        ob.location = (
            1.49 - u * 1.75,
            sgn * (0.31 + 0.354 * u + 0.068 * sin(phase * 321)),
            0.04 + 0.1 * sin(4 * u) * math.exp(-2 * u),
        )
        h = a * (1 - u / 2.2) ** 0.33 * (1 + 0.43 * sin(t * 3.7 + phase * 351))
        ob.scale = (3.2 * h, h, 0.832 * h)
    for k, (ob, wings) in enumerate(flock):
        f = t * 3.6 + k * 2.43
        a = 0.159 * t + 1.0 - k * 0.137
        ob.location = (3.36 + 7.8 * cos(a), 5.46 + 6.51 * sin(a), 5.74 + 0.35 * sin(a * 2 + k) + 0.32 * k)
        ob.rotation_euler.z = a + pi / 2
        ob.rotation_euler.y = 0.039 * sin(f)
        ob.rotation_euler.x = 0.208 * sin(0.68 * t + k)
        for wing, tip, sgn in wings:
            wing.rotation_euler.x = sgn * (0.29 + 0.307 * sin(f) + 0.07 * sin(f * 2))
            tip.rotation_euler.x = sgn * (0.211 + 0.175 * sin(f - 0.67))


def set_camera(eye, look, lens, roll=0):
    camera.location = eye
    camera.rotation_euler = (
        (Vector(look) - Vector(eye)).to_track_quat("-Z", "Y") @ Euler((0, 0, roll)).to_quaternion()
    ).to_euler()
    camera.data.lens = lens


def frame(i):
    t = i / float(scene.render.fps)
    k = int(t // 4)
    u = (t % 4) / 4
    bx = -4.92 + 0.331 * t
    by = -2.97 + 0.061 * t
    ocean(t, bx, by)
    cast(t, bx, by)
    if k == 0:
        set_camera((4.0 - 2.4 * u, -20.0 + 1.44 * u, 6.81 - 1.04 * u), (0.14, 3.38, 3.22), 35.0 + 1.2 * u)
    elif k == 1:
        set_camera((bx - 3.84 + u * 1.6, by - 6.9, 1.22 + 0.46 * u), (bx + 0.58, by + 0.3, 1.88), 31.6)
    elif k == 2:
        set_camera((-2.6 + 1.33 * u, -3.2, 7.3 + 1.2 * u), (3.21, 5.64, 6.36), 41.0)
    elif k == 3:
        set_camera((bx - 1.77, by - 3.4, 7.1 + 1.42 * u), (bx + 0.25, by, 0.86), 43.0, 0.15 - 0.167 * u)
    elif k == 4:
        set_camera((14.3 - 2 * u, -9.71 - 2.25 * u, 3.3 + 0.4 * u), (1.2, 3, 3.4), 32.8)
    elif k == 5:
        set_camera((bx + 2.8 - 1.65 * u, by - 4.0, 1.49 + 0.64 * u), (bx + 0.18, by, 1.06), 30.0)
    elif k == 6:
        set_camera((-2.3 + 1.72 * u, -2.2 + 0.66 * u, 4.55 - 0.8 * u), (3.23, 5.4, 2.02), 45.0)
    elif k == 7:
        set_camera((7.34 + 1.5 * u, 1.27 + u, 11.51 + 0.87 * u), (3.28, 5.0, 5.64), 27.0, -0.11 + 0.085 * u)
    else:
        set_camera((9.31 - 1.8 * u, -16.0 - 4.14 * u, 6.65 + 2.57 * u), (2.4, 4.47, 3.24), 35.0 - 2 * u)
    scene.render.filepath = str(root / f"{i:05d}.jpg")
    bpy.ops.render.render(write_still=True)


if __name__ == "__main__":
    arg = os.getenv("FRAMES", "0")
    if ":" in arg:
        first, end = map(int, arg.split(":"))
        indices = range(first, end)
    else:
        indices = list(map(int, arg.split(",")))
    for i in indices:
        if not 0 <= i < scene.render.fps * 36:
            raise ValueError("Frame outside the 36 second fixture")
        target = root / f"{i:05d}.jpg"
        if not target.exists():
            frame(i)
