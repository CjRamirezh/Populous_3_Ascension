# Convert a Meshy "texture_fbx" download (FBX + base colour / normal / roughness /
# metallic PNGs) to the glb layout the fitters read (same as a Meshy glb download:
# one mesh, one Principled material with base colour, normal and metal/rough).
#   FBX=<.../x_texture.fbx> OUT=<x_texture.glb> blender -b -P tools/blender/convert_meshy_fbx.py
import bpy, os, sys
fbx = os.environ["FBX"]; out = os.environ["OUT"]
base = fbx[:-4]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.fbx(filepath=fbx)
obs = [o for o in bpy.context.scene.objects if o.type == "MESH"]
print("MESHES", [(o.name, len(o.data.polygons), tuple(round(v, 3) for v in o.dimensions)) for o in obs])
mat = bpy.data.materials.new("meshy")
mat.use_nodes = True
nt = mat.node_tree
for n in list(nt.nodes):
    if n.type != "OUTPUT_MATERIAL":
        nt.nodes.remove(n)
bsdf = nt.nodes.new("ShaderNodeBsdfPrincipled")
nt.links.new(bsdf.outputs["BSDF"], next(n for n in nt.nodes if n.type == "OUTPUT_MATERIAL").inputs["Surface"])
def tex(suffix, cs):
    p = base + suffix + ".png"
    if not os.path.exists(p):
        return None
    n = nt.nodes.new("ShaderNodeTexImage")
    n.image = bpy.data.images.load(p)
    n.image.colorspace_settings.name = cs
    return n
a = tex("", "sRGB"); nt.links.new(a.outputs["Color"], bsdf.inputs["Base Color"])
nm = tex("_normal", "Non-Color")
nmap = nt.nodes.new("ShaderNodeNormalMap")
nt.links.new(nm.outputs["Color"], nmap.inputs["Color"]); nt.links.new(nmap.outputs["Normal"], bsdf.inputs["Normal"])
r = tex("_roughness", "Non-Color"); m = tex("_metallic", "Non-Color")
if r: nt.links.new(r.outputs["Color"], bsdf.inputs["Roughness"])
if m: nt.links.new(m.outputs["Color"], bsdf.inputs["Metallic"])
for o in obs:
    o.data.materials.clear(); o.data.materials.append(mat)
    o.select_set(True)
bpy.ops.export_scene.gltf(filepath=out, use_selection=True, export_format="GLB", export_yup=True,
                          export_image_format="JPEG", export_jpeg_quality=95)
print("CONVERTED", out, os.path.getsize(out))
