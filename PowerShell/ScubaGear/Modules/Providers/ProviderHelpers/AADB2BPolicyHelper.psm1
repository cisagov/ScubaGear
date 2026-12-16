Import-Module -Name $PSScriptRoot/../../Utility/Utility.psm1 -Function Invoke-GraphDirectly

function Get-AADB2BManagementPolicy {
    <#
    .DESCRIPTION
        Reads and normalizes the active B2BManagementPolicy from legacy/policies
        for MS.AAD.8.3v1. Call through CommandTracker so retrieval and parsing
        failures are reported as collection errors, not unrestricted invitations.
    .PARAMETER M365Environment
        The scan environment. Collection is enabled for commercial, GCC and GCC High;
        the request uses the established Graph session's host and permissions.
    .FUNCTIONALITY
        Internal
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'M365Environment', Justification = 'The parameter gates scan coverage; the relative request uses the established Graph session.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('commercial', 'gcc', 'gcchigh')]
        [string]$M365Environment
    )

    $Response = Invoke-GraphDirectly -Uri '/beta/legacy/policies' -Method GET -ErrorAction Stop
    if ($null -eq $Response -or $Response.Value -isnot [array]) {
        throw 'Legacy policies response must contain a Value array.'
    }

    # A successful empty legacy collection matched allow-any invitations in the portal.
    if ($Response.Value.Count -eq 0) {
        return [pscustomobject]@{
            PolicyId = $null
            Mode = 'Unrestricted'
            AllowedDomains = @()
            BlockedDomains = @()
        }
    }

    $Policies = @($Response.Value | Where-Object {
        $_.DisplayName -eq 'B2BManagementPolicy' -and
        $_.IsOrganizationDefault -is [bool] -and $_.IsOrganizationDefault
    })
    if ($Policies.Count -ne 1) {
        throw "Expected one active organization-default B2B management policy; found $($Policies.Count). Verify collaboration restrictions manually."
    }

    $Policy = $Policies[0]
    if ([string]::IsNullOrWhiteSpace($Policy.Id) -or $Policy.Definition -isnot [array] -or $Policy.Definition.Count -ne 1) {
        throw 'The active B2B management policy must have an ID and exactly one JSON definition.'
    }
    if ($Policy.Definition[0] -isnot [string] -or [string]::IsNullOrWhiteSpace($Policy.Definition[0])) {
        throw 'The active B2B management policy definition must be a nonempty JSON string.'
    }
    $Definition = ConvertFrom-Json -InputObject $Policy.Definition[0] -ErrorAction Stop
    $B2B = $Definition.B2BManagementPolicy
    if ($B2B -isnot [pscustomobject]) {
        throw 'The active policy definition does not contain a B2BManagementPolicy object.'
    }

    # Accept the observed legacy definition and the alternate Graph representation.
    $RestrictionProperties = @($B2B.PSObject.Properties | Where-Object {
        $_.Name -in @('InvitationsAllowedAndBlockedDomainsPolicy', 'invitationsAllowedAndBlocked')
    })
    if ($RestrictionProperties.Count -ne 1 -or $RestrictionProperties[0].Value -isnot [pscustomobject]) {
        throw 'B2B invitation restrictions are missing or ambiguous. Verify collaboration restrictions manually.'
    }
    $Restrictions = $RestrictionProperties[0].Value
    $DomainLists = @{}
    foreach ($Name in @('AllowedDomains', 'BlockedDomains')) {
        $Value = $Restrictions.$Name
        if ($null -ne $Value -and $Value -isnot [array]) {
            throw "B2B $Name must be an array."
        }
        $Domains = @(if ($null -ne $Value) { $Value })
        foreach ($Domain in $Domains) {
            if ($Domain -isnot [string] -or $Domain -notmatch '^(?=.{1,253}$)(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$') {
                throw "B2B $Name contains an invalid or nonspecific domain."
            }
        }
        $DomainLists[$Name] = @($Domains | Sort-Object -Unique)
    }

    $HasAllowed = $DomainLists.AllowedDomains.Count -gt 0
    $HasBlocked = $DomainLists.BlockedDomains.Count -gt 0
    if ($HasAllowed -eq $HasBlocked) {
        throw 'B2B invitation restrictions contain both domain lists or neither. The effective mode could not be established; verify it manually.'
    }

    [pscustomobject]@{
        PolicyId = $Policy.Id
        Mode = if ($HasAllowed) { 'AllowList' } else { 'BlockList' }
        AllowedDomains = $DomainLists.AllowedDomains
        BlockedDomains = $DomainLists.BlockedDomains
    }
}

Export-ModuleMember -Function Get-AADB2BManagementPolicy
