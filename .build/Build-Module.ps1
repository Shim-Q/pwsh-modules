# Copyright 2026 Edwin Goedhart (Shim-Q), https://github.com/Shim-Q
# SPDX-License-Identifier: Apache-2.0

<#
.SYNOPSIS
Builds modules based on the provided parameters.

.DESCRIPTION
This script builds modules based on the provided parameters. It locates the modules to build, reads their configuration, builds the module structure, determines the module version, sets the manifest values, and validates the files for each module.

.PARAMETER ModuleToBuild
The name of the module(s) to build. Multiple module names can be provided separated by commas.

.PARAMETER PreRelease
Specifies whether the modules should be built in pre-release mode.

.PARAMETER PreReleaseText
The pre-release text to be appended to the module version.

.EXAMPLE
Build-Module.ps1 -ModuleToBuild "Module1,Module2" -PreRelease -PreReleaseText "alpha"

This example builds Module1 and Module2 in pre-release mode with the pre-release text "alpha".
#>
#Requires -Version 7.4
[CmdletBinding()]
[OutputType([System.Void])]
param(
  [Parameter()]
  [ValidateNotNullOrEmpty()]
  [System.String] $ModuleToBuild,

  [Parameter()]
  [System.Management.Automation.SwitchParameter] $PreRelease,

  [Parameter()]
  [ValidateNotNullOrEmpty()]
  [System.String] $PreReleaseText
)

begin {
  @('Confirm', 'WhatIf', 'Verbose', 'Debug', 'Information').ForEach( {
      $variableName = $_ + 'Preference'
      if (-not $PSBoundParameters.ContainsKey($_)) {
        Set-Variable -Name $variableName -Value $PSCmdlet.SessionState.PSVariable.GetValue($variableName) -Force
      }
    }
  )

  $InformationPreference = 'Continue'
  $ErrorActionPreference = 'Stop'

  # the paths are relative to the repository, so the build works from any folder
  $repositoryRoot = Split-Path -Path $PSScriptRoot -Parent
  $modulePathRaw = Join-Path -Path $repositoryRoot -ChildPath 'src' -AdditionalChildPath 'modules_raw' -Resolve
  $modulePath = Join-Path -Path $repositoryRoot -ChildPath 'modules'

  if (-not (Test-Path -Path $modulePath)) {
    Write-Information -MessageData "Creating target folder [$($modulePath)]"
    New-Item -Path $modulePath -ItemType Directory -Force > $null
  }

  #region: Internal Functions
  function Get-ModuleGuid {
    <#
      .SYNOPSIS
        Returns the GUID of a module

      .DESCRIPTION
        The GUID is derived from the name of the module, so every build of a module gets the same GUID

      .PARAMETER Name
        The name of the module
    #>
    [CmdletBinding()]
    [OutputType([System.Guid])]
    param(
      [Parameter(Mandatory)]
      [ValidateNotNullOrEmpty()]
      [System.String] $Name
    )

    process {
      $bytes = [System.Text.Encoding]::UTF8.GetBytes($Name)
      $hash = [System.Security.Cryptography.MD5]::Create().ComputeHash($bytes)
      [System.Guid]::new($hash)
    }
  }
  #endregion: Internal Functions
}

process {
  #region: build modules
  $modulesList = Get-ChildItem -Path $modulePathRaw -Directory

  if (-not([System.String]::IsNullOrEmpty($ModuleToBuild))) {
    $modules = $modulesList.Where{ $_.Name -in ($ModuleToBuild -split ',') }
  } else {
    $modules = $modulesList
  }

  $message = "Located [$($modules.Count)] module(s) to build"

  if (($PreRelease.IsPresent) -and (-not([System.String]::IsNullOrEmpty($PreReleaseText)))) {
    $message += " in PRERELEASE for [$($PreReleaseText)]"
  } elseif ($PreRelease.IsPresent) {
    $message += ' in PRERELEASE'
  }

  Write-Information -MessageData $message

  foreach ($module in $modules) {
    #region: read module information
    Write-Information -MessageData "Working on [$($module.BaseName)]"
    $jsonFile = Join-Path -Path $module.FullName -ChildPath "$($module.Name).json"
    if (-not (Test-Path -Path $jsonFile)) {
      Write-Warning -Message "Unable to locate configuration for [$($module.BaseName)], skipping"
      continue
    }

    Write-Information -MessageData "Reading module configuration from [$(Split-Path -Path $jsonFile -Leaf)]"
    $moduleManifestValues = Get-Content -Path $jsonFile -Raw | ConvertFrom-Json -Depth 10
    #endregion: read module information

    #region: Build module structure
    Write-Information -MessageData "Retrieving all files for module [$($module.BaseName)]"
    $allPsFiles = Get-ChildItem -Path $module -Recurse -Filter '*.ps1' -Exclude 'files', 'lib'

    # extras
    $nestedModules = Get-ChildItem -Path $module -Recurse -Include @('*.psm1', '*.psd1')
    $libPath = Join-Path -Path $module -ChildPath 'lib'
    $assemblies = [System.Collections.Generic.List[System.String]]::new()
    if (Test-Path -Path $libPath) {
      (Get-ChildItem -Path $libPath -Directory).ForEach{ $assemblies.Add($_.FullName) }
      Write-Information -MessageData "Located [$($assemblies.Count)] assemblies for [$($module.BaseName)]"
    } else {
      $assemblies = $null
    }

    $extraFilesPath = Join-Path -Path $module -ChildPath 'files'
    $extraFiles = [System.Collections.Generic.List[System.String]]::new()
    if (Test-Path -Path $extraFilesPath) {
      (Get-ChildItem -Path $extraFilesPath -File -Recurse).ForEach{ $extraFiles.Add($_.FullName) }
      Write-Information -MessageData "Located [$($extraFiles.Count)] extra files for [$($module.BaseName)]"
    }

    if ($allPsFiles.Count -eq 0) {
      Write-Information -MessageData "No files found for [$($module.BaseName)]"
      continue
    }

    # classes are always private, a public classes folder is a mistake which would otherwise go unnoticed
    $publicClassesPath = Join-Path -Path $module.FullName -ChildPath 'Public' -AdditionalChildPath 'Classes'
    if (Test-Path -Path $publicClassesPath) {
      Write-Error -Message "The module [$($module.BaseName)] has a [Public/Classes] folder, move its classes to [Private/Classes]" -ErrorAction Stop
    }

    # private first, so the classes and internal functions are defined before the public functions which use them
    $structures = [ordered]@{
      Private = [ordered]@{
        Classes   = [System.Collections.Generic.List[System.String]]::new()
        Functions = [System.Collections.Generic.List[System.String]]::new()
      }
      Public  = [ordered]@{
        Functions = [System.Collections.Generic.List[System.String]]::new()
      }
    }
    $structuresKeys = $structures.Keys

    foreach ($structuresKey in $structuresKeys) {
      Write-Information -MessageData "  Building structure for [$($structuresKey)]"
      $structure = $structures.$structuresKey

      foreach ($structureKey in $structure.Keys) {
        Write-Information -MessageData "    Checking [$($structuresKey)$([System.IO.Path]::DirectorySeparatorChar)$($structureKey)]"
        $allPsFiles.Where{ $_.FullName -imatch "$($module.BaseName)\$([System.IO.Path]::DirectorySeparatorChar)$($structuresKey)\$([System.IO.Path]::DirectorySeparatorChar)$($structureKey)" }.ForEach{
          Write-Information -MessageData "      Adding [$($_.BaseName)]"
          $structures.$structuresKey.$structureKey.Add($_) > $null
        }
      }
    }
    #endregion: Build module structure

    #region: Module version
    $majorVersion = $moduleManifestValues.majorVersion
    $minorVersion = (Get-Date -Format 'yyMMdd').ToString()
    $patchVersion = '{0:d2}' -f (($ENV:BUILD_BUILDNUMBER) ? ($ENV:BUILD_BUILDNUMBER).Split('.')[-1] : (Get-Date -Format 'HHmmss'))
    $moduleVersion = [System.Version]::new($majorVersion, $minorVersion, $patchVersion)
    Write-Information -MessageData "Determined module version to [$($moduleVersion.ToString())]"
    #endregion: Module version

    #region: Set manifest values
    $moduleManifestArgs = @{
      AliasesToExport            = [System.Collections.ArrayList]::new()
      Author                     = $moduleManifestValues.author
      CmdletsToExport            = [System.Collections.ArrayList]::new()
      CompanyName                = $moduleManifestValues.companyName
      Copyright                  = $moduleManifestValues.copyright
      Description                = ($moduleManifestValues.description) ? $moduleManifestValues.description : [System.String]::Empty
      ErrorAction                = 'Stop'
      ExternalModuleDependencies = [System.Collections.ArrayList]::new()
      FileList                   = [System.Collections.ArrayList]::new()
      FunctionsToExport          = [System.Collections.ArrayList]::new()
      GUID                       = Get-ModuleGuid -Name $module.BaseName
      ModuleVersion              = $moduleVersion.ToString()
      NestedModules              = [System.Collections.ArrayList]::new()
      RequiredAssemblies         = [System.Collections.ArrayList]::new()
      RequiredModules            = [System.Collections.ArrayList]::new()
      RootModule                 = $module.BaseName + '.psm1'
      VariablesToExport          = [System.Collections.ArrayList]::new()
    }
    #endregion: Set manifest values

    #region: build file content
    $psmFileContent = [System.String]::Empty
    Write-Information -MessageData "Validating all files for module [$($module.BaseName)]"
    foreach ($structuresKey in  $structuresKeys) {
      Write-Information -MessageData "  Validating files for [$($structuresKey)]"
      $structure = $structures.$structuresKey

      foreach ($structureKey in $structure.Keys) {
        Write-Information -MessageData "    Validating [$($structuresKey)$([System.IO.Path]::DirectorySeparatorChar)$($structureKey)]"
        foreach ($file in $structure.$structureKey) {
          $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null , [ref]$null)

          #region: Adding prerequisites modules
          $prerequisiteModules = $ast.ScriptRequirements.RequiredModules
          $usingStatements = $ast.UsingStatements

          $prerequisiteModules.ForEach{
            $prerequisiteModule = $_
            if (($prerequisiteModule.Name -in $modulesList.BaseName) -and ($prerequisiteModule.Name -notin $moduleManifestArgs.requiredModules.Name)) {
              Write-Information -MessageData "      Adding required module [$($prerequisiteModule.Name)]"
              $moduleManifestArgs.requiredModules.Add($prerequisiteModule) > $null
            } elseif (($prerequisiteModule.Name -notin $modulesList.BaseName) -and ($prerequisiteModule.Name -notin $moduleManifestArgs.ExternalModuleDependencies)) {
              Write-Information -MessageData "      Adding external required module [$($prerequisiteModule.Name)]"
              $moduleManifestArgs.ExternalModuleDependencies.Add($prerequisiteModule.Name) > $null
            }
          }

          $usingStatements.Where{ $_.UsingStatementKind -ieq 'Module' }.ForEach{
            $requiredModule = $_.Name.Value

            if ([System.IO.Path]::IsPathRooted($requiredModule)) {
              Write-Error -Message "Unable to use module loading with paths [$($requiredModule)]" -ErrorAction Stop
            }

            if ($requiredModule -notin $moduleManifestArgs.requiredModules.Name) {
              Write-Information -MessageData "      Adding required (using) module [$($requiredModule)]"
              $moduleManifestArgs.requiredModules.Add($requiredModule) > $null
            }
          }

          if ($usingStatements.Count -gt 0) {
            Write-Warning -Message "The 'using' statement should not be used in modules, it can be used in the calling script(s) | Current module [$($module.BaseName)]"
          }
          #endregion: Adding prerequisites modules

          #region: Populating file content variables
          $startLength = $psmFileContent.Length

          Write-Information -MessageData "Reading [$($file)]"
          $reader = [System.IO.StreamReader]::new($file)
          while (-not $reader.EndOfStream) {
            $line = $reader.ReadLine()

            # the requirements and using statements are moved to the manifest, every other line is kept
            $psmFileContent += $line -notmatch '^\s*(#requires\b|using\s+(module|namespace|assembly)\b)' ? ($line + "`n") : $null
          }

          if ($psmFileContent.Length -gt $startLength) {
            $psmFileContent += "`n"
          }

          $reader.Close()
          #endregion: Populating file content variables

          if ($structuresKey -ieq 'public' -and $structureKey -ieq 'functions') {
            $function = $ast.FindAll( {
                param([System.Management.Automation.Language.Ast] $Ast)
                $Ast -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                # Class methods have a FunctionDefinitionAst under them as well, but we don't want them.
                (($PSVersionTable.PSVersion.Major -lt 5) -or ($Ast.Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]))
              }, $false)

            if ($function.Count -ne 1) {
              Write-Error -Message "Multiple functions [$($function.Name -join ', ')] were supplied in [$($file)]" -ErrorAction Stop
            } else {
              $moduleManifestArgs.FunctionsToExport.Add($function.Name) > $null
            }
          }
        }
      }
    }
    #endregion: build file content

    #region: Validate manifest parameters
    # ReleaseNotes only when the value is not empty (null or empty is not allowed)
    if ($moduleManifestValues.releaseNotes) {
      $moduleManifestArgs.ReleaseNotes = $moduleManifestValues.releaseNotes -join "`n"
    }

    # ExternalModuleDependencies only when the value is not empty (null or empty is not allowed)
    if ($moduleManifestArgs.ExternalModuleDependencies.Count -eq 0) {
      $moduleManifestArgs.Remove('ExternalModuleDependencies')
    }

    if (($PreRelease.IsPresent) -and (-not([System.String]::IsNullOrEmpty($PreReleaseText)))) {
      $moduleManifestArgs.PreRelease = $PreReleaseText
    } elseif ($PreRelease.IsPresent) {
      $moduleManifestArgs.PreRelease = 'PreRelease'
    }
    #endregion: Validate manifest parameters

    #region: Write files
    $outputPath = Join-Path -Path $modulePath -ChildPath $module.BaseName
    $psmPath = Join-Path -Path $outputPath -ChildPath $moduleManifestArgs.RootModule
    $nestedModulePath = Join-Path -Path $outputPath -ChildPath 'NestedModules'
    $manifestPath = Join-Path -Path $outputPath -ChildPath ($module.BaseName + '.psd1')
    $assemblyPath = Join-Path -Path $outputPath -ChildPath 'lib'
    $filesPath = Join-Path -Path $outputPath -ChildPath 'files'

    $privateDataFile = Join-Path -Path $modulePathRaw -ChildPath $module.BaseName -AdditionalChildPath 'PrivateData.json'

    if (Test-Path -Path $outputPath) {
      Write-Information -MessageData "Removing existing module [$($outputPath)]"
      Remove-Item -Path $outputPath -Recurse -Force -ErrorAction SilentlyContinue
    }

    Write-Information -MessageData 'Creating module path'
    $outputPath = New-Item -Path $outputPath -ItemType Directory -Force

    Write-Information -MessageData "Writing psm file [$($psmPath)]"
    $psmFileContent.Trim() | Set-Content -Path $psmPath -Force

    $moduleManifestArgs.FileList.Add((Resolve-Path -Path $psmPath -RelativeBasePath $outputPath -Relative)) > $null

    #region: Nested Modules
    if ($nestedModules) {
      $nestedModulePath = New-Item -Path $nestedModulePath -Force -ItemType Directory
      Write-Information -MessageData "Adding nested modules to [$($nestedModulePath)]"
      # PassThru returns the copies, which are added to the file list and the nested modules below
      $copiedModules = $nestedModules.Where{ $_.Extension -eq '.psm1' }.ForEach{
        $copiedModule = Copy-Item -Path $_ -Destination $nestedModulePath -PassThru
        $moduleManifestArgs.FileList.Add((Resolve-Path -Path $copiedModule -RelativeBasePath $outputPath -Relative)) > $null
        $copiedModule
      }

      $nestedModules.Where{ $_.Extension -eq '.psd1' }.ForEach{
        (Import-PowerShellDataFile -Path $_).FunctionsToExport.ForEach{
          $moduleManifestArgs.FunctionsToExport.Add($_) > $null
        }

        $moduleManifestArgs.FileList.Add((Resolve-Path -Path $_ -RelativeBasePath $outputPath -Relative)) > $null
      }

      $copiedModules.ForEach{
        $moduleManifestArgs.NestedModules.Add(('NestedModules' + $([System.IO.Path]::DirectorySeparatorChar) + $_.Name)) > $null
      }
    }
    #endregion: Nested Modules

    #region: Assemblies
    if ($assemblies) {
      $assemblyPath = New-Item -Path $assemblyPath -Force -ItemType Directory
      Write-Information -MessageData "Adding assemblies to [$($assemblyPath)]"
      foreach ($assembly in $assemblies) {
        $packageName = ([System.IO.DirectoryInfo]$assembly).BaseName
        $destinationPath = Join-Path -Path $assemblyPath -ChildPath $packageName
        New-Item -Path $destinationPath -ItemType Directory -Force > $null
        $copyArgs = @{
          Destination = $destinationPath
          ErrorAction = 'SilentlyContinue'
          Force       = $true
          Path        = Join-Path -Path $assembly -ChildPath '*'
          Recurse     = $true
        }

        Copy-Item @copyArgs

        foreach ($netVersion in @('netstandard2.1', 'netstandard2.0')) {
          $dllFiles = (Get-ChildItem -Path $destinationPath -Filter '*.dll' -File -Recurse).Where{ $_.FullName -imatch $netVersion }
          $dllFiles.ForEach{
            $moduleManifestArgs.RequiredAssemblies.Add(($_.FullName.Replace($outputPath, '.'))) > $null
          }

          if ($dllFiles.Count -gt 0) {
            break
          } else {
            Write-Warning -Message "No assemblies (DLL files for [$($netVersion)]) found for [$($packageName)]"
          }
        }
      }
    }
    #endregion: Assemblies

    #region: Extra files
    if ($extraFiles) {
      Write-Information -MessageData "Adding extra files to [$($filesPath)]"
      foreach ($extraFile in $extraFiles) {
        $relativePath = $extraFile.Replace($extraFilesPath, '').TrimStart([System.IO.Path]::DirectorySeparatorChar)
        $destinationPath = Join-Path -Path $filesPath -ChildPath $relativePath
        $destinationFolder = Split-Path -Path $destinationPath -Parent
        if (-not (Test-Path -Path $destinationFolder)) {
          New-Item -Path $destinationFolder -ItemType Directory -Force > $null
        }

        Copy-Item -Path $extraFile -Destination $destinationPath -Force > $null
        $moduleManifestArgs.FileList.Add((Resolve-Path -Path $destinationPath -RelativeBasePath $outputPath -Relative)) > $null
      }
    }
    #endregion: Extra files

    if (Test-Path -Path $privateDataFile) {
      [System.Collections.Hashtable]$hashtable = Get-Content -Path $privateDataFile | ConvertFrom-Json -Depth 10 -AsHashtable
      $moduleManifestArgs.PrivateData = $hashtable
    }

    Write-Information -MessageData "Generating module manifest for [$($module.BaseName)]"
    New-ModuleManifest @moduleManifestArgs -Path $manifestPath
    #endregion: Write files

    Write-Information -MessageData ('-' * 78)
  }
  #endregion: build modules
}

