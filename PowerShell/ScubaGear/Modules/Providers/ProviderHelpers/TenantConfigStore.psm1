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
        provider JSON. Later callers receive the same value and must not write those
        JSON keys again. Rego for every selected product already reads the one
        ProviderSettingsExport document, so a second copy of the keys is not required.

        A failed fetch is remembered for the rest of the run. Another provider does
        not repeat the Microsoft API call.
    .PARAMETER Name
        Stable dataset name, such as PurviewDlpCompliance.
    .PARAMETER Fetch
        Script block that calls the Microsoft API and returns the value to share.
        It runs only for the first request of Name in this run.
    .OUTPUTS
        An object with Value, FromCache, and PublishJson. PublishJson is true only
        for the caller that performed the fetch.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [scriptblock]$Fetch
    )

    if ($script:Datasets.ContainsKey($Name)) {
        $Existing = $script:Datasets[$Name]
        if ($Existing.Pending) {
            throw "Tenant dataset '$Name' was requested again while its fetch was still running."
        }
        if (-not $Existing.Succeeded) {
            throw $Existing.Error
        }
        return [pscustomobject]@{
            Name        = $Name
            Value       = $Existing.Value
            FromCache   = $true
            PublishJson = $false
        }
    }

    $script:Datasets[$Name] = @{ Pending = $true }
    try {
        # Run in the caller's session so the fetch can use that provider's helpers.
        $Value = $Fetch.InvokeReturnAsIs()
        $script:Datasets[$Name] = @{
            Pending   = $false
            Succeeded = $true
            Value     = $Value
        }
        return [pscustomobject]@{
            Name        = $Name
            Value       = $Value
            FromCache   = $false
            PublishJson = $true
        }
    }
    catch {
        $script:Datasets[$Name] = @{
            Pending   = $false
            Succeeded = $false
            Error     = $_
        }
        throw
    }
}

Export-ModuleMember -Function @(
    'Reset-TenantConfigStore',
    'Get-TenantConfigDataset'
)
