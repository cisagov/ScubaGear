using module '..\ScubaConfig\ScubaConfig.psm1'

function Copy-SCuBABaselineDocument {
    <#
    .SYNOPSIS
    Copy security baselines documents to a user specified location.
    .Description
    This function makes copies of the security baseline documents included with the installed ScubaGear module.
    .Parameter Destination
    Where to copy the baselines. Defaults to <user home>\ScubaGear\baselines
    .Example
    Copy-SCuBABaselineDocument
    .Functionality
    Public
    .NOTES
    SuppressMessage for PSReviewUnusedParameter due to linter bug. Open issue to remove if/when fixed.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    param (
        [Parameter(Mandatory = $false)]
        [ValidateScript({Test-Path -Path $_ -IsValid})]
        [string]
        $Destination = (Join-Path -Path $env:USERPROFILE -ChildPath "ScubaGear"),
        [Parameter(Mandatory = $false)]
        [switch]
        $Force
    )

    if (-not (Test-Path -Path $Destination -PathType Container)){
        New-Item -ItemType Directory -Path $Destination | Out-Null
    }

    @("teams", "exo", "securitysuite", "aad", "powerbi", "powerplatform", "sharepoint", "si") | ForEach-Object {
        $SourceFileName = Join-Path -Path $PSScriptRoot -ChildPath "..\..\baselines\$_.md"
        $TargetFileName = Join-Path -Path $Destination -ChildPath "$_.md"
        Copy-Item -Path $SourceFileName -Destination $Destination -Force:$Force -ErrorAction Stop  2> $null
        Set-ItemProperty -Path $TargetFileName -Name IsReadOnly -Value $true
    }
}

function Get-ScubaRequiredModuleList {
    <#
    .SYNOPSIS
        Loads the list of PowerShell modules required by ScubaGear.

    .DESCRIPTION
        Locates and dot-sources RequiredVersions.ps1 relative to the Support module
        and returns the populated $ModuleList. This centralizes the logic that was
        previously duplicated across Initialize-SCuBA, Reset-ScubaGearDependencies and
        Get-DependencyStatus so that RequiredVersions.ps1 is the single source of truth.

    .PARAMETER IncludePowerShellGet
        When set, prepends the PowerShellGet module to the returned list. PowerShellGet
        is intentionally not listed in RequiredVersions.ps1 but must be installed first so
        that the other packages can be properly evaluated and installed.

    .PARAMETER RequiredModulesPath
        If provided, specifies a location for where RequiredVersions.ps1 resides. This path 
        allows a set of module dependencies to be derived from a ScubaGear release that differs 
        from the installed release.

    .OUTPUTS
        ScubaGear.RequiredModule[]

    .EXAMPLE
        Get-ScubaRequiredModuleList

    .NOTES
        Internal helper used by the ScubaGear dependency management cmdlets.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [switch]$IncludePowerShellGet,
        [Parameter(Mandatory = $false)]
        [string]$RequiredModulesPath
    )

    if ('' -eq $RequiredModulesPath) {
        # When this method is called from the Support module, script root
        # points to the Support module location. Use script root rather than
        # Get-Module as this may be called by a script that only imports the
        # function and not the whole module.
        $SupportPath = $PSScriptRoot
        if ([string]::IsNullOrEmpty($SupportPath)) {
            # Fallback: try to find the ScubaGear module
            $scubaModule = Get-Module ScubaGear -ErrorAction SilentlyContinue
            if (-not $scubaModule) {
                $scubaModule = Get-Module ScubaGear -ListAvailable -ErrorAction SilentlyContinue | Select-Object -First 1
            }
            if ($scubaModule) {
                $SupportPath = Join-Path -Path $scubaModule.ModuleBase -ChildPath "Modules\Support"
            }
            else {
                throw "Unable to determine ScubaGear module location. Please ensure ScubaGear module is properly loaded."
            }
        }

        # Scuba module structure means module home is grandparent of support
        $ScubaModuleDir = Split-Path -Path $(Split-Path -Path $SupportPath -Parent) -Parent
    } else {
        # $RequiredModulesPath is provided as a parameter. Scuba module structure means module 
        # home is the parent of RequiredVersions.ps1.
        $ScubaModuleDir = if ($RequiredModulesPath.Split('\').Split('/')[-1] -eq 'RequiredVersions.ps1') {
            Split-Path -Path $RequiredModulesPath -Parent
         } else { 
            $RequiredModulesPath
        }
    }

    $RequiredModulesPath = Join-Path -Path $ScubaModuleDir -ChildPath 'RequiredVersions.ps1'

    if (-not (Test-Path -Path $RequiredModulesPath -PathType Leaf)) {
        throw "Unable to find RequiredVersions.ps1 in expected directory:`n`t$ScubaModuleDir"
    }

    try {
        . $RequiredModulesPath
    }
    catch {
        throw "Unable to load RequiredVersions.ps1 from: $RequiredModulesPath"
    }

    if (-not $ModuleList) {
        throw "Required modules list is required."
    }

    if ($IncludePowerShellGet) {
        # Note: PS-Get is intentionally not listed with the other modules in RequiredVersions.ps1.
        # It is added here to ensure it is the first module to be installed, which is required to
        # ensure that the other packages can be properly evaluated and installed.
        $ModuleList = ,@{
            ModuleName = 'PowerShellGet'
            ModuleVersion = [version] '2.1.0'
            MaximumVersion = [version] '2.99.99999'
            Purpose = 'PowerShell module installation and management'
        } + $ModuleList
    }

    # Project the raw hashtables into typed objects so every dependency cmdlet emits a
    # consistent, formattable object rather than a bare hashtable. IsPinned is deliberately
    # not surfaced; it only exists for the BumpPsDependencies workflow.
    $requiredModules = foreach ($Module in $ModuleList) {
        [PSCustomObject]@{
            PSTypeName     = 'ScubaGear.RequiredModule'
            ModuleName     = $Module.ModuleName
            ModuleVersion  = [version]$Module.ModuleVersion
            MaximumVersion = [version]$Module.MaximumVersion
            Purpose        = $Module.Purpose
        }
    }

    # The unary comma prevents PowerShell from unwrapping a single-element array back to a
    # scalar when it is enumerated onto the pipeline as the function's return value.
    return ,@($requiredModules)
}

function New-ScubaDependencyStatus {
    <#
    .SYNOPSIS
        Creates a ScubaGear.DependencyStatus object seeded with the "not installed" defaults.

    .DESCRIPTION
        Every dependency reported by Get-ScubaGearDependencyStatus - required PowerShell modules,
        the OPA executable, and the ScubaGear module itself - is described by the same object
        shape so a single format view and a single set of pipeline filters work across all of
        them. This factory owns that shape so it is defined once rather than repeated in each
        status helper; callers only supply the analysis that is unique to them.

        When InstalledModules is supplied, the facts that derive purely from the installed module
        objects (count, versions, install location, highest version) are populated as well. The
        acceptable-version comparison is left to the caller because it differs per dependency:
        modules use a min/max range, ScubaGear uses the latest published version, and OPA uses a
        file hash.

    .PARAMETER ModuleName
        The name of the dependency, e.g. 'powershell-yaml', 'OPA' or 'ScubaGear'.

    .PARAMETER MinimumVersion
        The minimum acceptable version, when the dependency has one.

    .PARAMETER MaximumVersion
        The maximum acceptable version, when the dependency has one.

    .PARAMETER InstalledModules
        Get-Module -ListAvailable results for the dependency. Pass $null when it is not installed.

    .PARAMETER AdditionalProperties
        Extra properties to attach for dependencies that need them (for example OPA's
        ExecutableName and InstallPath).

    .OUTPUTS
        PSCustomObject

    .NOTES
        Internal helper used by the ScubaGear dependency status functions.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ModuleName,

        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$MinimumVersion,

        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$MaximumVersion,

        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$InstalledModules,

        [Parameter(Mandatory = $false)]
        [System.Collections.IDictionary]$AdditionalProperties
    )

    $status = [PSCustomObject]@{
        PSTypeName           = 'ScubaGear.DependencyStatus'
        ModuleName           = $ModuleName
        MinimumVersion       = $MinimumVersion
        MaximumVersion       = $MaximumVersion
        Installed            = $false
        Modules              = @()
        VersionCount         = 0
        InstalledVersions    = @()
        VersionsInRange      = @()
        VersionsBelowMinimum = @()
        VersionsAboveMaximum = @()
        VersionsOutOfRange   = @()
        HighestVersion       = $null
        HighestVersionStatus = 'MISSING'
        BestVersionToKeep    = $null
        VersionsToRemove     = @()
        InProgramFiles       = $false
        Action               = 'Install'
    }

    if ($AdditionalProperties) {
        foreach ($PropertyName in $AdditionalProperties.Keys) {
            $status | Add-Member -NotePropertyName $PropertyName -NotePropertyValue $AdditionalProperties[$PropertyName]
        }
    }

    if ($InstalledModules) {
        $status.Installed         = $true
        $status.Modules           = @($InstalledModules)
        # Wrap in @() so a single returned module counts as 1.
        $status.VersionCount      = @($InstalledModules).Count
        $status.InstalledVersions = @($InstalledModules | ForEach-Object { $_.Version })
        $status.InProgramFiles    = @($InstalledModules | Where-Object { $_.ModuleBase -like "$env:ProgramFiles*" }).Count -gt 0
        $status.HighestVersion    = ($InstalledModules | Sort-Object -Property Version -Descending | Select-Object -First 1).Version
    }

    return $status
}

function Get-ScubaModuleDependencyStatus {
    <#
    .SYNOPSIS
        Determines the installed status of a single ScubaGear dependency module.

    .DESCRIPTION
        Queries Get-Module -ListAvailable for the specified module and computes:
        - the installed versions
        - which versions fall inside the acceptable range (min/max)
        - which versions fall outside the acceptable range (below min / above max)
        - the highest installed version (the one PowerShell loads by default) and its status
        - the best version to keep and which versions should be removed
        - the action required (Install / Update / Cleanup / None)

        This centralizes the per-module analysis that was previously duplicated across
        Initialize-SCuBA, Reset-ScubaGearDependencies and Get-DependencyStatus.

    .PARAMETER ModuleName
        The name of the module to inspect.

    .PARAMETER MinimumVersion
        The minimum acceptable version for the module.

    .PARAMETER MaximumVersion
        The maximum acceptable version for the module.

    .PARAMETER InstalledModules
        Optional pre-fetched Get-Module -ListAvailable results for this module. When supplied
        (for example by Get-ScubaGearDependencyStatus, which fetches all modules in one batched
        call), the function uses them instead of querying Get-Module itself. Pass $null to
        indicate the module is not installed.

    .OUTPUTS
        PSCustomObject

    .EXAMPLE
        Get-ScubaModuleDependencyStatus -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12'

    .NOTES
        Internal helper used by the ScubaGear dependency management cmdlets.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ModuleName,

        [Parameter(Mandatory = $true)]
        [version]$MinimumVersion,

        [Parameter(Mandatory = $true)]
        [version]$MaximumVersion,

        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$InstalledModules
    )

    # Use pre-fetched modules when supplied (e.g. from a batched Get-Module call); otherwise
    # query Get-Module for this single module.
    if ($PSBoundParameters.ContainsKey('InstalledModules')) {
        $modules = $InstalledModules
    }
    else {
        try {
            $modules = Get-Module -Name $ModuleName -ListAvailable -ErrorAction SilentlyContinue
        }
        catch {
            $modules = $null
        }
    }

    $status = New-ScubaDependencyStatus -ModuleName $ModuleName `
        -MinimumVersion $MinimumVersion `
        -MaximumVersion $MaximumVersion `
        -InstalledModules $modules

    if (-not $modules) {
        # Module not installed at all
        return $status
    }

    $status.VersionsInRange      = @($modules | Where-Object { $_.Version -ge $MinimumVersion -and $_.Version -le $MaximumVersion } | ForEach-Object { $_.Version })
    $status.VersionsBelowMinimum = @($modules | Where-Object { $_.Version -lt $MinimumVersion } | ForEach-Object { $_.Version })
    $status.VersionsAboveMaximum = @($modules | Where-Object { $_.Version -gt $MaximumVersion } | ForEach-Object { $_.Version })
    $status.VersionsOutOfRange   = @($status.VersionsBelowMinimum + $status.VersionsAboveMaximum)

    # Highest installed version is the one PowerShell will load by default
    $highestVersion = $status.HighestVersion
    if ($highestVersion -lt $MinimumVersion) {
        $status.HighestVersionStatus = "BELOW MIN"
    }
    elseif ($highestVersion -gt $MaximumVersion) {
        $status.HighestVersionStatus = "ABOVE MAX"
    }
    else {
        $status.HighestVersionStatus = "OK"
    }

    if ($status.VersionsInRange.Count -gt 0) {
        $status.BestVersionToKeep = ($status.VersionsInRange | Sort-Object -Descending | Select-Object -First 1)
    }

    # Determine the action required for this module
    if ($status.VersionsInRange.Count -eq 0) {
        # No acceptable version installed - needs an update/install of an acceptable version
        $status.Action = "Update"
        $status.VersionsToRemove = @($status.VersionsOutOfRange)
    }
    elseif ($status.VersionCount -eq 1) {
        # Exactly one acceptable version installed - nothing to do
        $status.Action = "None"
    }
    else {
        # An acceptable version exists but extra versions should be cleaned up
        $status.Action = "Cleanup"
        $status.VersionsToRemove = @($modules | Where-Object { $_.Version -ne $status.BestVersionToKeep } | ForEach-Object { $_.Version })
    }

    return $status
}

function Get-ScubaOpaDependencyStatus {
    <#
    .SYNOPSIS
        Returns the dependency status of the OPA (Open Policy Agent) executable.

    .DESCRIPTION
        Checks whether the OPA executable exists in the ScubaGear tools directory and, when
        present, verifies its SHA256 hash against the expected version. Returns a
        ScubaGear.DependencyStatus object so OPA can be reported alongside the PowerShell
        module dependencies. Hash verification is best-effort; if it cannot be performed
        (for example, when offline) OPA is reported as present but unverified.

    .OUTPUTS
        PSCustomObject

    .PARAMETER SkipHashVerification
        Only check whether the OPA executable exists; do not download/verify its SHA256 hash.
        Use this for a fast, network-free presence check.

    .NOTES
        Internal helper used by Get-ScubaGearDependencyStatus.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [switch]$SkipHashVerification
    )

    $OperatingSystem = 'Windows'
    if ($PSVersionTable.PSEdition -eq 'Core') {
        if ($IsMacOS)     { $OperatingSystem = 'MacOS' }
        elseif ($IsLinux) { $OperatingSystem = 'Linux' }
    }

    $expectedVersion = [ScubaConfig]::GetOpaVersion()
    $opaExeName      = [ScubaConfig]::GetOpaExecutable($OperatingSystem)
    $opaDirectory    = [ScubaConfig]::ScubaDefault('DefaultOPAPath')
    $opaFullPath     = Join-Path -Path $opaDirectory -ChildPath $opaExeName

    $status = New-ScubaDependencyStatus -ModuleName 'OPA' `
        -MinimumVersion $expectedVersion `
        -MaximumVersion $expectedVersion `
        -AdditionalProperties ([ordered]@{
            OperatingSystem       = $OperatingSystem
            ExecutableName        = $opaExeName
            InstallPath           = $opaDirectory
            HashVerificationError = $null
        })

    if (-not (Test-Path -Path $opaFullPath -PathType Leaf)) {
        # OPA executable is not installed
        return $status
    }

    $status.Installed    = $true
    $status.VersionCount = 1

    $hashVerified = $false
    $hashCorrect  = $false
    if (-not $SkipHashVerification) {
        try {
            $expectedHash = Get-ExeHash -name $opaExeName -version $expectedVersion
            $actualHash   = (Get-FileHash -Path $opaFullPath -Algorithm SHA256).Hash
            $hashVerified = $true
            $hashCorrect  = ($actualHash -ieq $expectedHash)
        }
        catch {
            # Could not verify the hash (e.g. offline) - treat OPA as present but unverified
            $status.HashVerificationError = $_.Exception.Message
            Write-Verbose "Could not verify OPA hash: $($_.Exception.Message)"
        }
    }

    if ($hashVerified -and -not $hashCorrect) {
        $status.HighestVersionStatus = 'MISMATCH'
        $status.Action               = 'Update'
    }
    else {
        $status.InstalledVersions    = @($expectedVersion)
        $status.VersionsInRange      = @($expectedVersion)
        $status.HighestVersion       = $expectedVersion
        $status.BestVersionToKeep    = $expectedVersion
        $status.HighestVersionStatus = if ($hashVerified) { 'OK' } else { 'UNVERIFIED' }
        $status.Action               = 'None'
    }

    return $status
}

function Install-MsalForScuBA {
    <#
    .SYNOPSIS
        Downloads and verifies the pinned MSAL assemblies used by ScubaGear.
    .DESCRIPTION
        Fetches the signed Microsoft.Identity.Client dependency closure pinned in
        RequiredVersions.ps1 from NuGet and caches it under ~/.scubagear/MSAL/<version>/net462
        (or the path in $env:ScubaGearMsalPath). Each assembly is validated by SHA-256 and
        Authenticode signer. This mirrors Install-OPAforSCuBA for the OPA executable.
    .PARAMETER LibraryPath
        Optional override for the cache folder. Defaults to the ScubaGear MSAL cache.
    .PARAMETER Force
        Re-download even if a valid cached copy already exists.
    .EXAMPLE
        Install-MsalForScuBA
    .FUNCTIONALITY
        Public
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [string]$LibraryPath,
        [Parameter(Mandatory = $false)]
        [switch]$Force
    )

    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../Connection/ConnectHelpers.psm1') -Function Install-ScubaMsalDependency -Force
    $InstallParams = @{}
    if ($LibraryPath) { $InstallParams.LibraryPath = $LibraryPath }
    if ($Force) { $InstallParams.Force = $true }
    $ResolvedPath = Install-ScubaMsalDependency @InstallParams
    Write-Information -MessageData "MSAL dependencies ready at ${ResolvedPath}" -InformationAction Continue
}

function Get-ScubaMsalDependencyStatus {
    <#
    .SYNOPSIS
        Returns the dependency status of the cached MSAL assemblies.
    .DESCRIPTION
        Mirrors Get-ScubaOpaDependencyStatus: checks whether the pinned MSAL assemblies exist in
        the ScubaGear cache and validates them against the manifest in RequiredVersions.ps1.
    .OUTPUTS
        PSCustomObject
    .NOTES
        Internal helper used by Get-ScubaGearDependencyStatus.
    #>
    [CmdletBinding()]
    param()

    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../Connection/ConnectHelpers.psm1') -Function Get-ScubaMsalManifest, Get-ScubaMsalLibraryPath, Test-ScubaMsalLibrary -Force

    $Manifest    = Get-ScubaMsalManifest
    $LibraryPath = Get-ScubaMsalLibraryPath -Version $Manifest.Version

    $status = New-ScubaDependencyStatus -ModuleName 'MSAL' `
        -MinimumVersion $Manifest.Version `
        -MaximumVersion $Manifest.Version `
        -AdditionalProperties ([ordered]@{
            InstallPath = $LibraryPath
            FileCount   = $Manifest.Files.Count
        })

    $AnyMissing = $false
    foreach ($File in $Manifest.Files) {
        if (-not (Test-Path -Path (Join-Path $LibraryPath $File.File) -PathType Leaf)) {
            $AnyMissing = $true
            break
        }
    }

    if ($AnyMissing) {
        # Nothing (or only some) cached yet - report as needing install.
        return $status
    }

    if (Test-ScubaMsalLibrary -LibraryPath $LibraryPath -Manifest $Manifest) {
        $status.Installed            = $true
        $status.VersionCount         = 1
        $status.InstalledVersions    = @($Manifest.Version)
        $status.VersionsInRange      = @($Manifest.Version)
        $status.HighestVersion       = $Manifest.Version
        $status.BestVersionToKeep    = $Manifest.Version
        $status.HighestVersionStatus = 'OK'
        $status.Action               = 'None'
    }
    else {
        # Present but failing hash/signature validation.
        $status.Installed            = $true
        $status.HighestVersionStatus = 'MISMATCH'
        $status.Action               = 'Update'
    }

    return $status
}

function Get-ScubaGearModuleStatus {
    <#
    .SYNOPSIS
        Returns the status of the installed ScubaGear module itself.

    .DESCRIPTION
        Compares the installed ScubaGear version(s) against the latest version published to
        PSGallery and returns a ScubaGear.DependencyStatus object so ScubaGear can be reported
        alongside its dependencies. Unlike the dependency modules, ScubaGear has no maximum
        version - the latest published version is always the target - so the remediation is
        Update-ScubaGear rather than Reset-ScubaGearDependencies.

        Note that ScubaGear is deliberately absent from RequiredVersions.ps1: the install and
        cleanup loops in Install-ScubaDependencies and Reset-ScubaGearDependencies must never
        try to uninstall the module they are currently executing from.

    .PARAMETER SkipGalleryCheck
        Do not query PSGallery for the latest version. ScubaGear is reported as installed but
        unverified. Use this for a fast, network-free presence check.

    .OUTPUTS
        PSCustomObject

    .NOTES
        Internal helper used by Get-ScubaGearDependencyStatus.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [switch]$SkipGalleryCheck
    )

    $latestVersion = $null
    if (-not $SkipGalleryCheck) {
        try {
            $latestVersion = [version](Find-Module -Name ScubaGear -Repository PSGallery -ErrorAction Stop).Version
        }
        catch {
            Write-Verbose "Could not determine the latest ScubaGear version: $($_.Exception.Message)"
        }
    }

    $modules = Get-Module -Name ScubaGear -ListAvailable -ErrorAction SilentlyContinue

    # ScubaGear has no maximum version; the latest published version is the target.
    $status = New-ScubaDependencyStatus -ModuleName 'ScubaGear' `
        -MinimumVersion $latestVersion `
        -InstalledModules $modules

    if (-not $modules) {
        return $status
    }

    $highestVersion           = $status.HighestVersion
    $status.BestVersionToKeep = $highestVersion

    if ($null -eq $latestVersion) {
        # Without the gallery version there is nothing to compare against.
        $status.HighestVersionStatus = 'UNVERIFIED'
        $status.Action               = 'None'
        return $status
    }

    if ($highestVersion -lt $latestVersion) {
        $status.HighestVersionStatus = 'OUTDATED'
        $status.VersionsOutOfRange   = @($status.InstalledVersions)
        $status.Action               = 'Update'
    }
    else {
        $status.HighestVersionStatus = 'OK'
        $status.VersionsInRange      = @($highestVersion)
        # Extra copies still shadow each other on import, so flag them for cleanup.
        $status.VersionsToRemove     = @($modules | Where-Object { $_.Version -ne $highestVersion } | ForEach-Object { $_.Version })
        $status.Action               = if ($status.VersionCount -gt 1) { 'Update' } else { 'None' }
    }

    return $status
}

function Get-ScubaDependencyActionAdvice {
    <#
    .SYNOPSIS
        Returns the recommended remediation command(s) for the given dependency situation.

    .DESCRIPTION
        Produces action-specific advice so users are pointed at a single cmdlet. Because
        Reset-ScubaGearDependencies installs missing modules, updates out-of-range modules AND
        removes extra versions, it supersedes Install-ScubaDependencies: whenever an update or
        cleanup is needed, only Reset is recommended (running it alone resolves everything).
        Install-ScubaDependencies is recommended only when the sole action needed is installing
        missing dependencies (nothing to update or clean up).

    .PARAMETER NeedsInstall
        There is at least one missing dependency (a fresh install is required).

    .PARAMETER NeedsReset
        There is at least one dependency that needs updating or version cleanup.

    .PARAMETER NeedsScubaGearUpdate
        The ScubaGear module itself is missing, outdated, or has multiple versions installed.
        This is reported separately because Reset-ScubaGearDependencies cannot remediate the
        module it is running from.

    .OUTPUTS
        System.String[]

    .NOTES
        Internal helper used by the ScubaGear dependency management cmdlets.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [switch]$NeedsInstall,

        [Parameter(Mandatory = $false)]
        [switch]$NeedsReset,

        [Parameter(Mandatory = $false)]
        [switch]$NeedsScubaGearUpdate
    )

    $advice = @()
    if ($NeedsReset) {
        # Reset installs, updates and cleans up, so it supersedes the install-only advice.
        $advice += "Run 'Reset-ScubaGearDependencies' to install, update, or clean up dependencies as needed."
    }
    elseif ($NeedsInstall) {
        $advice += "Run 'Install-ScubaDependencies' to install missing dependencies."
    }
    if ($NeedsScubaGearUpdate) {
        $advice += "Run 'Update-ScubaGear' to update the ScubaGear module itself."
    }
    return $advice
}

function Get-ScubaGearDependencyStatus {
    <#
    .SYNOPSIS
        Returns dependency status objects for ScubaGear's required modules (and OPA).

    .DESCRIPTION
        Iterates the supplied module list (or loads it via Get-ScubaRequiredModuleList when
        not provided) and returns an array of status objects produced by the internal
        Get-ScubaModuleDependencyStatus helper - one for each required module. By default the
        status of the OPA (Open Policy Agent) executable and of the ScubaGear module itself are
        appended as well.

    .PARAMETER ModuleList
        The list of required modules to evaluate. Each entry must expose ModuleName,
        ModuleVersion and MaximumVersion. When omitted, the list is loaded from
        RequiredVersions.ps1 via Get-ScubaRequiredModuleList.

    .PARAMETER RequiredModulesPath
        If provided, specifies a location for where RequiredVersions.ps1 resides. This path 
        allows a set of module dependencies to be derived from a ScubaGear release that differs 
        from the installed release.

    .PARAMETER ExcludeOpa
        Do not include the OPA executable status in the results (report PowerShell modules only).

    .PARAMETER ExcludeScubaGear
        Do not include the ScubaGear module's own status in the results.

    .PARAMETER Quiet
        Suppress the informational advice to run Reset-ScubaGearDependencies when an action is needed.

    .OUTPUTS
        System.Object[]

    .EXAMPLE
        Get-ScubaGearDependencyStatus

    .EXAMPLE
        Get-ScubaGearDependencyStatus -ExcludeOpa

    .NOTES
        Used by the ScubaGear dependency management cmdlets.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [object[]]$ModuleList,

        [Parameter(Mandatory = $false)]
        [switch]$ExcludeOpa,

        [Parameter(Mandatory = $false)]
        [switch]$ExcludeScubaGear,

        [Parameter(Mandatory = $false)]
        [switch]$Quiet,

        [Parameter(Mandatory = $false)]
        [string]$RequiredModulesPath
    )

    if (-not $ModuleList) {
        if ($RequiredModulesPath) {
            Write-Verbose -Message "Using RequiredModulesPath $RequiredModulesPath passed from the caller."
            $ModuleList = Get-ScubaRequiredModuleList -RequiredModulesPath $RequiredModulesPath
        } else {
            $ModuleList = Get-ScubaRequiredModuleList
        }
    } else {
        if ($RequiredModulesPath) {
            Write-Warning -Message "RequiredModulesPath was provided, but is ignored because ModuleList was provided."
        }
    }

    # Fetch all required modules in a single Get-Module -ListAvailable call. Querying every
    # module at once is significantly faster than calling Get-Module once per module, then group
    # the results by name so each module's analysis uses its own pre-fetched versions.
    $moduleNames = @($ModuleList | ForEach-Object { $_.ModuleName })
    $installedByName = @{}
    if ($moduleNames.Count -gt 0) {
        Get-Module -Name $moduleNames -ListAvailable -ErrorAction SilentlyContinue |
            Group-Object -Property Name |
            ForEach-Object { $installedByName[$_.Name] = @($_.Group) }
    }

    $statuses = foreach ($module in $ModuleList) {
        Get-ScubaModuleDependencyStatus -ModuleName $module.ModuleName `
            -MinimumVersion $module.ModuleVersion `
            -MaximumVersion $module.MaximumVersion `
            -InstalledModules $installedByName[$module.ModuleName]
    }

    $statuses = @($statuses)

    # Include the OPA executable status alongside the module statuses unless excluded.
    if (-not $ExcludeOpa) {
        $statuses += Get-ScubaOpaDependencyStatus
    }

    # Report ScubaGear itself last so a single call shows the full picture. It is kept out of
    # $ModuleList so the install/cleanup loops never target the running module.
    if (-not $ExcludeScubaGear) {
        $statuses += Get-ScubaGearModuleStatus
    }

    # Advise the user how to resolve any required actions. Missing items are best handled by
    # Install-ScubaDependencies; updates/cleanups by Reset-ScubaGearDependencies; ScubaGear itself
    # only by Update-ScubaGear. Written to the Information stream so it stays out of the object
    # output/pipeline (e.g. Get-ScubaGearDependencyStatus | Where-Object ...).
    if (-not $Quiet) {
        $dependencyStatuses = @($statuses | Where-Object { $_.ModuleName -ne 'ScubaGear' })
        $needsInstall = [bool]@($dependencyStatuses | Where-Object { $_.Action -eq 'Install' })
        $needsReset   = [bool]@($dependencyStatuses | Where-Object { $_.Action -in 'Update', 'Cleanup' })
        $needsScubaGearUpdate = [bool]@($statuses | Where-Object { $_.ModuleName -eq 'ScubaGear' -and $_.Action -ne 'None' })
        $adviceArgs = @{
            NeedsInstall         = $needsInstall
            NeedsReset           = $needsReset
            NeedsScubaGearUpdate = $needsScubaGearUpdate
        }
        foreach ($line in (Get-ScubaDependencyActionAdvice @adviceArgs)) {
            Write-Information -MessageData $line -InformationAction Continue
        }
    }

    # The unary comma prevents PowerShell from unwrapping a single-element array back to a
    # scalar when it is enumerated onto the pipeline as the function's return value.
    return ,$statuses
}

function Install-ScubaModule {
    <#
    .SYNOPSIS
        Installs a required ScubaGear dependency module within its acceptable version range.

    .DESCRIPTION
        Shared internal helper used by Install-ScubaDependencies and Reset-ScubaGearDependencies
        to install (or update to) an acceptable version of a dependency module. PSGallery is
        tried first when it is registered and has a match. A failed download, including a
        corporate block of the public gallery, does not stop the install: the next registered
        repository that has an acceptable version is tried until one succeeds.

    .PARAMETER ModuleName
        The name of the module to install.

    .PARAMETER MinimumVersion
        The minimum acceptable version.

    .PARAMETER MaximumVersion
        The maximum acceptable version.

    .PARAMETER Scope
        The Install-Module scope. Defaults to CurrentUser.

    .NOTES
        Internal helper used by the ScubaGear dependency management cmdlets.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ModuleName,

        [Parameter(Mandatory = $true)]
        [version]$MinimumVersion,

        [Parameter(Mandatory = $true)]
        [version]$MaximumVersion,

        [Parameter(Mandatory = $false)]
        [ValidateSet('CurrentUser','AllUsers')]
        [string]$Scope = 'CurrentUser'
    )

    $Candidates = @(Get-ScubaAcceptableModuleCandidates -ModuleName $ModuleName -MinimumVersion $MinimumVersion -MaximumVersion $MaximumVersion)
    if ($Candidates.Count -eq 0) {
        throw "Could not find ${ModuleName} ${MinimumVersion} through ${MaximumVersion} in any registered PowerShell repository."
    }

    $Attempt = 0
    foreach ($Source in $Candidates) {
        $Attempt++
        $RepositoryName = [string]$Source.Repository
        $TargetVersion = [version]$Source.Version
        if ($Attempt -gt 1) {
            Write-Information -MessageData "Trying ${ModuleName} ${TargetVersion} from ${RepositoryName}."
        }

        $InstallError = $null
        try {
            # ErrorAction Stop turns a failed gallery download into an error this loop can catch.
            # PowerShellGet still sometimes returns after writing that error, so the version
            # check below is what decides whether the package actually landed.
            Install-Module -Name $ModuleName `
                -MinimumVersion $MinimumVersion `
                -MaximumVersion $MaximumVersion `
                -Repository $RepositoryName `
                -Scope $Scope `
                -Force `
                -AllowClobber `
                -ErrorAction Stop
        }
        catch {
            $InstallError = $_.Exception.Message
        }

        $Installed = @(Get-Module -ListAvailable -Name $ModuleName |
            Where-Object { $_.Version -ge $TargetVersion -and $_.Version -le $MaximumVersion } |
            Sort-Object Version -Descending)
        if (-not $InstallError -and $Installed.Count -gt 0) {
            return [PSCustomObject]@{
                Name       = $ModuleName
                Version    = $Installed[0].Version
                Repository = $RepositoryName
            }
        }

        if ($InstallError) {
            Write-Warning "Could not install ${ModuleName} ${TargetVersion} from ${RepositoryName}: ${InstallError}"
        }
        else {
            Write-Warning "Could not install ${ModuleName} ${TargetVersion} from ${RepositoryName}. The package did not download."
        }
    }

    throw "Could not install ${ModuleName} ${MinimumVersion} through ${MaximumVersion} from any registered PowerShell repository."
}

function Remove-ScubaModuleVersion {
    <#
    .SYNOPSIS
        Removes a single installed version of a ScubaGear dependency module.

    .DESCRIPTION
        Uninstalls the specified version with Uninstall-Module and, when that fails (for example
        because the module was not installed via PowerShellGet), falls back to deleting the module
        folder. Returns the outcome rather than writing to the caller's result object so both the
        update and cleanup paths in Reset-ScubaGearDependencies can share this logic.

    .PARAMETER ModuleName
        The name of the module to remove a version of.

    .PARAMETER Version
        The specific version to remove.

    .OUTPUTS
        PSCustomObject with Removed (bool) and Warning (string, or $null on success).

    .NOTES
        Exported command. Deletes the specified version immediately. There is no
        -WhatIf or -Confirm prompt, and ModuleName is not limited to ScubaGear
        dependencies. Reset-ScubaGearDependencies calls this command only after
        its own ShouldProcess check.
        SupportsShouldProcess and a module-name safeguard are deferred to a
        follow-up issue.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ModuleName,

        [Parameter(Mandatory = $true)]
        [version]$Version
    )

    $outcome = [PSCustomObject]@{
        Removed = $false
        Warning = $null
    }

    try {
        Uninstall-Module -Name $ModuleName -RequiredVersion $Version -Force -ErrorAction Stop
        $outcome.Removed = $true
        return $outcome
    }
    catch {
        Write-Verbose "Uninstall-Module failed for $ModuleName v${Version}: $($_.Exception.Message)"
    }

    # Fall back to deleting the module folder (e.g. modules not installed via PowerShellGet).
    try {
        $modulePath = (Get-Module -Name $ModuleName -ListAvailable |
            Where-Object { $_.Version -eq $Version } |
            Select-Object -First 1).ModuleBase

        if ($modulePath -and (Test-Path -Path $modulePath)) {
            Remove-Item -Path $modulePath -Recurse -Force -ErrorAction Stop
            $outcome.Removed = $true
        }
        else {
            $outcome.Warning = "Could not locate module path for $ModuleName v$Version"
        }
    }
    catch {
        $outcome.Warning = "Failed to remove $ModuleName v$Version from file system: $($_.Exception.Message)"
    }

    return $outcome
}

function Get-ScubaPSRepository {
    <#
    .SYNOPSIS
        Returns the registered PowerShell repositories, or an empty list.

    .DESCRIPTION
        Get-PSRepository -Name PSGallery throws when that repository is not
        registered. Listing every repository and filtering avoids that error.
    #>
    [CmdletBinding()]
    param()

    try {
        return @(Get-PSRepository -ErrorAction Stop)
    }
    catch {
        Write-Debug "Could not read PowerShell repositories: $($_.Exception.Message)"
        return @()
    }
}

function Get-ScubaRepositoryInstallOrder {
    <#
    .SYNOPSIS
        Returns registered repository names, with PSGallery first when it is registered.

    .DESCRIPTION
        Install attempts use this order. PSGallery stays the preferred source. Every
        other registered repository follows, by name, so a failed gallery download
        has a stable fallback.
    #>
    [CmdletBinding()]
    param()

    $Names = @(@(Get-ScubaPSRepository) |
        ForEach-Object { [string]$_.Name } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

    $Ordered = @()
    if ($Names -contains 'PSGallery') {
        $Ordered += 'PSGallery'
    }
    foreach ($Name in @($Names | Where-Object { $_ -ne 'PSGallery' } | Sort-Object)) {
        $Ordered += $Name
    }

    return $Ordered
}

function Get-ScubaAcceptableModuleCandidates {
    <#
    .SYNOPSIS
        Finds an acceptable module version in each registered repository.

    .DESCRIPTION
        Each repository is queried on its own. A failure from PSGallery, such as a
        corporate block of the public gallery, does not hide a match in another
        repository. Results stay in install order: PSGallery first, then the other
        repositories by name. Each repository contributes its highest acceptable version.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ModuleName,

        [Parameter(Mandatory = $true)]
        [version]$MinimumVersion,

        [Parameter(Mandatory = $true)]
        [version]$MaximumVersion
    )

    $Candidates = @()
    foreach ($RepositoryName in @(Get-ScubaRepositoryInstallOrder)) {
        $Found = @()
        try {
            $Found = @(Find-Module -Name $ModuleName -Repository $RepositoryName -MinimumVersion $MinimumVersion -MaximumVersion $MaximumVersion -ErrorAction Stop |
                Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.Version) })
        }
        catch {
            Write-Debug "Could not find ${ModuleName} in ${RepositoryName}: $($_.Exception.Message)"
            continue
        }

        $Best = $Found |
            Sort-Object -Property @{ Expression = { [version]$_.Version }; Descending = $true } |
            Select-Object -First 1
        if (-not $Best) {
            continue
        }

        $Candidates += [PSCustomObject]@{
            Name       = $ModuleName
            Version    = [string]$Best.Version
            Repository = $RepositoryName
        }
    }

    return $Candidates
}

function Find-ScubaAcceptableModule {
    <#
    .SYNOPSIS
        Finds the module version ScubaGear should try to install first.

    .DESCRIPTION
        Returns the first candidate from Get-ScubaAcceptableModuleCandidates.
        That is the PSGallery match when PSGallery is registered and has one.
        Otherwise it is the first remaining repository, by name, that has an
        acceptable version. Install-ScubaModule walks the full candidate list
        when that first download fails.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ModuleName,

        [Parameter(Mandatory = $true)]
        [version]$MinimumVersion,

        [Parameter(Mandatory = $true)]
        [version]$MaximumVersion
    )

    return @(Get-ScubaAcceptableModuleCandidates -ModuleName $ModuleName -MinimumVersion $MinimumVersion -MaximumVersion $MaximumVersion) |
        Select-Object -First 1
}

function Get-ScubaLatestAcceptableModuleVersion {
    <#
    .SYNOPSIS
        Returns the newest acceptable published version of a ScubaGear dependency.

    .DESCRIPTION
        Uses every registered repository. The highest acceptable version wins,
        including a version that is only published outside PSGallery.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ModuleName,

        [Parameter(Mandatory = $true)]
        [version]$MinimumVersion,

        [Parameter(Mandatory = $true)]
        [version]$MaximumVersion
    )

    $Latest = @(Get-ScubaAcceptableModuleCandidates -ModuleName $ModuleName -MinimumVersion $MinimumVersion -MaximumVersion $MaximumVersion) |
        Sort-Object -Property @{ Expression = { [version]$_.Version }; Descending = $true } |
        Select-Object -First 1

    if (-not $Latest) {
        throw "Could not determine the latest acceptable version for ${ModuleName}."
    }

    return [version]$Latest.Version
}

function Set-ScubaPSRepository {
    <#
    .SYNOPSIS
        Thin wrapper around Set-PSRepository for PSGallery trust updates.

    .DESCRIPTION
        Kept separate so unit tests can mock repository policy changes without
        invoking PowerShellGet's Set-PSRepository dynamic parameter binder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $Name,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $InstallationPolicy
    )

    Set-PSRepository -Name $Name -InstallationPolicy $InstallationPolicy -ErrorAction Stop
}

function Set-ScubaPSGalleryTrust {
    <#
    .SYNOPSIS
        Trusts PSGallery when it is registered, unless the caller opted out.

    .DESCRIPTION
        Install-ScubaDependencies trusts PSGallery so a public install does not
        prompt. A machine that uses another repository may not have PSGallery
        registered. Get-PSRepository -Name PSGallery throws in that case, which
        used to stop Install-ScubaDependencies even when the dependency was
        already installed or available from the other repository. A missing
        PSGallery is reported and the install continues.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [switch]
        $DoNotAutoTrustRepository
    )

    $Gallery = @(Get-ScubaPSRepository) |
        Where-Object { $_.Name -eq 'PSGallery' } |
        Select-Object -First 1

    if (-not $Gallery) {
        Write-Output "PSGallery is not registered. ScubaGear will use the other registered PowerShell repositories."
        return
    }

    if ($DoNotAutoTrustRepository) {
        Write-Output "PSGallery is $($Gallery.Trusted)."
        return
    }

    if ($Gallery.InstallationPolicy -ne "Trusted") {
        try {
            Set-ScubaPSRepository -Name "PSGallery" -InstallationPolicy Trusted
            Write-Output "PSGallery is trusted."
        }
        catch {
            Write-Warning "PSGallery is registered but could not be trusted: $($_.Exception.Message)"
        }
    }
}

function Install-ScubaDependencies {
    <#
    .SYNOPSIS
        This function installs the required Powershell modules used by the
        assessment tool.
    .DESCRIPTION
        Installs the modules required to support SCuBAGear.  If the Force
        switch is set then any existing module will be re-installed even if
        already at latest version. If the SkipUpdate switch is set then any
        existing module will not be updated to th latest version.
    .PARAMETER $Force
        Installs a given module and overrides warning messages about module installation conflicts. If a module with the same name already exists on the computer, Force allows for multiple versions to be installed. If there is an existing module with the same name and version, Force overwrites that version.
    .PARAMETER $SkipUpdate
        If specified then modules will not be updated to latest version.
    .PARAMETER $DoNotAutoTrustRepository
        Do not automatically trust the PSGallery repository for module installation.
    .PARAMETER $NoOPA
        Do not download OPA
    .PARAMETER $NoMSAL
        Do not download the MSAL assemblies
    .PARAMETER $ExpectedVersion
        The version of OPA Rego to be downloaded, must be in "x.x.x" format.
    .PARAMETER $OperatingSystem
        The operating system the program is running on.
    .PARAMETER $OPAExe
        The file name that the opa executable is to be saved as.
    .PARAMETER $ScubaParentDirectory
        Directory to contain ScubaGear artifacts. Defaults to <home>.
    .PARAMETER $Scope
        Specifies the Install-Module scope of the dependent PowerShell modules. Acceptable values are AllUsers and CurrentUser. Defaults to CurrentUser.
    .EXAMPLE
        Install-ScubaDependencies
    .EXAMPLE
        Install-ScubaDependencies -Scope AllUsers
        Install all dependent PowerShell modules in a location that's accessible to all users of the computer.
    .NOTES
        Executing the script with no switches set will install the latest
        version of a module if not already installed.
        Initialize-SCuBA is retained as a backward-compatible alias for this function.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [switch]
        $Force,
        [Parameter(Mandatory = $false)]
        [switch]
        $SkipUpdate,
        [Parameter(Mandatory = $false)]
        [switch]
        $DoNotAutoTrustRepository,
        [Parameter(Mandatory = $false)]
        [switch]
        $NoOPA,
        [Parameter(Mandatory = $false)]
        [switch]
        $NoMSAL,
        [Parameter(Mandatory = $false)]
        [Alias('version')]
        [string]
        $ExpectedVersion = [ScubaConfig]::GetOpaVersion(),
        [Parameter(Mandatory = $false)]
        [ValidateSet('Windows','MacOS','Linux')]
        [Alias('os')]
        [string]
        $OperatingSystem  = "Windows",
        [Parameter(Mandatory = $false)]
        [Alias('name')]
        [string]
        $OPAExe = "",
        [Parameter(Mandatory=$false)]
        [ValidateScript({Test-Path -Path $_ -PathType Container})]
        [string]
        $ScubaParentDirectory = $env:USERPROFILE,
        [Parameter(Mandatory=$false)]
        [ValidateSet('CurrentUser','AllUsers')]
        [string]
        $Scope = 'CurrentUser'
    )

    Write-Information -MessageData "Initializing ScubaGear..."
    # Set preferences for writing messages
    $PreferenceStack = New-Object -TypeName System.Collections.Stack
    $PreferenceStack.Push($DebugPreference)
    $PreferenceStack.Push($InformationPreference)
    $DebugPreference = "Continue"
    $InformationPreference = "Continue"

    Set-ScubaPSGalleryTrust -DoNotAutoTrustRepository:$DoNotAutoTrustRepository

    # Start a stopwatch to time module installation elapsed time
    $Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    # Since this method is called from the Support module, script root
    # points to the Support module location
    # Use script root rather than Get-Module as this may be called by
    # a script that only imports the function and not the whole module
    $SupportPath = $PSScriptRoot

    # Removing the import below causes issues with testing, let it be.
    # Import module magic may be helping by:
    #   * restricting the import so only that only function is exported
    #   * imported function takes precedence over imported modules w/ function
    Import-Module $SupportPath -Function Install-ScubaDependencies

    # Load the centralized required-module list. RequiredVersions.ps1 is the single
    # source of truth and PowerShellGet is prepended so it is installed first.
    $ModuleList = Get-ScubaRequiredModuleList -IncludePowerShellGet

    foreach ($Module in $ModuleList) {
        $ModuleName = $Module.ModuleName
        $ModuleStatus = Get-ScubaModuleDependencyStatus -ModuleName $ModuleName -MinimumVersion $Module.ModuleVersion -MaximumVersion $Module.MaximumVersion

        if ($ModuleStatus.Installed) {
            $HighestInstalledVersion = $ModuleStatus.HighestVersion

            # Check if ANY installed version is in the acceptable range
            if ($ModuleStatus.VersionsInRange.Count -gt 0) {
                $LatestAcceptableVersion = Get-ScubaLatestAcceptableModuleVersion -ModuleName $ModuleName -MinimumVersion $Module.ModuleVersion -MaximumVersion $Module.MaximumVersion

                # Best acceptable version already installed (computed by the common helper)
                $BestInstalledVersion = $ModuleStatus.BestVersionToKeep

                if ($BestInstalledVersion -ge $LatestAcceptableVersion) {
                    # Check for versions above maximum FIRST, then adjust the debug message
                    if ($ModuleStatus.VersionsAboveMaximum.Count -gt 0) {
                        $HighestVersion = ($ModuleStatus.VersionsAboveMaximum | Sort-Object -Descending | Select-Object -First 1)
                        $MaxVersion = $Module.MaximumVersion

                        # Modified debug message that acknowledges both versions if present
                        Write-Debug "${ModuleName}: ${BestInstalledVersion} (acceptable) is installed, but ${HighestVersion} (above maximum) will be loaded by default."

                        if (-not $ModuleWarnings) {
                            $ModuleWarnings = @()
                        }
                        $ModuleWarnings += "${ModuleName}: Version ${HighestVersion} is installed but exceeds maximum (${MaxVersion}). PowerShell will load ${HighestVersion} by default, which may cause compatibility issues. Run 'Reset-ScubaGearDependencies' to clean up."
                    }
                    else {
                        # No problematic versions - use the original message
                        Write-Debug "${ModuleName}: ${BestInstalledVersion} already has latest acceptable version installed."

                        if ($Force) {
                            Write-Information -MessageData "Force reinstalling ${ModuleName}."
                            try {
                                $Reinstalled = Install-ScubaModule -ModuleName $ModuleName -MinimumVersion $Module.ModuleVersion -MaximumVersion $Module.MaximumVersion -Scope $Scope
                            }
                            catch {
                                Write-Warning "Could not reinstall ${ModuleName}: $($_.Exception.Message)"
                                continue
                            }
                            Write-Information -MessageData "Re-installed ${ModuleName} to version $($Reinstalled.Version) from $($Reinstalled.Repository)."
                        }
                    }
                }
                else {
                    if ($SkipUpdate) {
                        Write-Debug "Skipping update for ${ModuleName}: ${BestInstalledVersion} to newer version ${LatestAcceptableVersion}."
                    }
                    else {
                        Write-Information -MessageData "Updating ${ModuleName} from ${BestInstalledVersion} to ${LatestAcceptableVersion}."
                        try {
                            $Updated = Install-ScubaModule -ModuleName $ModuleName -MinimumVersion $Module.ModuleVersion -MaximumVersion $Module.MaximumVersion -Scope $Scope
                        }
                        catch {
                            Write-Warning "Could not update ${ModuleName} from ${BestInstalledVersion} to ${LatestAcceptableVersion}: $($_.Exception.Message)"
                            continue
                        }
                        $MaxInstalledVersion = (Get-Module -ListAvailable -Name $ModuleName | Sort-Object Version -Descending | Select-Object Version -First 1).Version
                        if ($MaxInstalledVersion -gt $BestInstalledVersion) {
                            Write-Information -MessageData "Updated ${ModuleName} to ${MaxInstalledVersion} from $($Updated.Repository)."
                        }
                        else {
                            Write-Warning "${ModuleName} is still ${MaxInstalledVersion}. It was not updated to ${LatestAcceptableVersion}."
                        }
                    }
                }
            }
            else {
                # No acceptable version installed - need to install
                $MinVersion = $Module.ModuleVersion
                $MaxVersion = $Module.MaximumVersion
                Write-Information -MessageData "${ModuleName}: ${HighestInstalledVersion} is outside acceptable range (${MinVersion} - ${MaxVersion}). Installing acceptable version."
                try {
                    $Installed = Install-ScubaModule -ModuleName $ModuleName -MinimumVersion $Module.ModuleVersion -MaximumVersion $Module.MaximumVersion -Scope $Scope
                }
                catch {
                    Write-Warning $_.Exception.Message
                    continue
                }

                # After installing, check for the new installed version
                $PostInstallStatus = Get-ScubaModuleDependencyStatus -ModuleName $ModuleName -MinimumVersion $Module.ModuleVersion -MaximumVersion $Module.MaximumVersion
                $InstalledVersion = $PostInstallStatus.BestVersionToKeep
                if ($InstalledVersion) {
                    Write-Information -MessageData "Installed ${ModuleName} ${InstalledVersion} from $($Installed.Repository)."
                }
                else {
                    Write-Warning "${ModuleName} was not installed."
                    continue
                }

                # Check if versions above maximum still exist
                if ($PostInstallStatus.VersionsAboveMaximum.Count -gt 0) {
                    $HighestVersion = ($PostInstallStatus.VersionsAboveMaximum | Sort-Object -Descending | Select-Object -First 1)
                    $MaxVersion = $Module.MaximumVersion

                    # Debug message acknowledging both versions
                    Write-Debug "${ModuleName}: ${InstalledVersion} (acceptable) is installed, but ${HighestVersion} (above maximum) will be loaded by default."

                    if (-not $ModuleWarnings) {
                        $ModuleWarnings = @()
                    }
                    $ModuleWarnings += "${ModuleName}: Version ${HighestVersion} is installed but exceeds maximum (${MaxVersion}). PowerShell will load ${HighestVersion} by default, which may cause compatibility issues. Run 'Reset-ScubaGearDependencies' to clean up."
                }
            }
        }
        else {
            try {
                $Installed = Install-ScubaModule -ModuleName $ModuleName -MinimumVersion $Module.ModuleVersion -MaximumVersion $Module.MaximumVersion -Scope $Scope
            }
            catch {
                Write-Warning $_.Exception.Message
                continue
            }
            if ($Installed -and $Installed.Version) {
                Write-Information -MessageData "Installed the latest acceptable version of ${ModuleName}: $($Installed.Version) from $($Installed.Repository)."
            }
            else {
                Write-Warning "${ModuleName} was not installed."
            }
        }
    }

    if ($NoOPA -eq $true) {
        Write-Information -MessageData "Skipping Download for OPA.`n"
    }
    else {
        try {
            Install-OPAforSCuBA -OPAExe $OPAExe -ExpectedVersion $ExpectedVersion -OperatingSystem $OperatingSystem -ScubaParentDirectory $ScubaParentDirectory
        }
        catch {
            $Error[0] | Format-List -Property * -Force | Out-Host
        }
    }

    if ($NoMSAL -eq $true) {
        Write-Information -MessageData "Skipping Download for MSAL.`n"
    }
    else {
        try {
            Install-MsalForScuBA
        }
        catch {
            $Error[0] | Format-List -Property * -Force | Out-Host
        }
    }

    # Stop the clock and report total elapsed time
    $Stopwatch.stop()
    Write-Output "ScubaGear setup time elapsed (in seconds): $([math]::Round($stopwatch.Elapsed.TotalSeconds,0))"

    # Display all warnings at the end
    if ($ModuleWarnings -and $ModuleWarnings.Count -gt 0) {
        Write-Information "" -InformationAction Continue

        # Build the entire warning message as an array
        $ErrorOutput = @()
        $ErrorOutput += ""
        $ErrorOutput += "Warning:"

        # Collect all error messages
        foreach ($Warning in $ModuleWarnings) {
            # Split on " Run " to separate the error message from the recommended action
            $splitIndex = $Warning.LastIndexOf(" Run ")

            if ($splitIndex -gt 0) {
                $ErrorMessage = $Warning.Substring(0, $splitIndex)
                $ErrorOutput += $ErrorMessage
            }
            else {
                # Fallback if " Run " not found
                $ErrorOutput += $Warning
            }
        }

        # Add single RECOMMENDED ACTION section
        $ErrorOutput += ""
        $ErrorOutput += "--- RECOMMENDED ACTION ---"
        $ErrorOutput += "Run 'Reset-ScubaGearDependencies' to clean up."
        $ErrorOutput += ""
        $ErrorOutput += "Additional Information:"
        $ErrorOutput += "  - This issue occurs when a module version exceeds the maximum tested version."
        $ErrorOutput += "  - PowerShell loads the highest version by default, which may cause compatibility issues."
        $ErrorOutput += "  - Follow the recommended action to remove problematic versions."
        $ErrorOutput += ""

        # Output the entire message at once
        $Host.UI.WriteErrorLine($($ErrorOutput -join "`n"))
    }

    $InformationPreference = $PreferenceStack.Pop()
    $DebugPreference = $PreferenceStack.Pop()
}

function Install-OPAforSCuBA {
    <#
    .SYNOPSIS
        This script installs the required OPA executable used by the
        assessment tool
    .DESCRIPTION
        Installs the OPA executable required to support SCuBAGear.
    .PARAMETER $ExpectedVersion
        The version of OPA Rego to be downloaded, must be in "x.x.x" format.
    .PARAMETER $OPAExe
        The file name that the opa executable is to be saved as.
    .PARAMETER $OperatingSystem
        The operating system the program is running on.  Valid values are 'Windows', 'MacOS', and 'Linux'.
    .PARAMETER $ScubaParentDirectory
        Directory to contain ScubaGear artifacts. Defaults to <home>.
    .EXAMPLE
        Install-OPAforSCuBA
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [Alias('version')]
        [string]
        $ExpectedVersion = [ScubaConfig]::GetOpaVersion(),
        [Parameter(Mandatory = $false)]
        [Alias('name')]
        [string]
        $OPAExe = "",
        [Parameter(Mandatory = $false)]
        [ValidateSet('Windows','MacOS','Linux')]
        [Alias('os')]
        [string]
        $OperatingSystem  = "Windows",
        [Parameter(Mandatory=$false)]
        [ValidateScript({Test-Path -Path $_ -PathType Container})]
        [string]
        $ScubaParentDirectory = $env:USERPROFILE
    )

    # Constants
    $ACCEPTABLEVERSIONS = @([ScubaConfig]::GetCompatibleOpaVersions()) + @([ScubaConfig]::GetOpaVersion())
    $ACCEPTABLEVERSIONS = $ACCEPTABLEVERSIONS | Sort-Object -Unique
    $FILENAME = @{
        Windows = [ScubaConfig]::GetOpaExecutable("Windows");
        MacOS   = [ScubaConfig]::GetOpaExecutable("MacOS");
        Linux   = [ScubaConfig]::GetOpaExecutable("Linux")
    }

    # Set preferences for writing messages
    $PreferenceStack = New-Object -TypeName System.Collections.Stack
    $PreferenceStack.Push($DebugPreference)
    $PreferenceStack.Push($InformationPreference)
    $PreferenceStack.Push($ErrorActionPreference)
    $DebugPreference = "Continue"
    $InformationPreference = "Continue"
    $ErrorActionPreference = "Stop"
    $ScubaHiddenHome = Join-Path -Path $ScubaParentDirectory -ChildPath '.scubagear'
    $ScubaTools = Join-Path -Path $ScubaHiddenHome -ChildPath 'Tools'
    if((Test-Path -Path $ScubaTools) -eq $false) {
        New-Item -ItemType Directory -Force -Path $ScubaTools | Out-Null
        Write-Information "" | Out-Host
    }
    if(-not $ACCEPTABLEVERSIONS.Contains($ExpectedVersion)) {
        $AcceptableVersionsString = $ACCEPTABLEVERSIONS -join "`r`n"
        throw "Version parameter entered, $ExpectedVersion, is not in the list of acceptable versions. Acceptable versions are:`r`n$AcceptableVersionsString"
    }
    $Filename = $FILENAME.$OperatingSystem
    if($OPAExe -eq "") {
        $OPAExe = $Filename
    }
    if(Test-Path -Path ( Join-Path $ScubaTools $OPAExe) -PathType Leaf) {
        $Result = Confirm-OPAHash -out $OPAExe -version $ExpectedVersion -name $Filename
        if($Result[0]) {
            Write-Debug "${OPAExe}: ${ExpectedVersion} already has latest installed."
        }
        else {
            if($OPAExe -eq $Filename) {
                Write-Information -MessageData "SHA256 verification failed, downloading new executable" | Out-Host
                InstallOPA -out $OPAExe -version $ExpectedVersion -name $Filename
            }
            else {
                Write-Warning "SHA256 verification failed, please confirm file name is correct & remove old file before running script" | Out-Host
            }
        }
    }
    else {
        InstallOPA -out $OPAExe -version $ExpectedVersion -name $Filename
    }

    $ErrorActionPreference = $PreferenceStack.Pop()
    $InformationPreference = $PreferenceStack.Pop()
    $DebugPreference = $PreferenceStack.Pop()
}

function Get-OPAFile {
    <#
        .SYNOPSIS Internal
    #>
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('out')]
        [string]$OPAExe,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('version')]
        [string]$ExpectedVersion,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('name')]
        [string]$Filename
    )

    $InstallUrl = "https://openpolicyagent.org/downloads/v$($ExpectedVersion)/$($Filename)"
    $OutFile = ( Join-Path $ScubaTools $OPAExe ) #(Join-Path (Get-Location).Path $OPAExe)

    try {
        $Display = "Downloading OPA executable"
        Start-BitsTransfer -Source $InstallUrl -Destination $OutFile -DisplayName $Display -MaxDownloadTime 300
        Write-Information -MessageData "Installed the specified OPA version (${ExpectedVersion}) to ${OutFile}" | Out-Host
    }
    catch {
        $Error[0] | Format-List -Property * -Force | Out-Host
        throw "Unable to download OPA executable. To try manually downloading, see details found under the section titled 'OPA Installation' within the 'Dependencies' markdown linked in the README" | Out-Host
    }
}

function Get-ExeHash {
    <#
    .SYNOPSIS
    Computes and validates the hash of an executable file.
    .DESCRIPTION
    Calculates the SHA256 hash of an executable file and compares it with an expected version string.
    .PARAMETER Filename
    The name of the executable file to hash.
    .PARAMETER ExpectedVersion
    The expected version or hash value to validate against.
    .FUNCTIONALITY
    Internal
    #>
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('name')]
        [string]$Filename,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('version')]
        [string]$ExpectedVersion
    )

    $InstallUrl = "https://openpolicyagent.org/downloads/v$($ExpectedVersion)/$($Filename).sha256"
    $OutFile = (Join-Path (Get-Location).Path $InstallUrl.SubString($InstallUrl.LastIndexOf('/')))
    try {
        $WebClient = New-Object System.Net.WebClient
        $WebClient.DownloadFile($InstallUrl, $OutFile)
    }
    catch {
        $Error[0] | Format-List -Property * -Force | Out-Host
        Write-Error "Unable to download OPA SHA256 hash for verification" | Out-Host
    }
    finally {
        $WebClient.Dispose()
    }
    $Hash = ($(Get-Content $OutFile -raw) -split " ")[0]
    Remove-Item $OutFile
    return $Hash
}

function Confirm-OPAHash {
    <#
        .SYNOPSIS Internal
    #>
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('out')]
        [string]$OPAExe,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('version')]
        [string]$ExpectedVersion,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('name')]
        [string]
        $Filename
    )
    if ((Get-FileHash ( Join-Path $ScubaTools $OPAExe ) -Algorithm SHA256 ).Hash -ne $(Get-ExeHash -name $Filename -version $ExpectedVersion)) {
        return $false, "SHA256 verification failed, retry download or install manually. See README under 'Download the required OPA executable' for instructions."
    }
    return $true, "Downloaded OPA version ($ExpectedVersion) SHA256 verified successfully`n"
}

function InstallOPA {
    <#
        .SYNOPSIS Internal
    #>
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('out')]
        [string]$OPAExe,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('version')]
        [string]$ExpectedVersion,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [Alias('name')]
        [string]
        $Filename
    )

    Get-OPAFile -out $OPAExe -version $ExpectedVersion -name $Filename
    Confirm-OPAHash -out $OPAExe -version $ExpectedVersion -name $Filename
}

function Copy-SCuBASampleReport {
    <#
    .SYNOPSIS
    Copy sample reports to user defined location.
    .Description
    This function makes copies of the sample reports included with the installed ScubaGear module.
    .Parameter Destination
    Where to copy the samples. Defaults to <user home>\ScubaGear\samples\reports
    .Example
    Copy-SCuBASampleReport
    .Functionality
    Public
    .NOTES
    SuppressMessage for PSReviewUnusedParameter due to linter bug. Open issue to remove if/when fixed.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    param (
        [Parameter(Mandatory = $false)]
        [ValidateScript({Test-Path -Path $_ -IsValid})]
        [string]
        $DestinationDirectory = (Join-Path -Path $env:USERPROFILE -ChildPath "ScubaGear/samples/reports"),
        [Parameter(Mandatory = $false)]
        [switch]
        $Force
    )

    $SourceDirectory = Join-Path -Path $PSScriptRoot -ChildPath "..\..\Sample-Reports\"
    Copy-ScubaModuleFile -SourceDirectory $SourceDirectory -DestinationDirectory $DestinationDirectory -Force:$Force
}

function Copy-SCuBASampleConfigFile {
    <#
    .SYNOPSIS
    Copy sample configuration files to user defined location.
    .Description
    This function makes copies of the sample configuration files included with the installed ScubaGear module.
    .Parameter Destination
    Where to copy the samples. Defaults to <user home>\ScubaGear\samples\config-files
    .Example
    Copy-SCuBASampleConfigFile
    .Functionality
    Public
    .NOTES
    SuppressMessage for PSReviewUnusedParameter due to linter bug. Open issue to remove if/when fixed.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    param (
        [Parameter(Mandatory = $false)]
        [ValidateScript({Test-Path -Path $_ -IsValid})]
        [string]
        $DestinationDirectory = (Join-Path -Path $env:USERPROFILE -ChildPath "ScubaGear/samples/config-files"),
        [Parameter(Mandatory = $false)]
        [switch]
        $Force
    )

    $SourceDirectory = Join-Path -Path $PSScriptRoot -ChildPath "..\..\Sample-Config-Files\"
    Copy-ScubaModuleFile -SourceDirectory $SourceDirectory -DestinationDirectory $DestinationDirectory -Force:$Force
}

function Copy-ScubaModuleFile {
    <#
    .SYNOPSIS
    Copy Scuba module files (read-only) to user defined location.
    .Description
    This function makes copies of files included with the installed ScubaGear module.
    .Parameter Destination
    Where to copy the files.
    .Example
    Copy-ScubaModuleFile =Destination SomeWhere
    .Functionality
    Private
    .NOTES
    SuppressMessage for PSReviewUnusedParameter due to linter bug. Open issue to remove if/when fixed.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateScript({Test-Path -Path $_ -PathType Container})]
        [string]
        $SourceDirectory,
        [Parameter(Mandatory = $true)]
        [ValidateScript({Test-Path -Path $_ -IsValid})]
        [string]
        $DestinationDirectory,
        [Parameter(Mandatory = $false)]
        [switch]
        $Force
    )

    if (-not (Test-Path -Path $DestinationDirectory -PathType Container)){
        New-Item -ItemType Directory -Path $DestinationDirectory | Out-Null
    }

    try {
        Get-ChildItem -Path $SourceDirectory | Copy-Item -Destination $DestinationDirectory -Recurse -Container -Force:$Force -ErrorAction Stop 2> $null
        Get-ChildItem -Path $DestinationDirectory -File -Recurse | ForEach-Object {$_.IsReadOnly = $true}
    }
    catch {
        throw "Scuba copy module files failed."
    }
}


function New-SCuBAConfig {
    <#
    .SYNOPSIS
    Generate a config file for the ScubaGear tool
    .Description
    Using provided user input generate a config file to run ScubaGear tailored to the end user.
    The configurable exclusion sections for each product are generated dynamically from the
    ScubaGear configuration schema (schemas/ScubaConfigSchema.json) rather than being
    hardcoded, so the generated template automatically stays in sync with what the config validator
    accepts (product namespaces, per-policy exclusion types, and their structures).
    This cmdlet is the cross-platform (macOS/Linux) alternative to the Windows-only
    ScubaGear Configuration UI (Start-SCuBAConfigApp).
    .Parameter ProductNames
    A list of one or more M365 shortened product names that the tool will assess when it is executed. Acceptable product name values are listed below.
    To assess Azure Active Directory you would enter the value aad.
    To assess Exchange Online you would enter exo and so forth.
    - Azure Active Directory: aad
    - Microsoft Security Suite stack: securitysuite
    - Exchange Online: exo
    - MS Power Platform: powerplatform
    - Power BI: powerbi
    - SharePoint Online: sharepoint
    - MS Teams: teams.
    Use '*' to run all baselines.
    .Parameter OrgName
    The organization display name to include in the generated configuration.
    .Parameter OrgUnitName
    The organizational unit or department name to include in the generated configuration.
    .Parameter M365Environment
    This parameter is used to authenticate to the different commercial/government environments.
    Valid values include "commercial", "gcc", "gcchigh", or "dod".
    - For M365 tenants with E3/E5 licenses enter the value **"commercial"**.
    - For M365 Government community cloud tenants with G3/G5 licenses enter the value **"gcc"**.
    - For M365 Government community cloud High tenants enter the value **"gcchigh"**.
    - For M365 Department of Defense tenants enter the value **"dod"**.
    Default value is 'commercial'.
    .Parameter OPAPath
    The folder location of the OPA Rego executable file.
    The OPA Rego executable embedded with this project is located in the project's root folder.
    If you want to execute the tool using a version of OPA Rego located in another folder,
    then customize the variable value with the full path to the alternative OPA Rego exe file.
    .Parameter LogIn
    A `$true` or `$false` variable that if set to `$true`
    will prompt you to provide credentials if you want to establish a connection
    to the specified M365 products in the **$ProductNames** variable.
    For most use cases, leave this variable to be `$true`.
    A connection is established in the current PowerShell terminal session with the first authentication.
    If you want to run another verification in the same PowerShell session simply set
    this variable to be `$false` to bypass the reauthenticating in the same session. Default is $true.
    Note: securitysuite will ask for authentication even if this variable is set to `$false`
    ;;;.Parameter Version
    ;;;Will output the current ScubaGear version to the terminal without running this cmdlet.
    .Parameter AppID
    The application ID of the service principal that's used during certificate based
    authentication. A valid value is the GUID of the application ID (service principal).
    .Parameter CertificateThumbprint
    The thumbprint value specifies the certificate that's used for certificate base authentication.
    The underlying PowerShell modules retrieve the certificate from the user's certificate store.
    As such, a copy of the certificate must be located there.
    .Parameter Organization
    Specify the organization that's used in certificate based authentication.
    Use the tenant's tenantname.onmicrosoft.com domain for the parameter value.
    .Parameter OutPath
    The folder path where both the output JSON and the HTML report will be created.
    The folder will be created if it does not exist. Defaults to current directory.
    .Parameter OutFolderName
    The name of the folder in OutPath where both the output JSON and the HTML report will be created.
    Defaults to "M365BaselineConformance". The client's local timestamp will be appended.
    .Parameter OutProviderFileName
    The name of the Provider output JSON created in the folder created in OutPath.
    Defaults to "ProviderSettingsExport".
    .Parameter OutRegoFileName
    The name of the Rego output JSON and CSV created in the folder created in OutPath.
    Defaults to "RegoOutput".
    .Parameter OutReportName
    The name of the main html file page created in the folder created in OutPath.
    Defaults to "BaselineReports".
    .Parameter OutJsonFileName
    The consolidated JSON results filename without the extension. Defaults to "ScubaResults".
    .Parameter OutCsvFileName
    The CSV results filename without the extension. Defaults to "ScubaResults".
    .Parameter OutActionPlanFileName
    The action plan filename without the extension. Defaults to "ActionPlan".
    .Parameter NumberOfUUIDCharactersToTruncate
    The number of UUID characters to truncate in generated output filenames. Valid values are 0, 13, 18, or 36.
    .Parameter DisconnectOnExit
    Disconnect all active connections and discard the cached sign-in tokens when ScubaGear finishes (default: $true)
    .Parameter ConfigLocation
    The folder path where the generated SampleConfig.yaml will be created. The folder is created if it
    does not already exist. Defaults to the user's Desktop, falling back to the home directory on
    platforms where no Desktop path is available (e.g., headless Linux).
    .Parameter OmitPolicy
    A comma-separated list of policies to exclude from the ScubaGear report, e.g., MS.AAD.1.1v1.
    Note that the rationales will need to be manually added to the resulting config file.
    Tab completion is available for this parameter and is populated from the ScubaGear baselines.
    A policy ID that has been renumbered or replaced (see mappings/scuba-baseline-policy-migrations.csv) is
    mapped to its replacement with a warning; policies that were removed or split are skipped with a warning.
    .Parameter ExclusionPolicy
    A comma-separated list of exclusion-supporting policy IDs to include in the generated config's
    exclusion sections, e.g., MS.AAD.1.1v1. When omitted, every exclusion-supporting policy for the
    selected products is generated. Tab completion is available and is populated from the ScubaGear
    configuration schema. Policies whose assessment reads another policy's exemptions are generated
    together with that policy: requesting MS.AAD.2.1v2 also generates MS.AAD.2.5v1, because the users and
    groups exempted from MS.AAD.2.1v2 must be targeted by a policy that meets
    MS.AAD.2.5v1. Retired policy IDs are handled as described for OmitPolicy.
    .Parameter AnnotatePolicy
    A comma-separated list of policies to annotate in the ScubaGear report, e.g., MS.AAD.1.1v1.
    Entries are added under the AnnotatePolicy section; the required comment must be added manually
    to the resulting config file. Tab completion is available and is populated from the ScubaGear
    baselines. Retired policy IDs are handled as described for OmitPolicy.
    .Parameter SkipDoH
    When $true, ScubaGear will not retry failed DNS queries over DNS-over-HTTPS. Default is $false.
    .Parameter PreferredDnsResolvers
    A comma-separated list of preferred DNS resolver IPv4 addresses used to fetch SPF, DKIM, and DMARC
    records. Each value must be a valid IPv4 address.
    .EXAMPLE
    New-SCuBAConfig
    Generates SampleConfig.yaml on the user's Desktop using the default product set
    (aad, exo, sharepoint, teams).
    .EXAMPLE
    New-SCuBAConfig -ProductNames aad, exo, teams
    Generates a config that assesses only Entra ID, Exchange Online, and Teams.
    .EXAMPLE
    New-SCuBAConfig -ProductNames '*'
    Generates a config that includes every supported product baseline.
    .EXAMPLE
    New-SCuBAConfig -ConfigLocation 'C:\ScubaGear\Configs'
    Saves the generated SampleConfig.yaml to the specified folder instead of the default Desktop location.
    .EXAMPLE
    New-SCuBAConfig -Organization contoso.onmicrosoft.com -AppID '00000000-0000-0000-0000-000000000000' -CertificateThumbprint 'A1B2C3D4E5F6A7B8C9D0E1F2A3B4C5D6E7F8A9B0'
    Pre-populates the config with service principal (non-interactive) authentication values.
    .EXAMPLE
    New-SCuBAConfig -OmitPolicy MS.AAD.1.1v1, MS.EXO.1.1v2
    Generates a config that omits the specified policies. Open the resulting file to add the
    required rationales for each omitted policy.
    .EXAMPLE
    New-SCuBAConfig -ExclusionPolicy MS.AAD.1.1v1, MS.AAD.7.4v1
    Generates a config whose exclusion section contains only the specified policies instead of every
    exclusion-supporting policy for the selected products.
    .EXAMPLE
    New-SCuBAConfig -AnnotatePolicy MS.AAD.1.1v1, MS.EXO.1.1v2
    Generates a config that annotates the specified policies. Open the resulting file to add the
    required comment for each annotated policy.
    .EXAMPLE
    New-SCuBAConfig -PreferredDnsResolvers 1.1.1.1, 8.8.8.8 -SkipDoH $true
    Sets preferred DNS resolvers and disables DNS-over-HTTPS retries in the generated config.
    .Functionality
    Public
    #>
    [CmdletBinding(DefaultParameterSetName='Report')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    param (

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $Description = "YAML configuration file with default description", #(Join-Path -Path $env:USERPROFILE -ChildPath ".scubagear\Tools"),

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OrgName,

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OrgUnitName,

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        # ValidateSet cannot be generated at runtime on PowerShell 5.1, so the accepted products are
        # validated against AllProductNames in ScubaConfigDefaults.json instead of being hardcoded.
        [ValidateScript({
            $Supported = @([ScubaConfig]::ScubaDefault('AllProductNames')) + '*'
            foreach ($Name in $_) {
                if ($Supported -cnotcontains $Name) {
                    throw "'$Name' is not a supported product. Supported products are: $($Supported -join ', ')."
                }
            }
            $true
        })]
        [ArgumentCompleter({
            param($CommandName, $ParameterName, $WordToComplete)
            @([ScubaConfig]::ScubaDefault('AllProductNames')) + '*' | Where-Object { $_ -like "$WordToComplete*" }
        })]
        [string[]]
        $ProductNames,

        [Parameter(Mandatory = $false)]
        [ValidateScript({
            $Supported = [ScubaConfig]::GetSupportedEnvironments()
            if ($Supported -cnotcontains $_) {
                throw "'$_' is not a supported environment. Supported environments are: $($Supported -join ', ')."
            }
            $true
        })]
        [ArgumentCompleter({
            param($CommandName, $ParameterName, $WordToComplete)
            [ScubaConfig]::GetSupportedEnvironments() | Where-Object { $_ -like "$WordToComplete*" }
        })]
        [ValidateNotNullOrEmpty()]
        [string]
        $M365Environment = "commercial",

        [Parameter(Mandatory = $false)]
        [ValidateScript({Test-Path -PathType Container $_})]
        [string]
        $OPAPath = ".", #(Join-Path -Path $env:USERPROFILE -ChildPath ".scubagear\Tools"),

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [ValidateSet($true, $false)]
        [boolean]
        $LogIn = $true,

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [ValidateSet($true, $false)]
        [boolean]
        $DisconnectOnExit = $true,

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [ValidateSet($true, $false)]
        [boolean]
        $SkipDoH = $false,

        [Parameter(Mandatory = $false)]
        [ValidatePattern('^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$')]
        [string[]]
        $PreferredDnsResolvers = @(),

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OutPath = '.',

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AppID,

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $CertificateThumbprint,

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $Organization,

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OutFolderName = "M365BaselineConformance",

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OutProviderFileName = "ProviderSettingsExport",

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OutRegoFileName = "RegoOutput",

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OutReportName = "BaselineReports",

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OutJsonFileName = [ScubaConfig]::ScubaDefault('DefaultOutJsonFileName'),

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OutCsvFileName = [ScubaConfig]::ScubaDefault('DefaultOutCsvFileName'),

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OutActionPlanFileName = [ScubaConfig]::ScubaDefault('DefaultOutActionPlanFileName'),

        [Parameter(Mandatory = $false)]
        [ValidateSet(0, 13, 18, 36)]
        [int]
        $NumberOfUUIDCharactersToTruncate = [ScubaConfig]::ScubaDefault('DefaultNumberOfUUIDCharactersToTruncate'),

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]
        $ConfigLocation = [Environment]::GetFolderPath('Desktop'),

        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [ArgumentCompleter({
            # Runs in the caller's scope, so resolve the baselines file from the command's module base
            # rather than relying on module-private helpers or $PSScriptRoot.
            param($CommandName, $ParameterName, $WordToComplete, $CommandAst, $FakeBoundParameters)
            $ModuleBase = (Get-Command -Name $CommandName -ErrorAction SilentlyContinue).Module.ModuleBase
            if (-not $ModuleBase) { return }
            $BaselinePath = Join-Path -Path $ModuleBase -ChildPath "..\..\schemas\ScubaBaselines.json"
            if (-not (Test-Path -Path $BaselinePath)) {
                # When imported via the ScubaGear root module, the schemas folder is one level up instead.
                $BaselinePath = Join-Path -Path $ModuleBase -ChildPath "schemas\ScubaBaselines.json"
                if (-not (Test-Path -Path $BaselinePath)) { return }
            }
            $Baselines = (Get-Content -Path $BaselinePath -Raw | ConvertFrom-Json).baselines
            foreach ($Product in $Baselines.PSObject.Properties.Name) {
                foreach ($Policy in $Baselines.$Product) {
                    if ($Policy.id -like "$WordToComplete*") {
                        [System.Management.Automation.CompletionResult]::new($Policy.id, $Policy.id, 'ParameterValue', $Policy.id)
                    }
                }
            }
        })]
        [string[]]
        $OmitPolicy = @(),

        [Parameter(Mandatory = $false)]
        [ArgumentCompleter({
            # Runs in the caller's scope; resolve the config schema from the command's module base. Only
            # policies that support an exclusion are offered (from the schema's policyExclusionMappings).
            param($CommandName, $ParameterName, $WordToComplete, $CommandAst, $FakeBoundParameters)
            $ModuleBase = (Get-Command -Name $CommandName -ErrorAction SilentlyContinue).Module.ModuleBase
            if (-not $ModuleBase) { return }
            # Module path is ...\Modules\ScubaConfig; the schema lives in ...\schemas
            # Construct the full path to the schema file.
            $SchemaPath = Join-Path -Path $ModuleBase -ChildPath "..\..\schemas\ScubaConfigSchema.json"
            if (-not (Test-Path -Path $SchemaPath)) {
                # When imported via the ScubaGear root module, the schemas folder is nested instead.
                $SchemaPath = Join-Path -Path $ModuleBase -ChildPath "schemas\ScubaConfigSchema.json"
                if (-not (Test-Path -Path $SchemaPath)) { return }
            }
            $Mappings = (Get-Content -Path $SchemaPath -Raw | ConvertFrom-Json).schemaMetadata.policyExclusionMappings
            foreach ($PolicyId in $Mappings.PSObject.Properties.Name) {
                if ($PolicyId -eq '_comment') { continue }
                if ($PolicyId -like "$WordToComplete*") {
                    # Return a completion result for the current policy ID.
                    [System.Management.Automation.CompletionResult]::new($PolicyId, $PolicyId, 'ParameterValue', $PolicyId)
                }
            }
        })]
        [string[]]
        $ExclusionPolicy = @(),

        [Parameter(Mandatory = $false)]
        [ArgumentCompleter({
            # Runs in the caller's scope, so resolve the baselines file from the command's module base
            # rather than relying on module-private helpers or $PSScriptRoot.
            param($CommandName, $ParameterName, $WordToComplete, $CommandAst, $FakeBoundParameters)
            $ModuleBase = (Get-Command -Name $CommandName -ErrorAction SilentlyContinue).Module.ModuleBase
            if (-not $ModuleBase) { return }
            $BaselinePath = Join-Path -Path $ModuleBase -ChildPath "..\..\schemas\ScubaBaselines.json"
            if (-not (Test-Path -Path $BaselinePath)) {
                # When imported via the ScubaGear root module, the schemas folder is one level up instead.
                $BaselinePath = Join-Path -Path $ModuleBase -ChildPath "schemas\ScubaBaselines.json"
                if (-not (Test-Path -Path $BaselinePath)) { return }
            }
            $Baselines = (Get-Content -Path $BaselinePath -Raw | ConvertFrom-Json).baselines
            foreach ($Product in $Baselines.PSObject.Properties.Name) {
                foreach ($Policy in $Baselines.$Product) {
                    if ($Policy.id -like "$WordToComplete*") {
                        # Return a completion result for the current policy ID.
                        [System.Management.Automation.CompletionResult]::new($Policy.id, $Policy.id, 'ParameterValue', $Policy.id)
                    }
                }
            }
        })]
        [string[]]
        $AnnotatePolicy = @()
    )

    # Parameters that are used to control this cmdlet's output and are not valid ScubaGear config settings.
    $NonConfigParameters = @("OmitPolicy", "ConfigLocation", "ExclusionPolicy", "AnnotatePolicy")

    $Config = New-Object ([System.Collections.specialized.OrderedDictionary])

    # Populate the general settings section from the bound/default parameter values.
    ($MyInvocation.MyCommand.Parameters).Keys | ForEach-Object {
        # Skip any parameters that are listed as non-config parameters.
        if ($NonConfigParameters -contains $_) {
            return
        }
        # Skip parameters that are not part of the ScubaGear configuration.
        $Val = (Get-Variable -Name $_ -EA SilentlyContinue).Value
        if ($Val.length -gt 0) {
            $Config.add($_, $Val)
        }
    }

    # The ScubaGear configuration schema is the single source of truth for which products support
    # exclusions, which exclusion type(s) each policy supports, and the exact structure of every
    # exclusion type. Building the template from it (instead of hardcoding) keeps the generated config
    # in sync with what the config validator accepts.
    $SchemaPath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\schemas\ScubaConfigSchema.json"

    # Resolves a JSON Schema "$ref" (e.g. "#/definitions/exclusionTypes/CapExclusions") to its node.
    function Resolve-SchemaReference {
        param($Reference, $Schema)
        $Node = $Schema
        foreach ($Segment in ($Reference.TrimStart('#').Trim('/') -split '/')) {
            $Node = $Node.$Segment
        }
        return $Node
    }

    # Builds an empty, correctly-shaped template for a schema node: objects become ordered dictionaries
    # of their properties, arrays become a single empty placeholder entry, and scalars become "".
    function New-SchemaTemplate {
        param($Node, $Schema)
        if ($Node.PSObject.Properties.Name -contains '$ref') {
            $Node = Resolve-SchemaReference -Reference $Node.'$ref' -Schema $Schema
        }
        # If the node contains a "$ref", resolve it to the actual schema node before continuing.
        switch ($Node.type) {
            'object' {
                # Create an ordered dictionary to hold the template for this object node.
                $Template = [ordered]@{}
                foreach ($PropertyName in $Node.properties.PSObject.Properties.Name) {
                    if ($PropertyName -eq '_comment') { continue }
                    # Recursively build the template for this property based on its schema node.
                    $Template[$PropertyName] = New-SchemaTemplate -Node $Node.properties.$PropertyName -Schema $Schema
                }
                return $Template
            }
            # Unary comma keeps the single-element array from being unwrapped to a scalar on return,
            # so the field renders as a YAML list placeholder the user can add entries to.
            'array' { return ,@("") }
            default { return "" }
        }
    }

    # Policy IDs that exist in the current baselines and the legacy -> replacement mappings. They let the
    # OmitPolicy, AnnotatePolicy, and ExclusionPolicy parameters recognize an ID that has been replaced or
    # renumbered (for example MS.AAD.2.1v1 -> MS.AAD.2.1v2) instead of silently generating an entry
    # that no longer matches any policy.
    $CurrentPolicyIds = @{}
    $BaselinesPath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\schemas\ScubaBaselines.json"
    if (Test-Path -Path $BaselinesPath) {
        $CurrentBaselines = (Get-Content -Path $BaselinesPath -Raw | ConvertFrom-Json).baselines
        foreach ($BaselineProduct in $CurrentBaselines.PSObject.Properties.Name) {
            foreach ($BaselinePolicy in $CurrentBaselines.$BaselineProduct) {
                $CurrentPolicyIds[$BaselinePolicy.id.ToUpper()] = $true
            }
        }
    }
    $PolicyMigrations = @{}
    $MigrationsPath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\mappings\scuba-baseline-policy-migrations.csv"
    if (Test-Path -Path $MigrationsPath) {
        foreach ($Row in (Import-Csv -Path $MigrationsPath)) {
            $OldId = ([string]$Row.'Old ID').Trim()
            if ($OldId) {
                $PolicyMigrations[$OldId.ToUpper()] = [string]$Row.'New ID'
            }
        }
    }

    # Returns the policy ID to use for a requested ID, or $null when the ID should be skipped. An ID that is
    # still in the current baselines is returned unchanged. A retired ID with exactly one replacement is
    # replaced (with a warning); retired IDs that were removed or split are skipped with a warning.
    function Resolve-LegacyPolicyId {
        param([string]$PolicyId, [string]$ParameterName)
        $Key = $PolicyId.ToUpper()
        if ($CurrentPolicyIds.ContainsKey($Key) -or -not $PolicyMigrations.ContainsKey($Key)) {
            return $PolicyId
        }
        $NewIds = @([regex]::Matches($PolicyMigrations[$Key], 'MS\.[A-Za-z]+\.\d+\.\d+[Vv]\d+') | ForEach-Object { $_.Value })
        if ($NewIds.Count -eq 1) {
            Write-Warning "The policy, $PolicyId, in the $ParameterName parameter has been migrated to $($NewIds[0]). Using $($NewIds[0])."
            return $NewIds[0]
        }
        if ($NewIds.Count -eq 0) {
            Write-Warning "The policy, $PolicyId, in the $ParameterName parameter has been removed and is no longer assessed. Skipping."
        }
        else {
            Write-Warning "The policy, $PolicyId, in the $ParameterName parameter was replaced by multiple policies ($($NewIds -join ', ')). Specify the replacement policies instead. Skipping."
        }
        return $null
    }

    # Discover schema-defined product namespaces for exclusion generation.
    $Schema = $null
    $NamespaceExclusionFields = @{}
    $ShortNameToNamespace = @{}
    # Determine which products are selected based on the input $ProductNames parameter.
    $SelectedProducts = if ($ProductNames -contains '*') {
        @([ScubaConfig]::ScubaDefault('AllProductNames'))
    }
    else {
        # Use the provided list of product names as-is.
        $ProductNames
    }

    # Load the schema from the specified path if it exists.
    if (Test-Path -Path $SchemaPath) {
        $Schema = Get-Content -Path $SchemaPath -Raw | ConvertFrom-Json
        # Iterate through the top-level properties of the schema to build the namespace exclusion fields and short name mappings.
        foreach ($PropertyName in $Schema.properties.PSObject.Properties.Name) {
            $PropertyNode = $Schema.properties.$PropertyName
            if (-not $PropertyNode.patternProperties) { continue }
            # Iterate through the pattern properties of the current top-level property node.
            foreach ($Pattern in $PropertyNode.patternProperties.PSObject.Properties.Name) {
                $PatternNode = $PropertyNode.patternProperties.$Pattern
                if (-not $PatternNode.properties) { continue }
                # Add the properties of the current pattern node to the namespace exclusion fields.
                $NamespaceExclusionFields[$PropertyName] = $PatternNode.properties
                if ($Pattern -match 'MS\\\.([A-Za-z]+)\\\.') {
                    $ShortNameToNamespace[$Matches[1].ToLower()] = $PropertyName
                }
            }
        }
    }

    # Define the namespace for omitted policies.
    $OmissionNamespace = "OmitPolicy"

    # List to track which policies the user specified in $OmitPolicy are properly formatted
    $OmitPolicyValidated = @()

    # Build the omitted policies template; only add the section if at least one policy was provided.
    $OmitEntries = [ordered]@{}

    foreach ($Policy in $OmitPolicy) {
        if (-not ($Policy -match "^ms\.[a-z]+\.[0-9]+\.[0-9]+v[0-9]+$")) {
            # Note that -match is a case insensitive match
            # Note that the regex does not validate the product name
            $Warning = "The policy, $Policy, in the OmitPolicy parameter, is not a valid "
            $Warning += "policy ID. Expected format 'MS.[PRODUCT].[GROUP].[NUMBER]v[VERSION]', "
            $Warning += "e.g., 'MS.SECURITYSUITE.1.1v1'. Skipping."
            Write-Warning $Warning
            Continue
        }
        $Policy = Resolve-LegacyPolicyId -PolicyId $Policy -ParameterName 'OmitPolicy'
        if ($null -eq $Policy) { Continue }
        $Product = ($Policy -Split "\.")[1]
        # Here's where the product name is validated
        if (-not ($SelectedProducts -Contains $Product)) {
            $Warning = "The policy, $Policy, in the OmitPolicy parameter, is not encompassed by "
            $Warning += "the products specified in the ProductName parameter. Skipping."
            Write-Warning $Warning
            Continue
        }
        # Ensure the policy ID is properly capitalized (i.e., all caps except for the "v1" portion)
        $PolicyCapitalized = $Policy.Substring(0, $Policy.Length-2).ToUpper() + $Policy.SubString($Policy.Length-2)
        # Add the validated and capitalized policy to the list of omitted policies.
        $OmitPolicyValidated += $PolicyCapitalized
        $OmitEntries[$PolicyCapitalized] = @{
            "Rationale" = "";
            "Expiration" = "";
        }
    }

    # If there are any omitted policies, add them to the configuration under the appropriate namespace.
    if ($OmitEntries.Count -gt 0) {
        $config[$OmissionNamespace] = $OmitEntries
    }

    # If there are any omitted policies, provide a warning to the user.
    if ($OmitPolicy.Count -gt 0) {
        $Warning = "The following policies have been configured for omission: $($OmitPolicyValidated -Join ', '). "
        $Warning += "Note that as the New-SCuBAConfig function does not support providing the rationale for omission via "
        $Warning += "the commandline, you will need to open the resulting config file and manually enter the rationales."
        Write-Warning $Warning
    }

    # Define the namespace for annotated policies.
    $AnnotationNamespace = "AnnotatePolicy"

    # List to track which policies the user specified in $AnnotatePolicy are properly formatted
    $AnnotatePolicyValidated = @()

    # Build the annotated policies template; only add the section if at least one policy was provided.
    $AnnotateEntries = [ordered]@{}

    # Iterate through each policy specified in the AnnotatePolicy parameter.
    foreach ($Policy in $AnnotatePolicy) {
        # Validate the format of the policy ID before proceeding.
        if (-not ($Policy -match "^ms\.[a-z]+\.[0-9]+\.[0-9]+v[0-9]+$")) {
            $Warning = "The policy, $Policy, in the AnnotatePolicy parameter, is not a valid "
            $Warning += "policy ID. Expected format 'MS.[PRODUCT].[GROUP].[NUMBER]v[VERSION]', "
            $Warning += "e.g., 'MS.AAD.1.1v1'. Skipping."
            Write-Warning $Warning
            Continue
        }
        $Policy = Resolve-LegacyPolicyId -PolicyId $Policy -ParameterName 'AnnotatePolicy'
        if ($null -eq $Policy) { Continue }
        # Extract the product component from the policy ID and ensure it is among the selected products.
        $Product = ($Policy -Split "\.")[1]
        # Convert the product component to lowercase for comparison with the selected products list.
        if (-not ($SelectedProducts -Contains $Product)) {
            $Warning = "The policy, $Policy, in the AnnotatePolicy parameter, is not encompassed by "
            $Warning += "the products specified in the ProductName parameter. Skipping."
            Write-Warning $Warning
            Continue
        }
        # Ensure the policy ID is properly capitalized (i.e., all caps except for the "v1" portion)
        $PolicyCapitalized = $Policy.Substring(0, $Policy.Length-2).ToUpper() + $Policy.SubString($Policy.Length-2)
        # Add the validated and capitalized policy to the list of annotated entries.
        $AnnotatePolicyValidated += $PolicyCapitalized
        $AnnotateEntries[$PolicyCapitalized] = [ordered]@{
            "Comment" = "";
            "RemediationDate" = "";
            "IncorrectResult" = $false;
        }
    }

    # If there are any annotated entries, add them to the configuration under the appropriate namespace and provide a warning to the user.
    if ($AnnotateEntries.Count -gt 0) {
        $config[$AnnotationNamespace] = $AnnotateEntries
        $Warning = "The following policies have been configured for annotation: $($AnnotatePolicyValidated -Join ', '). "
        $Warning += "Note that as the New-SCuBAConfig function does not support providing the comment via the "
        $Warning += "commandline, you will need to open the resulting config file and manually enter the comments."
        Write-Warning $Warning
    }

    # Build the per-product exclusion sections directly from the configuration schema.
    if ($null -ne $Schema) {
        # Replace retired policy IDs in ExclusionPolicy with their replacements. Entries that are not
        # policy IDs are left alone so the existing unmatched-entry warning below still reports them.
        $RequestedExclusionPolicy = @()
        foreach ($RequestedPolicy in $ExclusionPolicy) {
            if ($RequestedPolicy -match "^ms\.[a-z]+\.[0-9]+\.[0-9]+v[0-9]+$") {
                $RequestedPolicy = Resolve-LegacyPolicyId -PolicyId $RequestedPolicy -ParameterName 'ExclusionPolicy'
                if ($null -eq $RequestedPolicy) { continue }
            }
            $RequestedExclusionPolicy += $RequestedPolicy
        }

        # A policy's exemptions can be read by dependent policies (for example MS.AAD.2.5v1 reads the
        # MS.AAD.2.1v2 exemptions), so the dependent templates are generated alongside the requested policy.
        $GeneratedExclusionPolicy = @($RequestedExclusionPolicy)
        $Relationships = $Schema.schemaMetadata.policyExclusionRelationships
        if ($RequestedExclusionPolicy.Count -gt 0 -and $null -ne $Relationships) {
            foreach ($ParentId in $Relationships.PSObject.Properties.Name) {
                if ($ParentId -eq '_comment' -or $RequestedExclusionPolicy -notcontains $ParentId) { continue }
                foreach ($DependentId in @($Relationships.$ParentId.dependents)) {
                    if ($GeneratedExclusionPolicy -notcontains $DependentId) {
                        $GeneratedExclusionPolicy += $DependentId
                    }
                }
            }
        }

        # policyExclusionMappings is the authoritative list of concrete policy IDs and the exclusion
        # type(s) each supports. Emit an empty template for every selected policy. When specific
        # ExclusionPolicy IDs are requested, only those (and their dependents) are generated.
        $MatchedExclusions = @()
        $PolicyExclusionMappings = $Schema.schemaMetadata.policyExclusionMappings
        # Iterate through each policy ID in the policy exclusion mappings to build the exclusion sections.
        foreach ($PolicyId in $PolicyExclusionMappings.PSObject.Properties.Name) {
            if ($PolicyId -eq '_comment') { continue }
            # Skip any policies that are not part of the requested exclusion policies, if any are specified.
            if ($ExclusionPolicy.Count -gt 0 -and ($GeneratedExclusionPolicy -notcontains $PolicyId)) { continue }

            # Extract the product short name from the policy ID and ensure it is among the selected products.
            $ProductShortName = ($PolicyId -split '\.')[1].ToLower()
            if ($SelectedProducts -notcontains $ProductShortName) { continue }

            # Determine the namespace for the product and skip if it is not found.
            $Namespace = $ShortNameToNamespace[$ProductShortName]
            if (-not $Namespace) { continue }

            # Initialize the policy template for the current policy ID.
            $PolicyTemplate = [ordered]@{}
            foreach ($ExclusionType in $PolicyExclusionMappings.$PolicyId) {
                # Retrieve the field node for the current exclusion type within the product's namespace.
                $FieldNode = $NamespaceExclusionFields[$Namespace].$ExclusionType
                if ($null -eq $FieldNode) { continue }
                # Generate the schema template for the current exclusion type within the policy.
                $PolicyTemplate[$ExclusionType] = New-SchemaTemplate -Node $FieldNode -Schema $Schema
            }

            # If the policy template contains any exclusion types, add it to the configuration under the appropriate namespace.
            if ($PolicyTemplate.Count -gt 0) {
                # Ensure the configuration has an entry for the current namespace.
                if (-not $config.Contains($Namespace)) {
                    $config[$Namespace] = [ordered]@{}
                }
                # Add the policy template to the configuration under the appropriate namespace.
                $config[$Namespace][$PolicyId] = $PolicyTemplate
                $MatchedExclusions += $PolicyId
            }
        }

        # Warn about any requested ExclusionPolicy entries that were not generated.
        if ($ExclusionPolicy.Count -gt 0) {
            # Identify any exclusion policies that were requested but not matched in the generated configuration.
            $UnmatchedExclusions = $RequestedExclusionPolicy | Where-Object { $MatchedExclusions -notcontains $_ }
            if ($UnmatchedExclusions) {
                $Warning = "The following ExclusionPolicy entries were not added because they do not "
                $Warning += "support an exclusion, are not encompassed by the selected ProductNames, or "
                $Warning += "are not valid policy IDs: $($UnmatchedExclusions -join ', ')."
                Write-Warning $Warning
            }
        }
    }
    else {
        $Warning = "Could not locate the ScubaGear configuration schema at '$SchemaPath'. "
        $Warning += "The generated configuration file will not include the product exclusion templates."
        Write-Warning $Warning
    }

    # Some platforms (e.g., headless Linux) return an empty Desktop path; fall back to the home directory.
    if ([string]::IsNullOrWhiteSpace($ConfigLocation)) {
        $ConfigLocation = $HOME
    }

    # Determine the output path for the generated configuration file.
    if (-not (Test-Path -LiteralPath $ConfigLocation)) {
        [System.IO.Directory]::CreateDirectory($ConfigLocation) | Out-Null
    }

    # Ensure the configuration directory exists before attempting to write the output file.
    $ConfigOutputPath = Join-Path -Path $ConfigLocation -ChildPath "SampleConfig.yaml"
    ConvertTo-Yaml $Config | Set-Content -LiteralPath $ConfigOutputPath
    Write-Information -MessageData "Configuration file created at: $ConfigOutputPath" -InformationAction Continue
}

function Test-ScubaGearVersion {
    <#
    .SYNOPSIS
        Checks ScubaGear and dependency status with detailed module information.

    .DESCRIPTION
        Compares the installed ScubaGear version with the latest available version from PSGallery or GitHub.
        Also checks dependency status and provides detailed information about modules with multiple versions.

    .PARAMETER CheckGitHub
        Also check GitHub releases for the latest version.

    .OUTPUTS
        PSCustomObject

    .EXAMPLE
        Test-ScubaGearVersion

    .EXAMPLE
        Test-ScubaGearVersion -CheckGitHub

    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [switch]$CheckGitHub
    )

    try {
        # This flag is used strictly by developers to speed up module import by skipping dependency checks.
        if (-not [string]::IsNullOrWhiteSpace($env:DEV_SKIP_DEPENDENCY_CHECK)) {
            Write-Warning "Skipping dependency checks due to DEV_SKIP_DEPENDENCY_CHECK environment variable."
            return
        }

        # This flag is for end users to bypass version checks during module import.
        if (-not [string]::IsNullOrWhiteSpace($env:SCUBAGEAR_SKIP_VERSION_CHECK)) {
            return
        }

        $modules = Get-Module ScubaGear -ListAvailable -ErrorAction SilentlyContinue
        $latest = Find-Module -Name ScubaGear -Repository PSGallery -ErrorAction SilentlyContinue

        # ScubaGear Status Object
        $scubaGearStatus = [PSCustomObject]@{
            PSTypeName = 'ScubaGear.VersionCheckResult'
            Component = "ScubaGear"
            CurrentVersion = $null
            LatestVersion = $null
            Status = "Unknown"
            MultipleVersionsInstalled = $false
            AdminRequired = $false
            Recommendations = @()
        }

        if (-not $latest) {
            $scubaGearStatus.Status = "Unable to check latest version"
            $scubaGearStatus.Recommendations += "Check internet connection and PSGallery access. "
        } else {
            $scubaGearStatus.LatestVersion = [version]$latest.Version
        }

        if (-not $modules) {
            $scubaGearStatus.Status = "Not Installed"
            $scubaGearStatus.Recommendations += "Run 'Install-Module ScubaGear' to install. "
        } else {
            # Handle multiple installations
            $moduleCount = $modules.Count
            $scubaGearStatus.MultipleVersionsInstalled = $moduleCount -gt 1
            $newestModule = $modules | Sort-Object Version -Descending | Select-Object -First 1
            $scubaGearStatus.CurrentVersion = [version]$newestModule.Version

            # Check if admin rights needed
            $programFilesModules = $modules | Where-Object { $_.ModuleBase -like "$env:ProgramFiles*" }
            $scubaGearStatus.AdminRequired = $programFilesModules -and -not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")

            if ($scubaGearStatus.CurrentVersion -lt $scubaGearStatus.LatestVersion) {
                $scubaGearStatus.Status = "Update Available"
                $scubaGearStatus.Recommendations += "Update available: $($scubaGearStatus.CurrentVersion) -> $($scubaGearStatus.LatestVersion), "
                $scubaGearStatus.Recommendations += "Run 'Update-ScubaGear' to update to latest version. "
            } elseif ($scubaGearStatus.CurrentVersion -eq $scubaGearStatus.LatestVersion -and -not $scubaGearStatus.MultipleVersionsInstalled) {
                $scubaGearStatus.Status = "Up to Date"
                $scubaGearStatus.Recommendations += "No action needed. "
            } else {
                $scubaGearStatus.Status = "Up to Date"
            }

            if ($scubaGearStatus.MultipleVersionsInstalled) {
                $scubaGearStatus.Status = "Needs attention"
                $scubaGearStatus.Recommendations += "$moduleCount versions installed. Run 'Update-ScubaGear' to clean up. "
            }

            if ($scubaGearStatus.AdminRequired) {
                $scubaGearStatus.Recommendations += "Some operations require administrator privileges. "
            }

            # Optional GitHub check
            if ($CheckGitHub) {
                try {
                    $gitHubRelease = (Invoke-RestMethod -Uri "https://api.github.com/repos/cisagov/ScubaGear/releases/latest" -ErrorAction Stop).tag_name.replace("v","")
                    $gitHubVersion = [version]$gitHubRelease
                    if ($gitHubVersion -gt $scubaGearStatus.LatestVersion) {
                        $scubaGearStatus.LatestVersion = $gitHubVersion
                        $scubaGearStatus.Status = "Newer Version Available on GitHub"
                        $scubaGearStatus.Recommendations += "Consider updating from GitHub for latest features. "
                    }
                }
                catch {
                    $scubaGearStatus.Recommendations += "Could not check GitHub releases. "
                }
            }
        }

        $scubaGearStatus.Recommendations = $scubaGearStatus.Recommendations -join "; "

        # Create a collection for results
        $results = @()

        # Add dependency status objects
        $dependencyStatus = Get-DependencyStatus
        # Create dependency component with enhanced properties (always include detailed information)
        $dependencyComponent = [PSCustomObject]@{
            PSTypeName = 'ScubaGear.VersionCheckResult'
            Component = "Dependencies"
            ModulesInstalled = "$($dependencyStatus.Installed)/$($dependencyStatus.TotalRequired)"
            Status = $dependencyStatus.Status
            MultipleVersionsInstalled = $dependencyStatus.MultipleVersions.Count -gt 0
            AdminRequired = $dependencyStatus.AdminRequired
            MissingModules = $dependencyStatus.Missing
            MultipleVersionModules = $dependencyStatus.MultipleVersions
            ModuleFileLocations = $dependencyStatus.ModuleFileLocations
            Recommendations = $dependencyStatus.Recommendations -join "; "
        }

        # Output structured results first
        $results += $scubaGearStatus
        $results += $dependencyComponent
        Write-Output $results

        # Lightweight OPA executable presence check (existence only, no network/hash download)
        # so OPA can be reported alongside the module dependencies.
        $opaStatus = Get-ScubaOpaDependencyStatus -SkipHashVerification
        $opaMissing = -not $opaStatus.Installed

        # Display formatted Details section if there are any issues (modules or OPA)
        if ($dependencyStatus.Missing.Count -gt 0 -or $dependencyStatus.ModuleFileLocations.Count -gt 0 -or $opaMissing) {
            # Separate modules into critical (version outside range) vs cleanup (all versions OK)
            $criticalModules = @()
            $cleanupModules = @()

            # Process missing modules (critical)
            if($dependencyStatus.Missing.count -gt 0){
                foreach ($missingModule in $dependencyStatus.Missing) {
                    $criticalModules += [PSCustomObject]@{
                        ModuleName = $missingModule
                        HighestVersion = $null
                        HighestStatus = "MISSING"
                        VersionCount = 0
                    }
                }
            }

            # Process installed modules with version issues or multiple versions
            foreach ($moduleInfo in $dependencyStatus.ModuleFileLocations) {
                # Check if highest version (what PowerShell will load) is acceptable
                if ($moduleInfo.HighestVersionStatus -ne "OK") {
                    # Highest version is out of range - CRITICAL
                    $criticalModules += [PSCustomObject]@{
                        ModuleName = $moduleInfo.ModuleName
                        HighestVersion = $moduleInfo.HighestVersion
                        HighestStatus = $moduleInfo.HighestVersionStatus
                        VersionCount = $moduleInfo.VersionCount
                    }
                }
                else {
                    # Highest version is OK but multiple versions exist - CLEANUP
                    $cleanupModules += [PSCustomObject]@{
                        ModuleName = $moduleInfo.ModuleName
                        HighestVersion = $moduleInfo.HighestVersion
                        VersionCount = $moduleInfo.VersionCount
                    }
                }
            }

            # Report OPA alongside the modules (listed last) when its executable is missing
            if ($opaMissing) {
                $criticalModules += [PSCustomObject]@{
                    ModuleName = "OPA"
                    HighestVersion = $null
                    HighestStatus = "MISSING"
                    VersionCount = 0
                }
            }

            # Details section
            Write-Information "Details:" -InformationAction Continue

            # Display critical issues first (missing modules/OPA or highest version out of range)
            foreach ($module in $criticalModules) {
                if ($module.HighestStatus -eq "MISSING") {
                    Write-Information "  CRITICAL: $($module.ModuleName) - not installed" -InformationAction Continue
                }
                else {
                    Write-Information "  CRITICAL: $($module.ModuleName) - will load $($module.HighestVersion) [$($module.HighestStatus)]" -InformationAction Continue
                }
            }

            # Display cleanup recommendations (highest version OK but multiple exist)
            foreach ($module in $cleanupModules) {
                Write-Information "  Cleanup Recommended: $($module.ModuleName) - will load $($module.HighestVersion) [OK] ($($module.VersionCount) versions installed)" -InformationAction Continue
            }

            Write-Information "" -InformationAction Continue

            # Provide action-specific advice. Missing-only situations -> Install-ScubaDependencies;
            # anything needing an update or cleanup -> Reset-ScubaGearDependencies (which also
            # installs anything missing, including OPA), so only one command is ever shown.
            $needInstall = ($dependencyStatus.Missing.Count -gt 0) -or $opaMissing
            $needReset = (@($criticalModules | Where-Object { $_.HighestStatus -ne 'MISSING' }).Count -gt 0) -or ($cleanupModules.Count -gt 0)
            foreach ($line in (Get-ScubaDependencyActionAdvice -NeedsInstall:$needInstall -NeedsReset:$needReset)) {
                Write-Information $line -InformationAction Continue
            }
            Write-Information "" -InformationAction Continue
        }
    }
    catch {
        throw "Error checking ScubaGear version: $($_.Exception.Message)"
    }
}

function Get-DependencyStatus {
    <#
    .SYNOPSIS
        Helper function to check dependency status with clean output.

    .DESCRIPTION
        Checks ScubaGear dependencies and returns status in clean, minimal format.
        Validates installed versions against min/max version requirements.

    .OUTPUTS
        PSCustomObject

    .NOTES
        Internal function used by Test-ScubaGearVersion

    #>
    [CmdletBinding()]
    param()

    # Load the centralized dependency status for every required module. This uses the
    # common helpers so RequiredVersions.ps1 remains the single source of truth and the
    # per-module version analysis is not duplicated here. OPA and ScubaGear itself are reported
    # separately by Test-ScubaGearVersion, so exclude them here and suppress the interactive advice.
    $statuses = Get-ScubaGearDependencyStatus -ExcludeOpa -ExcludeScubaGear -Quiet

    $dependencyStatus = [PSCustomObject]@{
        TotalRequired = $statuses.Count
        Installed = 0
        Missing = @()
        MultipleVersions = @()
        VersionMismatches = @()
        ModuleFileLocations = @()
        AdminRequired = $false
        Status = "Unknown"
        Recommendations = @()
    }

    $isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")

    foreach ($moduleStatus in $statuses) {
        $moduleName = $moduleStatus.ModuleName
        $minVersion = [version]$moduleStatus.MinimumVersion
        $maxVersion = [version]$moduleStatus.MaximumVersion

        if (-not $moduleStatus.Installed) {
            $dependencyStatus.Missing += $moduleName
            continue
        }

        $dependencyStatus.Installed++
        $modules = $moduleStatus.Modules

        # Check for version mismatches
        $versionIssues = @()

        foreach ($module in $modules) {
            $installedVersion = [version]$module.Version

            if ($installedVersion -lt $minVersion) {
                $versionIssues += [PSCustomObject]@{
                    ModuleName = $moduleName
                    InstalledVersion = $installedVersion.ToString()
                    MinVersion = $minVersion.ToString()
                    MaxVersion = $maxVersion.ToString()
                    Issue = "Below Minimum"
                    Location = $module.ModuleBase
                }
            }
            elseif ($installedVersion -gt $maxVersion) {
                $versionIssues += [PSCustomObject]@{
                    ModuleName = $moduleName
                    InstalledVersion = $installedVersion.ToString()
                    MinVersion = $minVersion.ToString()
                    MaxVersion = $maxVersion.ToString()
                    Issue = "Above Maximum"
                    Location = $module.ModuleBase
                }
            }
        }

        # Always record version issues (PowerShell loads highest version by default)
        if ($versionIssues.Count -gt 0) {
            $dependencyStatus.VersionMismatches += $versionIssues
        }

        # Determine highest version and its status (what PowerShell will actually load)
        $highestVersion = [version]$moduleStatus.HighestVersion

        # Map the helper's status token to the detailed status string
        $highestStatus = "OK"
        if ($moduleStatus.HighestVersionStatus -eq "BELOW MIN") {
            $highestStatus = "BELOW MIN: $($minVersion)"
        }
        elseif ($moduleStatus.HighestVersionStatus -eq "ABOVE MAX") {
            $highestStatus = "ABOVE MAX: $($maxVersion)"
        }

        # Check for multiple versions or version issues
        if ($moduleStatus.VersionCount -gt 1 -or $versionIssues.Count -gt 0) {
            # Only add to MultipleVersions if there are actually multiple versions
            if ($moduleStatus.VersionCount -gt 1) {
                $dependencyStatus.MultipleVersions += $moduleName
            }

            # Create file location information with highest version tracking
            $locationInfo = [PSCustomObject]@{
                ModuleName = $moduleName
                VersionCount = $moduleStatus.VersionCount
                MinVersion = $minVersion.ToString()
                MaxVersion = $maxVersion.ToString()
                HighestVersion = $highestVersion.ToString()
                HighestVersionStatus = $highestStatus
                Locations = @()
            }

            # Sort modules by Version property to ensure correct min/max
            $sortedModules = $modules | Sort-Object -Property Version

            foreach ($module in $sortedModules) {
                $installedVersion = [version]$module.Version

                # Determine installation scope based on path
                $installScope = "Unknown"
                if ($module.ModuleBase -like "$env:ProgramFiles*") {
                    $installScope = "AllUsers"
                } elseif ($module.ModuleBase -like "$env:USERPROFILE*" -or $module.ModuleBase -like "$env:LOCALAPPDATA*") {
                    $installScope = "CurrentUser"
                } elseif ($module.ModuleBase -like "$($env:SystemRoot)*") {
                    $installScope = "System"
                }

                # Add version validation indicator
                $versionStatus = ""
                if ($installedVersion -lt $minVersion) {
                    $versionStatus = " [BELOW MIN: $($minVersion)]"
                } elseif ($installedVersion -gt $maxVersion) {
                    $versionStatus = " [ABOVE MAX: $($maxVersion)]"
                } else {
                    $versionStatus = " [OK]"
                }

                $locationInfo.Locations += "$($module.Version.ToString())$versionStatus ($installScope): $($module.ModuleBase)"
            }

            $dependencyStatus.ModuleFileLocations += $locationInfo
        }

        # Check if admin rights needed for cleanup
        if ($moduleStatus.InProgramFiles -and -not $isAdmin) {
            $dependencyStatus.AdminRequired = $true
        }
    }

    # Determine overall status based on what PowerShell will actually load
    if ($dependencyStatus.Missing.Count -gt 0) {
        $dependencyStatus.Status = "Critical"
    }
    else {
        # Check if any module's highest version (what will be loaded) is out of range
        $criticalModules = $dependencyStatus.ModuleFileLocations | Where-Object { $_.HighestVersionStatus -ne "OK" }

        if ($criticalModules) {
            $dependencyStatus.Status = "Critical"
        }
        elseif ($dependencyStatus.MultipleVersions.Count -gt 0) {
            $dependencyStatus.Status = "Needs Cleanup"
        }
        else {
            $dependencyStatus.Status = "OK"
        }
    }

    # Generate recommendations based on severity
    $recommendations = @()
    $criticalRecommendations = @()
    $cleanupRecommendations = @()

    # Check for missing modules (critical)
    if ($dependencyStatus.Missing.Count -gt 0) {
        $missingCount = $dependencyStatus.Missing.Count
        $dependencyText = if ($missingCount -eq 1) { "dependency" } else { "dependencies" }
        $criticalRecommendations += "Missing $missingCount $dependencyText. Run 'Install-ScubaDependencies' to install."
    }

    # Check for modules where highest version is out of range (critical)
    foreach ($moduleInfo in $dependencyStatus.ModuleFileLocations) {
        if ($moduleInfo.HighestVersionStatus -ne "OK") {
            $statusMsg = if ($moduleInfo.HighestVersionStatus -like "ABOVE MAX*") {
                "above maximum ($($moduleInfo.MaxVersion))"
            } else {
                "below minimum ($($moduleInfo.MinVersion))"
            }
            $criticalRecommendations += "$($moduleInfo.ModuleName) will load version $($moduleInfo.HighestVersion) which is $statusMsg - this may cause failures. Run 'Reset-ScubaGearDependencies' to fix."
        }
        elseif ($moduleInfo.VersionCount -gt 1) {
            # Multiple versions but highest is OK (cleanup only)
            $cleanupRecommendations += "$($moduleInfo.ModuleName) has $($moduleInfo.VersionCount) versions installed but will load $($moduleInfo.HighestVersion) which is acceptable - cleanup recommended for best practice."
        }
    }

    # Combine recommendations (critical first, then cleanup)
    if ($criticalRecommendations.Count -gt 0) {
        $recommendations += $criticalRecommendations
    }
    if ($cleanupRecommendations.Count -gt 0) {
        if ($criticalRecommendations.Count -eq 0) {
            # Only cleanup issues - summarize
            $multipleCount = ($dependencyStatus.ModuleFileLocations | Where-Object { $_.VersionCount -gt 1 }).Count
            $moduleText = if ($multipleCount -eq 1) { "module has" } else { "modules have" }
            $recommendations += "$multipleCount $moduleText multiple versions installed. Run 'Reset-ScubaGearDependencies' to clean up."
        } else {
            # Both critical and cleanup - add note about cleanup
            $recommendations += "Also cleanup recommended for modules with multiple versions."
        }
    }

    # Default message if everything is OK
    if ($recommendations.Count -eq 0) {
        $recommendations += "No action needed."
    }

    # Add admin privilege notice if needed
    if ($dependencyStatus.AdminRequired -and $dependencyStatus.Status -ne "OK") {
        $recommendations += "Administrator privileges required for some operations."
    }

    $dependencyStatus.Recommendations = $recommendations

    return $dependencyStatus
}

function Update-ScubaGear {
    <#
    .SYNOPSIS
        Updates ScubaGear to the latest version.

    .DESCRIPTION
        Removes old versions and installs the latest ScubaGear from PSGallery or GitHub.
        Supports both PSGallery and GitHub installation methods.

    .PARAMETER Source
        Specifies whether to update from PSGallery or GitHub. Default is PSGallery.

    .PARAMETER Scope
        Specifies the installation scope. Default is CurrentUser.

    .EXAMPLE
        Update-ScubaGear

    .EXAMPLE
        Update-ScubaGear -Source GitHub

    .EXAMPLE
        Update-ScubaGear -Scope AllUsers

    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [ValidateSet("PSGallery", "GitHub")]
        [string]$Source = "PSGallery",

        [Parameter(Mandatory = $false)]
        [ValidateSet('CurrentUser','AllUsers')]
        [string]$Scope = 'CurrentUser'
    )

    Write-Output "Updating ScubaGear from $Source..."

    try {
        if ($Source -eq "PSGallery") {
            Update-ScubaGearFromPSGallery -Scope $Scope
        } else {
            Update-ScubaGearFromGitHub -Scope $Scope
        }
    }
    catch {
        Write-Error "Failed to update ScubaGear: $($_.Exception.Message)"
    }
}


function Reset-ScubaGearDependencies {
    <#
    .SYNOPSIS
        Manages ScubaGear dependencies based on version requirements defined in the RequiredVersions.ps1 file
        and verifies the OPA (Open Policy Agent) executable is installed and up to date.

    .DESCRIPTION
        Checks each dependency against RequiredVersions.ps1 and only removes/updates when necessary:
        - Installs missing modules
        - Updates modules when a newer version is available within the acceptable range
        - Updates outdated modules (outside acceptable range)
        - Cleans up multiple versions (keeps best version in range)
        - Preserves modules that are already at the newest acceptable version (unless -Force is specified)
        Also checks the OPA executable against the version configured in ScubaConfigDefaults.json:
        - Installs OPA if the executable is missing
        - Updates OPA if the executable hash does not match the expected version
        Returns a comprehensive analysis and execution result.

    .PARAMETER Scope
        Specifies the installation scope for dependencies. Default is CurrentUser.

    .PARAMETER Force
        Reinstall every dependency at the highest version in its acceptable range, even when an
        acceptable version is already installed, then remove any version left behind. Matches the
        -Force switch on Install-ScubaDependencies and is useful for repairing a corrupted or
        partially removed module. Note that this does not suppress the confirmation prompt; use
        -Confirm:$false for that.

    .PARAMETER SkipUpdate
        Do not query PSGallery for newer versions. Only the versions already installed are
        considered, so the cmdlet cleans up and repairs without needing network access.

    .EXAMPLE
        Reset-ScubaGearDependencies

    .EXAMPLE
        Reset-ScubaGearDependencies -Scope AllUsers

    .EXAMPLE
        Reset-ScubaGearDependencies -Force
        Reinstalls every dependency at the top of its acceptable range.

    .EXAMPLE
        Reset-ScubaGearDependencies -SkipUpdate
        Cleans up duplicate/out-of-range versions without querying PSGallery.

    .EXAMPLE
        Reset-ScubaGearDependencies -WhatIf

    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory = $false)]
        [ValidateSet('CurrentUser','AllUsers')]
        [string]$Scope = 'CurrentUser',

        [Parameter(Mandatory = $false)]
        [switch]$Force,

        [Parameter(Mandatory = $false)]
        [switch]$SkipUpdate
    )

    $result = [PSCustomObject]@{
        PSTypeName = 'ScubaGear.DependencyResetResult'
        Status = "Success"
        Timestamp = Get-Date
        WhatIfMode = $WhatIfPreference
        Scope = $Scope
        AdminRequired = $false
        AdminAvailable = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")

        # Module status by action needed
        ModulesUpToDate = @()
        ModulesToInstall = @()
        ModulesToReinstall = @()
        ModulesToUpdate = @()
        ModulesToCleanup = @()

        # OPA executable status
        OpaUpToDate = $null
        OpaToInstall = $null
        OpaToUpdate = $null

        # Execution tracking
        ActionsPerformed = @()
        Errors = @()
        Warnings = @()

        # Summary counts
        TotalModules = 0
        ActionsNeeded = 0
        ActionsCompleted = 0
        ActionsFailed = 0
    }

    try {
        Write-Information -MessageData "Analyzing ScubaGear dependencies..." -InformationAction Continue

        # Load the centralized dependency status for every required module. RequiredVersions.ps1
        # remains the single source of truth and the per-module analysis is not duplicated here.
        # OPA is analyzed separately below, so exclude it and suppress the interactive advice.
        # ScubaGear itself is excluded because this cmdlet must never uninstall the module it is
        # running from - use Update-ScubaGear for that.
        $moduleStatuses = Get-ScubaGearDependencyStatus -ExcludeOpa -ExcludeScubaGear -Quiet

        $result.TotalModules = $moduleStatuses.Count

        # Analyze each module
        foreach ($moduleStatus in $moduleStatuses) {
            $moduleName = $moduleStatus.ModuleName
            $minVersion = $moduleStatus.MinimumVersion
            $maxVersion = $moduleStatus.MaximumVersion

            Write-Information -MessageData "Checking $moduleName..." -InformationAction Continue

            if (-not $moduleStatus.Installed) {
                # Module not installed
                $result.ModulesToInstall += [PSCustomObject]@{
                    Name = $moduleName
                    RequiredRange = "$minVersion - $maxVersion"
                    MinimumVersion = $minVersion
                    MaximumVersion = $maxVersion
                    CurrentVersions = @()
                    LatestAvailableVersion = $null
                    Action = "Install latest in range"
                }
            }
            else {
                # Analyze installed versions using the common helper's results
                $moduleInfo = [PSCustomObject]@{
                    Name = $moduleName
                    RequiredRange = "$minVersion - $maxVersion"
                    MinimumVersion = $minVersion
                    MaximumVersion = $maxVersion
                    CurrentVersions = $moduleStatus.InstalledVersions
                    InProgramFiles = $moduleStatus.InProgramFiles
                    LatestAvailableVersion = $null
                    Action = $null
                    VersionToKeep = $null
                    VersionsToRemove = @()
                    RemoveBeforeInstall = $false
                }

                # The installed-version analysis alone cannot tell whether a newer release exists
                # within the range, so ask the gallery. Without this the cmdlet would only ever
                # keep the best *installed* version and users would need a second command to update.
                $latestAcceptable = $null
                if (-not $SkipUpdate) {
                    try {
                        $latestAcceptable = Get-ScubaLatestAcceptableModuleVersion -ModuleName $moduleName -MinimumVersion $minVersion -MaximumVersion $maxVersion
                    }
                    catch {
                        $result.Warnings += "Could not determine the latest acceptable version for ${moduleName}: $($_.Exception.Message)"
                    }
                }
                $updateAvailable = ($null -ne $latestAcceptable) -and
                                   ($null -ne $moduleStatus.BestVersionToKeep) -and
                                   ([version]$moduleStatus.BestVersionToKeep -lt $latestAcceptable)
                $moduleInfo.LatestAvailableVersion = $latestAcceptable

                if ($moduleStatus.Action -eq 'Update') {
                    # Nothing acceptable is installed, so the unusable versions go first.
                    $moduleInfo.Action = "Update to acceptable version"
                    $moduleInfo.VersionsToRemove = $moduleStatus.VersionsToRemove
                    $moduleInfo.RemoveBeforeInstall = $true
                    $result.ModulesToUpdate += $moduleInfo
                }
                elseif ($updateAvailable) {
                    # A usable version is installed, so install the newer one first and only then
                    # remove what it replaces.
                    $moduleInfo.Action = "Update to v$latestAcceptable"
                    $moduleInfo.VersionToKeep = $latestAcceptable
                    $result.ModulesToUpdate += $moduleInfo
                }
                elseif ($Force) {
                    $moduleInfo.Action = "Reinstall highest version in range"
                    $result.ModulesToReinstall += $moduleInfo
                }
                elseif ($moduleStatus.Action -eq 'Cleanup') {
                    $moduleInfo.Action = "Keep v$($moduleStatus.BestVersionToKeep), remove others"
                    $moduleInfo.VersionToKeep = $moduleStatus.BestVersionToKeep
                    $moduleInfo.VersionsToRemove = $moduleStatus.VersionsToRemove
                    $result.ModulesToCleanup += $moduleInfo
                }
                else {
                    $moduleInfo.Action = "Already optimal"
                    $result.ModulesUpToDate += $moduleInfo
                }

                # Check admin requirements
                if ($moduleInfo.InProgramFiles -and ($moduleInfo.PSObject.Properties['VersionsToRemove'] -and $moduleInfo.VersionsToRemove.Count -gt 0)) {
                    $result.AdminRequired = $true
                }
            }
        }

        # Analyze OPA executable using the shared status helper.
        Write-Information -MessageData "Checking OPA..." -InformationAction Continue
        $opaStatus         = Get-ScubaOpaDependencyStatus
        $OperatingSystem   = $opaStatus.OperatingSystem
        $OpaExpectedVersion = $opaStatus.MinimumVersion

        $opaInfo = [PSCustomObject]@{
            Name            = "OPA"
            ExpectedVersion = $OpaExpectedVersion
            ExecutableName  = $opaStatus.ExecutableName
            InstallPath     = $opaStatus.InstallPath
            Action          = $null
        }

        if ($opaStatus.Action -eq 'Install') {
            $opaInfo.Action      = "Install OPA v$OpaExpectedVersion"
            $result.OpaToInstall = $opaInfo
        }
        elseif ($opaStatus.Action -eq 'Update') {
            $opaInfo.Action     = "Update to v$OpaExpectedVersion (hash mismatch)"
            $result.OpaToUpdate = $opaInfo
        }
        else {
            if ($opaStatus.HashVerificationError) {
                $result.Warnings += "Could not verify OPA hash: $($opaStatus.HashVerificationError)"
            }
            $opaInfo.Action     = if ($opaStatus.HighestVersionStatus -eq 'OK') { "Already up to date" } else { "Present (hash unverifiable)" }
            $result.OpaUpToDate = $opaInfo
        }

        # Analyze MSAL assemblies (downloaded into ~/.scubagear/MSAL like OPA).
        try {
            $msalStatus = Get-ScubaMsalDependencyStatus
            if ($msalStatus.Action -ne 'None') {
                $result.Warnings += "MSAL $($msalStatus.MinimumVersion) is $($msalStatus.HighestVersionStatus) at $($msalStatus.InstallPath). Run 'Install-MsalForScuBA' (or 'Install-ScubaDependencies')."
            }
        }
        catch {
            $result.Warnings += "Could not determine MSAL dependency status: $($_.Exception.Message)"
        }

        # Calculate totals
        $opaActionNeeded  = ($null -ne $result.OpaToInstall) -or ($null -ne $result.OpaToUpdate)
        $result.ActionsNeeded = $result.ModulesToInstall.Count + $result.ModulesToReinstall.Count + $result.ModulesToUpdate.Count + $result.ModulesToCleanup.Count + [int]$opaActionNeeded

        # Admin check
        if ($result.AdminRequired -and -not $result.AdminAvailable) {
            $result.Warnings += "Administrator privileges required for some operations"
        }

        # Show the plan before any ShouldProcess prompt so the user can see why each action was
        # chosen (what is installed vs. what the range allows vs. what the gallery offers).
        $planRows = foreach ($module in @($result.ModulesToInstall) + @($result.ModulesToUpdate) + @($result.ModulesToReinstall) + @($result.ModulesToCleanup) + @($result.ModulesUpToDate)) {
            [PSCustomObject]@{
                Dependency = $module.Name
                Installed  = if ($module.CurrentVersions) { (@($module.CurrentVersions) | Sort-Object) -join ', ' } else { '(none)' }
                Required   = $module.RequiredRange
                Available  = if ($module.LatestAvailableVersion) { $module.LatestAvailableVersion } elseif ($SkipUpdate) { '(not checked)' } else { '(unknown)' }
                Action     = $module.Action
            }
        }

        $opaPlan = @($result.OpaToInstall, $result.OpaToUpdate, $result.OpaUpToDate) | Where-Object { $null -ne $_ }
        $planRows = @($planRows) + @($opaPlan | ForEach-Object {
            [PSCustomObject]@{
                Dependency = $_.Name
                Installed  = if ($opaStatus.Installed) { "$($opaStatus.HighestVersion)" } else { '(none)' }
                Required   = "$($_.ExpectedVersion)"
                Available  = "$($_.ExpectedVersion)"
                Action     = $_.Action
            }
        })

        Write-Information -MessageData (($planRows | Format-Table -AutoSize -Wrap | Out-String).Trim()) -InformationAction Continue
        Write-Information -MessageData "" -InformationAction Continue

        foreach ($warning in $result.Warnings) {
            Write-Warning $warning
        }

        # Early return for WhatIf or no actions needed
        if ($WhatIfPreference) {
            $result.Status = "WhatIf - No changes made"
            return $result
        }

        if ($result.ActionsNeeded -eq 0) {
            $result.Status = "All dependencies optimal"
            return $result
        }

        # Execute changes
        Write-Information -MessageData "Executing dependency management..." -InformationAction Continue

        # Install missing modules
        foreach ($module in $result.ModulesToInstall) {
            if ($PSCmdlet.ShouldProcess($module.Name, "Install module")) {
                try {
                    $null = Install-ScubaModule -ModuleName $module.Name -MinimumVersion $module.MinimumVersion -MaximumVersion $module.MaximumVersion -Scope $Scope
                    $result.ActionsPerformed += "[OK] Installed $($module.Name)"
                    $result.ActionsCompleted++
                }
                catch {
                    $errors = "[FAIL] Failed to install $($module.Name): $($_.Exception.Message)"
                    $result.Errors += $errors
                    $result.ActionsFailed++
                }
            }
        }

        # Reinstall modules that are already acceptable (-Force only)
        foreach ($module in $result.ModulesToReinstall) {
            if ($PSCmdlet.ShouldProcess($module.Name, "Reinstall module")) {
                try {
                    $null = Install-ScubaModule -ModuleName $module.Name -MinimumVersion $module.MinimumVersion -MaximumVersion $module.MaximumVersion -Scope $Scope

                    # The reinstall can pull a newer in-range version, leaving the previous one
                    # behind, so re-evaluate and drop anything that is no longer the best version.
                    $postStatus = Get-ScubaModuleDependencyStatus -ModuleName $module.Name -MinimumVersion $module.MinimumVersion -MaximumVersion $module.MaximumVersion
                    $cleanedVersions = @()
                    foreach ($version in $postStatus.VersionsToRemove) {
                        $removal = Remove-ScubaModuleVersion -ModuleName $module.Name -Version $version
                        if ($removal.Removed) { $cleanedVersions += "v$version" }
                        if ($removal.Warning) { $result.Warnings += $removal.Warning }
                    }

                    $reinstallMessage = "[OK] Reinstalled $($module.Name) v$($postStatus.BestVersionToKeep)"
                    if ($cleanedVersions.Count -gt 0) {
                        $reinstallMessage += ", removed $($cleanedVersions -join ', ')"
                    }
                    $result.ActionsPerformed += $reinstallMessage
                    $result.ActionsCompleted++
                }
                catch {
                    $result.Errors += "[FAIL] Failed to reinstall $($module.Name): $($_.Exception.Message)"
                    $result.ActionsFailed++
                }
            }
        }

        # Update modules
        foreach ($module in $result.ModulesToUpdate) {
            if ($PSCmdlet.ShouldProcess($module.Name, "Update module")) {
                try {
                    # Only clear the way first when nothing usable is installed; otherwise the
                    # existing version stays put until its replacement is on disk.
                    if ($module.RemoveBeforeInstall) {
                        foreach ($version in $module.VersionsToRemove) {
                            $removal = Remove-ScubaModuleVersion -ModuleName $module.Name -Version $version
                            if ($removal.Warning) { $result.Warnings += $removal.Warning }
                        }
                    }

                    $null = Install-ScubaModule -ModuleName $module.Name -MinimumVersion $module.MinimumVersion -MaximumVersion $module.MaximumVersion -Scope $Scope

                    $postStatus = Get-ScubaModuleDependencyStatus -ModuleName $module.Name -MinimumVersion $module.MinimumVersion -MaximumVersion $module.MaximumVersion
                    $cleanedVersions = @()
                    foreach ($version in $postStatus.VersionsToRemove) {
                        $removal = Remove-ScubaModuleVersion -ModuleName $module.Name -Version $version
                        if ($removal.Removed) { $cleanedVersions += "v$version" }
                        if ($removal.Warning) { $result.Warnings += $removal.Warning }
                    }

                    $updateMessage = "[OK] Updated $($module.Name) to v$($postStatus.BestVersionToKeep)"
                    if ($cleanedVersions.Count -gt 0) {
                        $updateMessage += ", removed $($cleanedVersions -join ', ')"
                    }
                    $result.ActionsPerformed += $updateMessage
                    $result.ActionsCompleted++
                }
                catch {
                    $errors = "[FAIL] Failed to update $($module.Name): $($_.Exception.Message)"
                    $result.Errors += $errors
                    $result.ActionsFailed++
                }
            }
        }

        # Cleanup modules
        foreach ($module in $result.ModulesToCleanup) {
            if ($PSCmdlet.ShouldProcess($module.Name, "Clean up module versions")) {
                $cleanedVersions = @()
                $failedVersions = @()

                foreach ($version in $module.VersionsToRemove) {
                    $removal = Remove-ScubaModuleVersion -ModuleName $module.Name -Version $version
                    if ($removal.Warning) { $result.Warnings += $removal.Warning }
                    if ($removal.Removed) {
                        $cleanedVersions += "v$version"
                    }
                    else {
                        $failedVersions += "v$version"
                    }
                }

                # Determine success/failure status
                if ($cleanedVersions.Count -gt 0 -and $failedVersions.Count -eq 0) {
                    $result.ActionsPerformed += "[OK] Cleaned $($module.Name): removed $($cleanedVersions -join ', ')"
                    $result.ActionsCompleted++
                }
                elseif ($cleanedVersions.Count -gt 0 -and $failedVersions.Count -gt 0) {
                    $result.ActionsPerformed += "[PARTIAL] $($module.Name): removed $($cleanedVersions -join ', '), failed to remove $($failedVersions -join ', ')"
                    $result.ActionsFailed++
                }
                else {
                    $result.Errors += "[FAIL] Failed to clean $($module.Name): could not remove any versions"
                    $result.ActionsFailed++
                }
            }
        }

        # Install or update OPA executable
        if ($null -ne $result.OpaToInstall -or $null -ne $result.OpaToUpdate) {
            $opaActionLabel = if ($null -ne $result.OpaToInstall) { "Install" } else { "Update" }
            if ($PSCmdlet.ShouldProcess("OPA v$OpaExpectedVersion", "$opaActionLabel OPA executable")) {
                try {
                    Install-OPAforSCuBA -ExpectedVersion $OpaExpectedVersion -OperatingSystem $OperatingSystem
                    $result.ActionsPerformed += "[OK] $opaActionLabel OPA to v$OpaExpectedVersion"
                    $result.ActionsCompleted++
                }
                catch {
                    $result.Errors += "[FAIL] Failed to $opaActionLabel OPA: $($_.Exception.Message)"
                    $result.ActionsFailed++
                }
            }
        }

        # Final status
        if ($result.ActionsFailed -eq 0) {
            $result.Status = "All operations completed successfully"
        } elseif ($result.ActionsCompleted -gt 0) {
            $result.Status = "Partially completed - some operations failed"
        } else {
            $result.Status = "Failed - no operations completed"
        }

    }
    catch {
        $result.Status = "Error"
        $result.Errors += $_.Exception.Message
    }

    return $result
}

function Update-ScubaGearFromPSGallery {
    <#
    .SYNOPSIS
        Updates ScubaGear to the latest version from PSGallery.

    .DESCRIPTION
        Internal helper function that removes existing ScubaGear installations and installs the latest version from PSGallery.
        Handles version cleanup and admin privilege checks.

    .PARAMETER Scope
        Specifies the installation scope for the module. Valid values are 'CurrentUser' and 'AllUsers'.

    .NOTES
        This is an internal function called by Update-ScubaGear.
    #>
    [CmdletBinding()]
    param(
        [string]$Scope
    )

    $modules = Get-Module ScubaGear -ListAvailable -ErrorAction SilentlyContinue
    $latest = Find-Module -Name ScubaGear -Repository PSGallery -ErrorAction Stop

    if (-not $modules) {
        Write-Information -MessageData "Installing ScubaGear from PSGallery..." -InformationAction Continue
        Install-Module -Name ScubaGear -Repository PSGallery -Force -Scope $Scope
        $installedModule = Get-InstalledModule -Name ScubaGear
        Write-Information -MessageData "ScubaGear $($installedModule.Version) installed successfully." -InformationAction Continue
        return
    }

    # Check admin requirements
    $programFilesModules = $modules | Where-Object { $_.ModuleBase -like "$env:ProgramFiles*" }
    $adminNeeded = $programFilesModules -and -not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")

    if ($adminNeeded) {
        throw "Administrator privileges required to update modules in Program Files. Please run as Administrator."
    }

    $null = $modules | Sort-Object Version -Descending | Select-Object -First 1
    $latestInstalledModule = $modules | Where-Object { $_.Version -eq $latest.Version } | Select-Object -First 1

    if ($latestInstalledModule) {
        Write-Information -MessageData "ScubaGear is already up to date (Version: $($latest.Version))" -InformationAction Continue

        # Clean up old versions if multiple exist
        $outdatedModules = $modules | Where-Object { $_.Version -lt $latest.Version }
        if ($outdatedModules) {
            Write-Information -MessageData "Removing outdated versions..." -InformationAction Continue
            foreach ($module in $outdatedModules) {
                Try{
                    # Use Uninstall-Module for PowerShellGet-installed modules
                    $installedModule = Get-InstalledModule -Name $module.Name -RequiredVersion $module.Version -ErrorAction SilentlyContinue
                    if ($installedModule) {
                        Uninstall-Module -Name $module.Name -RequiredVersion $module.Version -Force -ErrorAction Stop
                        Write-Information -MessageData "Removed ScubaGear v$($module.Version)" -InformationAction Continue
                    }
                    else {
                        # Fallback to manual removal for non-PSGallery installs
                        Remove-Item $module.ModuleBase -Recurse -Force -ErrorAction Stop
                        Write-Information -MessageData "Removed ScubaGear v$($module.Version) from $($module.ModuleBase)" -InformationAction Continue
                    }
                }Catch{
                    Write-Warning "Failed to remove outdated version: $($module.Version). Error: $($_.Exception.Message)"
                }
            }
        }
        return
    }

    Write-Information -MessageData "Removing all existing ScubaGear versions..." -InformationAction Continue
    Get-InstalledModule -Name ScubaGear -AllVersions -ErrorAction SilentlyContinue | Uninstall-Module -Force

    Write-Information -MessageData "Installing latest ScubaGear from PSGallery..." -InformationAction Continue
    Install-Module -Name ScubaGear -Repository PSGallery -Force -Scope $Scope
    Write-Information -MessageData "ScubaGear updated to version $($latest.Version)" -InformationAction Continue
}

function Update-ScubaGearFromGitHub {
    <#
    .SYNOPSIS
        Updates ScubaGear to the latest version from GitHub releases.

    .DESCRIPTION
        Internal helper function that downloads and installs the latest ScubaGear release
        directly from GitHub. Removes existing installations and performs manual installation
        from the GitHub release archive.

    .PARAMETER Scope
        Specifies the installation scope for the module. Valid values are 'CurrentUser' and 'AllUsers'.
        Default is 'CurrentUser'.

    .NOTES
        This is an internal function called by Update-ScubaGear.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [ValidateSet('CurrentUser','AllUsers')]
        [string]$Scope = 'CurrentUser'
    )

    try {
        # Get latest ScubaGear version from GitHub
        $latestRelease = (Invoke-RestMethod -Uri "https://api.github.com/repos/cisagov/ScubaGear/releases/latest").tag_name.replace("v","")

        # Check admin requirements for AllUsers scope
        $isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")
        if ($Scope -eq 'AllUsers' -and -not $isAdmin) {
            throw "Administrator privileges required for AllUsers scope installation."
        }

        # Check for existing modules (both PowerShellGet and manual installations)
        $installedModules = Get-Module ScubaGear -ListAvailable -ErrorAction SilentlyContinue

        # Check if existing Program Files modules require admin rights
        if ($installedModules) {
            $programFilesModules = $installedModules | Where-Object { $_.ModuleBase -like "$env:ProgramFiles*" }
            if ($programFilesModules -and -not $isAdmin) {
                throw "Administrator privileges required to remove modules from Program Files."
            }
        }

        # Check if latest version is already installed
        if ($installedModules) {
            $newestModule = $installedModules | Sort-Object Version -Descending | Select-Object -First 1
            if ($newestModule.Version -eq $latestRelease) {
                Write-Output "ScubaGear is already up to date (Version: $($newestModule.Version))"
                return
            }
            else {
                Write-Output "Removing all existing ScubaGear versions..."
                # Remove all versions (both PowerShellGet and manual)
                foreach ($module in $installedModules) {
                    try {
                        # Check if this module version was installed via PowerShellGet
                        $psGetModule = Get-InstalledModule -Name ScubaGear -RequiredVersion $module.Version -ErrorAction SilentlyContinue
                        if ($psGetModule) {
                            Uninstall-Module -Name ScubaGear -RequiredVersion $module.Version -Force
                        } else {
                            Remove-Item $module.ModuleBase -Recurse -Force
                        }
                    } catch {
                        Write-Warning "Could not remove module at $($module.ModuleBase): $($_.Exception.Message)"
                    }
                }
            }
        }

        # Download and install the latest release
        Write-Output "Downloading ScubaGear $latestRelease from GitHub..."
        $downloadUrl = "https://github.com/cisagov/ScubaGear/releases/download/v$latestRelease/ScubaGear-$latestRelease.zip"
        $tempZip = "$env:TEMP\ScubaGear.zip"
        $tempExtractPath = "$env:TEMP\ScubaGearExtract"

        # Speed up download, disable progress bar
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $downloadUrl -OutFile $tempZip

        # Clean up any existing temp extraction folder
        if (Test-Path $tempExtractPath) {
            Remove-Item $tempExtractPath -Recurse -Force -ErrorAction SilentlyContinue
        }

        # Extract to temporary location first
        Expand-Archive -Path $tempZip -DestinationPath $tempExtractPath -Force

        # Find the extracted ScubaGear folder (it will be named ScubaGear-X.X.X)
        $extractedFolder = Get-ChildItem $tempExtractPath -Directory | Where-Object { $_.Name -like "ScubaGear-*" }
        $scubaGearPath = Join-Path $extractedFolder.FullName "PowerShell\ScubaGear"

        if (-not (Test-Path $scubaGearPath)) {
            throw "Could not find extracted ScubaGear folder in $tempExtractPath"
        }

        # Prepare the final destination
        if ($Scope -eq 'CurrentUser') {
            $userModulesPath = [Environment]::GetFolderPath('MyDocuments') + "\WindowsPowerShell\Modules"
        }
        else {
            $userModulesPath = [Environment]::GetFolderPath('ProgramFiles') + "\WindowsPowerShell\Modules"
        }
        $moduleDestination = Join-Path $userModulesPath "ScubaGear\$latestRelease"

        # Remove existing destination if it exists
        if (Test-Path $moduleDestination) {
            Remove-Item $moduleDestination -Recurse -Force
        }

        # Create the destination directory
        New-Item -ItemType Directory -Path $moduleDestination -Force | Out-Null

        Write-Output "Installing ScubaGear $latestRelease..."

        # Copy the contents of the extracted folder to the final destination
        Copy-Item -Path "$ScubaGearPath\*" -Destination $moduleDestination -Recurse -Force

        # Verify installation
        $PSDPath = $moduleDestination + "\ScubaGear.psd1"
        if (-not (Test-Path $PSDPath)) {
            throw "Installation verification failed: ScubaGear.psd1 not found at $PSDPath"
        }

        # Unblock files
        Get-ChildItem $moduleDestination -Recurse | Unblock-File -ErrorAction SilentlyContinue

        # Import module
        Import-Module $PSDPath -Force

        # Cleanup temporary files
        Remove-Item $tempZip -Force
        Remove-Item $tempExtractPath -Recurse -Force

        Write-Output "ScubaGear $latestRelease installed successfully from GitHub"
    }
    catch {
        Write-Warning "Failed to update ScubaGear from GitHub: $($_.Exception.Message)"
    }
}

# Backward-compatible alias: Initialize-SCuBA was renamed to Install-ScubaDependencies
# to better describe what it does and align with Reset-ScubaGearDependencies.
Set-Alias -Name Initialize-SCuBA -Value Install-ScubaDependencies

Export-ModuleMember -Function @(
    'Copy-SCuBABaselineDocument',
    'Get-ExeHash',
    'Install-OPAforSCuBA',
    'Install-MsalForScuBA',
    'Install-ScubaDependencies',
    'Get-ScubaRequiredModuleList',
    'Get-ScubaGearDependencyStatus',
    'Copy-SCuBASampleReport',
    'Copy-SCuBASampleConfigFile',
    'New-SCuBAConfig',
    'Update-ScubaGear',
    'Test-ScubaGearVersion',
    'Reset-ScubaGearDependencies',
    'Remove-ScubaModuleVersion'
) -Alias @(
    'Initialize-SCuBA'
)
