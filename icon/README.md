# Application icon (OURS)

`app_icon.png` (1024 x 1024, transparent) is the source, made for this project in
December 2026 with an image generator, from a written description only (no
original game art as input). `app_icon.ico` (Windows, 16-256 px) and `app_icon.icns` (macOS)
are generated from it:

```python
from PIL import Image
big = Image.open("icon/app_icon.png").convert("RGBA").resize((1024, 1024), Image.LANCZOS)
big.save("icon/app_icon.ico", sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
big.save("icon/app_icon.icns")
```

Used by `project.godot` (`config/icon` = the window icon on every system, and the
native icons) and by the Windows and macOS export presets.
