# Voxel world

A 3D voxel rendering and movement example using the extended Raylib bindings.

Requirements: Epsilon, compatible Raylib 3D package, its native Raylib and
bridge libraries. The basic 2D binding source in `../packages/raylib/` does
not supply the extended API required by this example.

Run from this directory so `shaders/landscape.vs` and
`shaders/landscape.fs` resolve correctly:

```text
epsilon --interp --input Main.eps --main Main
```

Generated executables and native dependencies are not included.
