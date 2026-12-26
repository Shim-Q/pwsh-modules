<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/Shim-Q/.github/main/profile/logo-dark.svg">
  <img alt="Shim-Q" src="https://raw.githubusercontent.com/Shim-Q/.github/main/profile/logo-light.svg" width="200">
</picture>

# PowerShell modules

The shared PowerShell modules of the team. Every folder in `src/modules_raw` is the source of one module. The module build turns
the source into a module with a `.psm1` and a manifest (`.psd1`) in the folder `modules`, which is not in git.

This repository is meant to be used in the workspace repository, which clones it, builds the modules and puts them in the module
path of every PowerShell session in the workspace. See the README of the workspace for the setup.

## Layout

| Folder | Content |
| --- | --- |
| `.build` | `Build-Module.ps1`, the module build |
| `src/modules_raw` | The source of the modules, one folder per module |
| `modules` | The built modules, created by the build and not in git |

## A new module

In the workspace:

```powershell
New-LocalModule -Name 'StorageTools' -Description 'Functions to manage storage accounts'
```

This creates the source in the layout the build and the code validation expect:

```text
src/modules_raw/StorageTools/
  StorageTools.json     required: majorVersion, author, companyName, copyright, description; optional: functionPrefix, releaseNotes
  PrivateData.json      optional, becomes PrivateData in the manifest
  Public/Functions/     the exported functions, one function per file, named after the function
  Private/Functions/    internal functions, one function per file
  Private/Classes/      all classes and enums, also the ones used by public functions
  lib/<package>/        optional, assemblies (netstandard2.1 or netstandard2.0)
  files/                optional, copied into the module as is
```

There is no `Public/Classes` folder: a class is always private. The build stops when it finds one.

The rules for the code are in `code-validation/docs/powershell.md`. Validate a change in the workspace with
`Invoke-WorkspaceValidation -Path <file>`.

A dependency on another module is written as `#Requires -Modules <name>` in the function file. The build adds it to the manifest:
as a required module when it is a module of this repository, otherwise as an external dependency.

## Build

In the workspace:

```powershell
Build-LocalModule                          # all modules
Build-LocalModule -Name 'StorageTools'     # one or more modules
```

Or directly, from any folder:

```powershell
./.build/Build-Module.ps1 -PreRelease
./.build/Build-Module.ps1 -ModuleToBuild 'StorageTools,OtherTools' -PreRelease
```

The build puts the private classes and functions first in the `.psm1`, then the public functions, and exports only the public
functions. `#Requires` and `using` statements are left out of the `.psm1` and moved to the manifest.

The version is `<majorVersion>.<yyMMdd>.<patch>`. The major version comes from the json file of the module, the minor version
is the date of the build and the patch is the last part of the build number in a pipeline (`BUILD_BUILDNUMBER`), or the time of
the build on your own machine. The GUID of a module is derived from its name, so it stays the same for every build.

## Development strategy

`main` is the only long-lived branch. It always holds the latest tested code.

1. Create a short-lived branch from `main` for every change, for example `add-storage-tools`.
2. Add one line under Unreleased in `CHANGELOG.md` that says what changed.
3. Open a pull request to `main`. The code validation has to pass and the pull request needs an approval.
4. The pull request is squash merged, so every change is one commit on `main`, and the branch is deleted.

Do not push directly to `main`. A release is a tag on `main`, like `v1.2.0`, with a GitHub release; see `CHANGELOG.md` for the
version numbers.

## License

Licensed under the [Apache License 2.0](LICENSE). You may use, change and sell the code. When you pass it on outside your
organization, for example to a client, include `LICENSE` and `NOTICE`, keep the copyright lines in the scripts and state in
every file you changed that you changed it.
