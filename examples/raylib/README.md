# Raylib sample

A Windows graphics example using the Epsilon Raylib bindings.

The archived binding sources are in `examples/packages/raylib/src/`.
Install a compatible Raylib package through EPM (including its native
DLL) before running the example. The source-only bindings are an older
2D snapshot, not the extended 3D API.

Run from the repository root:

```powershell
epsilon --interp --input examples/raylib/Main.eps --main Main
```

The C++ bridge source in this directory is retained for development
reference. If using the older bridge-based API, put a matching licensed
64-bit raylib DLL in `bin/` and compile the bridge from the repository
root with the x64 MSVC developer tools:

```powershell
New-Item -ItemType Directory -Force bin
cl /nologo /LD examples\raylib\epsilon_raylib_bridge.cpp /Fo:bin\epsilon_raylib_bridge.obj /Fe:bin\epsilon_raylib_bridge.dll
```

No native binaries are committed. The archived source layout and bridge
may need changes for newer releases.
