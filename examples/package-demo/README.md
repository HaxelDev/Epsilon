# Epsilon project/package example

This project imports the local `salute` package from `../packages/salute`.

From this directory:

```powershell
epsilon pkg install
epsilon check Main.eps
epsilon run
epsilon build
```

Projects use `build.json`. Dependencies are shared from `%LOCALAPPDATA%/Epsilon/packages/<name>` and can be imported from their `src/` directory, for example `import salute.Greeting;`.

Dependencies may be local directories or Git URLs. This example uses a local dependency; see the root README for the public EPM registry.
