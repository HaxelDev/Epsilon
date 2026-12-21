# Epsilon smoke programs

Run these examples from the **repository root** with the native compiler and
standard library available. These are existing runnable test programs, not a
complete automated test suite.

```text
epsilon --interp --input tests/test_simple.eps --main Main
epsilon --interp --input tests/test_std.eps --main Main
epsilon --interp --input tests/test_class.eps --main Test
epsilon --interp --input tests/test_for_in.eps --main Main
epsilon --interp --input tests/test_for_keyword.eps --main Main
epsilon --interp --input tests/test_eci.eps --main Main
epsilon --interp --input tests/test_import2.eps --main Main
epsilon --interp --input tests/test_brainfuck.eps --main Main
```

The original `test_strings.eps` is a SIMD numeric-array benchmark:

```text
epsilon --interp --input tests/test_strings.eps --main Main --jit-stats
epsilon --interp --input tests/test_strings.eps --main Main --no-jit
```

The package example `test_package.eps` requires the local salute library
included in `examples/packages/salute`. Use the self-contained package project
in `examples/package-demo` to install and run it.

The Windows native FFI sample `test_extern_class.eps` requires compiling
`examples/dll/example.cpp` to `bin/example.dll`. From the repository root in
a developer command prompt:

```powershell
New-Item -ItemType Directory -Force bin
cl /nologo /LD examples\dll\example.cpp /Fo:bin\example.obj /Fe:bin\example.dll
epsilon --interp --input tests/test_extern_class.eps --main Main
```

The original graphics and interactive demos are in `examples/`.
