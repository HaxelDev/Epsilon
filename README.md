# Epsilon

A statically typed, object-oriented programming language with its own bytecode
compiler, virtual machine, and package ecosystem. Epsilon is written in Haxe
and is developed as an independent language for applications, games and
high-performance scripting.

**Status:** developer preview. Behavior, syntax and APIs may change. The JIT
accelerates supported numeric and memory-access patterns; it does not compile
every operation to machine code.

## Features

- Classes, inheritance, generics, structs, callbacks, type inference and maps
- String interpolation, unary and compound operators
- Bytecode compiler, VM, runtime profiler and experimental adaptive JIT
- Native library calls, networking and JSON in the standard library
- Executable packaging, package manager, bytecode decompiler
- VS Code language server, syntax highlighting and debugger

## Hello, Epsilon

```rust
class Main {
    pub stat fn main(): void {
        var name = "Epsilon";
        println(f"Hello from {name}!");
    }
}
```

Save as `Main.eps` and run with the built compiler:

```text
epsilon --interp --input Main.eps --main Main
```

## Build from source

Build products are deliberately excluded from this repository. Install Haxe
and hxcpp, and configure a native C++ toolchain for your operating system:

```text
haxelib install hxcpp
```

### Windows (x64)

Use a PowerShell environment with the Microsoft C++ build tools installed.

```powershell
haxe build-cpp.hxml
.\bin\cpp\Epsilon.exe version
.\bin\cpp\Epsilon.exe --interp --input tests/test_simple.eps --main Main
```

Alternatively use the included staging script:

```powershell
.\scripts\build-windows.ps1
```

The staging script places the runtime and standard library together in the
platform-specific output directory. Add that directory to PATH to use
`epsilon` from other projects.

### Linux and macOS

Install Haxe, hxcpp, a native compiler, pkg-config and the libffi development
headers/libraries. Then run:

```bash
bash scripts/build-unix.sh
```

The script selects the current OS and architecture and places the executable
with `std/` in `bin/<platform>-<architecture>/`. Cross-platform support is
under development; not all combinations have been verified.

The separate `build-hl.hxml` is an alternative development target. The native
C++ build is the intended target for native FFI and JIT features.

## Package manager

EPM provides namespaced commands under `epsilon pkg` (or `epsilon epm`).

Official registry: https://epsilon-registry.duckdns.org/

Set the registry URL in the current shell:

Windows PowerShell:

```powershell
$env:EPSILON_REGISTRY = "https://epsilon-registry.duckdns.org/registry.json"
epsilon pkg search
```

Linux / macOS:

```bash
export EPSILON_REGISTRY="https://epsilon-registry.duckdns.org/registry.json"
epsilon pkg search
```

To create an application project, work in a new directory and save a Main.eps file there before running or building:

```text
mkdir my_project
cd my_project
epsilon init my_project
epsilon pkg install raylib
epsilon run
epsilon build
```

The registry server and the optional authenticated Python publishing client
are separate from this compiler repository. To publish using the compiler's
EPM wrapper, configure `EPSILON_PUBLISHER` with the path to the publishing
client and use `epsilon pkg publish`. Never commit access tokens.

## Repository layout

| Directory | Contents |
| --- | --- |
| `src/` | Haxe compiler, VM, JIT, FFI, package manager and decompiler |
| `std/` | Epsilon standard library |
| `examples/` | Sample programs, native bridge sources and optional library source |
| `tests/` | Compiler/VM smoke tests, sample fixtures and SIMD benchmark |
| `scripts/` | Native build scripts |
| `tools/` | Python bytecode inspection and decompilation utilities |

## Development notes

- The compiler's executable, generated C++ output, DLLs, external and dependencies are not source files and are excluded.
- Store downloadable binary builds in GitHub Releases instead of committing
  generated output to the source repository.
- This source snapshot did not include a license file. Choose and add an
  appropriate license before offering the project as open-source software;
  third-party components remain subject to their own terms.
