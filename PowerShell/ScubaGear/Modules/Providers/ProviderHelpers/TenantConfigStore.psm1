$script:Datasets = @{}

function Reset-TenantConfigStore {
    <#
    .SYNOPSIS
        Drops every dataset cached for the current ScubaGear run.
    .DESCRIPTION
        Invoke-ProviderList calls this before providers run and again after they finish.
        A later run must not reuse tenant data fetched for a previous tenant.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param()

    $script:Datasets = @{}
}

function Get-TenantConfigDataset {
    <#
    .SYNOPSIS
        Returns a named tenant dataset, fetching it at most once per run.
    .DESCRIPTION
        The first caller supplies the fetch. That caller publishes the dataset in the
        provider JSON, then calls Confirm-TenantConfigDatasetPublished. Later callers
        receive the same value. They write the JSON keys only when no earlier caller
        confirmed publication. If the first provider fails after the fetch,
        Invoke-ProviderList discards that provider's output, and the next caller
        receives PublishJson = $true. Rego for every selected product already reads
        the one ProviderSettingsExport document, so a second copy of the keys is not
        required after publication is confirmed.

        A failed fetch is remembered for the rest of the run. Another provider does
        not repeat the Microsoft API call. The failure is still thrown, so a caller
        that does not inspect FailedCommands cannot treat the dataset as empty.
        The first caller records the command names that belong to the dataset.
        A later caller can read those names from the thrown error's FailedCommands
        data and add them to its own CommandTracker.

        Fetch must let a failure stop execution. Use -ErrorAction Stop. A helper
        that catches the failure and returns an empty result, such as
        Invoke-ComplianceTrackedCommand, must call Set-TenantConfigDatasetFailure
        before Fetch returns. Otherwise the empty result is cached as success.
    .PARAMETER Name
        Stable dataset name, such as PurviewDlpCompliance.
    .PARAMETER Fetch
        Script block that calls the Microsoft API and returns the value to share.
        It runs only for the first request of Name in this run. Failures must
        terminate, or the caller must mark the dataset failed with
        Set-TenantConfigDatasetFailure.
    .PARAMETER CommandNames
        Command names the first caller tracks for this dataset, such as
        Get-DlpCompliancePolicy. Cached with a failure so later callers can report
        the same unsuccessful commands.
    .OUTPUTS
        An object with Value, FromCache, and PublishJson. PublishJson is true until
        a caller confirms the keys were written. A cached failure throws. The
        thrown error carries FailedCommands.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [scriptblock]$Fetch,

        [Parameter(Mandatory = $false)]
        [string[]]$CommandNames = @()
    )

    if ($script:Datasets.ContainsKey($Name)) {
        $Existing = $script:Datasets[$Name]
        if ($Existing.Pending) {
            throw "Tenant dataset '$Name' was requested again while its fetch was still running."
        }
        if (-not $Existing.Succeeded) {
            throw (New-TenantConfigDatasetError -Name $Name -ErrorRecord $Existing.Error -FailedCommands $Existing.CommandNames)
        }
        return [pscustomobject]@{
            Name        = $Name
            Value       = $Existing.Value
            FromCache   = $true
            PublishJson = -not [bool]$Existing.Published
        }
    }

    $script:Datasets[$Name] = @{ Pending = $true }
    try {
        # Run in the caller's session so the fetch can use that provider's helpers.
        $Value = $Fetch.InvokeReturnAsIs()
        $AfterFetch = $script:Datasets[$Name]
        if ($AfterFetch.FailedByCaller) {
            $FailedCommands = @($AfterFetch.CommandNames)
            if ($FailedCommands.Count -eq 0) {
                $FailedCommands = @($CommandNames)
            }
            $script:Datasets[$Name] = @{
                Pending      = $false
                Succeeded    = $false
                Error        = $AfterFetch.Error
                CommandNames = $FailedCommands
            }
            throw (New-TenantConfigDatasetError -Name $Name -ErrorRecord $AfterFetch.Error -FailedCommands $FailedCommands)
        }
        $script:Datasets[$Name] = @{
            Pending      = $false
            Succeeded    = $true
            Published    = $false
            Value        = $Value
            CommandNames = @($CommandNames)
        }
        return [pscustomobject]@{
            Name        = $Name
            Value       = $Value
            FromCache   = $false
            PublishJson = $true
        }
    }
    catch {
        $Recorded = $script:Datasets[$Name]
        if ($Recorded -and -not $Recorded.Pending -and -not $Recorded.Succeeded) {
            throw
        }
        $script:Datasets[$Name] = @{
            Pending      = $false
            Succeeded    = $false
            Error        = $_
            CommandNames = @($CommandNames)
        }
        throw
    }
}

function Confirm-TenantConfigDatasetPublished {
    <#
    .SYNOPSIS
        Records that a caller wrote the shared dataset keys.
    .DESCRIPTION
        Call this after the provider JSON includes the dataset. Until then, a
        later caller receives PublishJson = $true, so a failed first provider
        does not drop the shared keys.
    .PARAMETER Name
        Dataset name passed to Get-TenantConfigDataset.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Name
    )

    if (-not $script:Datasets.ContainsKey($Name) -or $script:Datasets[$Name].Pending -or -not $script:Datasets[$Name].Succeeded) {
        throw "Tenant dataset '$Name' has not been fetched successfully."
    }

    $script:Datasets[$Name].Published = $true
}

function Set-TenantConfigDatasetFailure {
    <#
    .SYNOPSIS
        Marks the dataset currently being fetched as failed.
    .DESCRIPTION
        Call this from a Fetch block when a helper catches the Microsoft API
        failure and returns an empty result. The store then caches the failure
        instead of treating the empty result as a successful dataset.
        FailedCommands defaults to the command names passed to
        Get-TenantConfigDataset.
    .PARAMETER Name
        Dataset name passed to Get-TenantConfigDataset.
    .PARAMETER FailedCommands
        Commands that failed. Later callers can add these to their CommandTracker.
    .PARAMETER Message
        Failure text stored with the dataset and thrown to callers.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Name,

        [Parameter(Mandatory = $false)]
        [string[]]$FailedCommands = @(),

        [Parameter(Mandatory = $false)]
        [string]$Message = "Tenant dataset fetch failed."
    )

    if (-not $script:Datasets.ContainsKey($Name) -or -not $script:Datasets[$Name].Pending) {
        throw "Tenant dataset '$Name' is not being fetched."
    }

    $Exception = [System.Exception]::new($Message)
    $ErrorRecord = [System.Management.Automation.ErrorRecord]::new(
        $Exception,
        'TenantConfigDatasetFailed',
        [System.Management.Automation.ErrorCategory]::InvalidResult,
        $Name
    )
    $script:Datasets[$Name] = @{
        Pending        = $true
        FailedByCaller = $true
        Succeeded      = $false
        Error          = $ErrorRecord
        CommandNames   = @($FailedCommands)
    }
}

function New-TenantConfigDatasetError {
    <#
    .SYNOPSIS
        Builds the error thrown to a later caller of a failed dataset.
    .DESCRIPTION
        The original fetch error stays the inner exception. FailedCommands is
        attached so a caller that tracks commands can report the same failures.
        A caller that only catches the error still sees a terminating failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord,

        [Parameter(Mandatory = $false)]
        [string[]]$FailedCommands = @()
    )

    $Exception = [System.Management.Automation.RuntimeException]::new(
        "Tenant dataset '$Name' failed: $($ErrorRecord.Exception.Message)",
        $ErrorRecord.Exception
    )
    $Exception.Data['FailedCommands'] = @($FailedCommands)
    return $Exception
}

Export-ModuleMember -Function @(
    'Reset-TenantConfigStore',
    'Get-TenantConfigDataset',
    'Set-TenantConfigDatasetFailure',
    'Confirm-TenantConfigDatasetPublished'
)
