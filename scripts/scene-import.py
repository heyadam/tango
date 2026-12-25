"""Stage selected Blender meshes, or standalone OBJ and maps, for Tango."""
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile


def stage(paths):
    inbox = Path.home() / "Library/Application Support/Tango/Scene Imports"
    pending = {}
    manifest = {}
    geometry = None
    remaining = 32 * 1024 * 1024
    for path in paths:
        if path.suffix.lower() not in {".obj", ".jpg", ".jpeg", ".png", ".json"}:
            raise ValueError(f"Unsupported file {path.name}")
        if path.name in manifest or path.stat().st_size > remaining or len(manifest) >= 32:
            raise ValueError("Use unique names, up to 32 files and 32 MiB total")
        with path.open("rb") as source:
            data = source.read(remaining + 1)
        if not data or len(data) > remaining:
            raise ValueError("Use nonempty files up to 32 MiB total")
        remaining -= len(data)
        digest = hashlib.sha256(data).hexdigest()
        pending[digest] = data
        if path.suffix.lower() == ".json":
            if geometry or len(data) > 1024 * 1024:
                raise ValueError("Use one geometry list up to 1 MiB")
            geometry = digest
        else:
            manifest[path.name] = digest
    # Validate the complete selection before publishing any new digest.
    inbox.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=inbox) as tmp:
        for digest, data in pending.items():
            staged = Path(tmp) / digest
            staged.write_bytes(data)
            staged.chmod(0o600)
            os.replace(staged, inbox / digest)
    result = {"imports": manifest} if manifest else {}
    if geometry:
        result["geometry"] = geometry
    print(json.dumps(result))


def export_selected(name="Selection.obj"):
    import bpy
    if Path(name).name != name or not name.lower().endswith(".obj"):
        raise ValueError("Use a simple .obj name")
    if not any(obj.type == "MESH" for obj in bpy.context.selected_objects):
        raise ValueError("Select meshes in Blender first")
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / name
        result = bpy.ops.wm.obj_export(filepath=str(path), export_selected_objects=True,
                                       apply_modifiers=True, export_materials=False,
                                       export_triangulated_mesh=True)
        if "FINISHED" not in result:
            raise RuntimeError("Blender export failed")
        stage([path])


if __name__ == "__main__":
    if "bpy" in sys.modules:
        export_selected()
    elif len(sys.argv) > 1:
        stage([Path(arg) for arg in sys.argv[1:]])
    else:
        sys.exit("Run in Blender with meshes selected, or pass OBJ, PNG or JPEG files.")
