<#
.SYNOPSIS
    Analyzer helper: Exchange Online / Security & Compliance token + direct REST data collection.
.NOTES
    Imported (Import-Module) by Start-SCuBAConfigAnalyzer alongside the other analyzer
    helpers. Shared analyzer state lives on the synchronized $syncHash ($syncHash.ScA*), so
    every helper module reads/writes the same caches (mirrors how ScubaConfigApp shares
    state). Populated at scan time by Import-ScA*.
    Part of the ScubaGear project - https://github.com/cisagov/ScubaGear
#>

function Connect-ScubaAnalyzerExchange {
    <#
    .SYNOPSIS
    Acquires an Exchange Online REST session (MSAL access token + Admin API endpoint) exactly
    like ScubaGear - NO ExchangeOnlineManagement module. App-only uses AppId + CertificateThumbprint;
    interactive uses ScubaGear's public client. Stores the token + endpoint on $syncHash for
    Get-ScAExchangeData. Call on the UI/sign-in thread (a Graph connection must already exist).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'ConnectCmdlet', Justification = 'Kept for schema compatibility; REST is used instead of a connect cmdlet.')]
    param(
        [string]$M365Environment = 'commercial',
        [string]$Organization,
        [string]$AppId,
        [string]$CertificateThumbprint,
        [string]$ConnectCmdlet = 'Connect-ExchangeOnline'
    )

    # Keep this helper free of ScubaConfig class usage so it runs safely inside the analyzer worker runspace.
    Import-Module $syncHash.ConnectHelpersPath -Force -ErrorAction Stop -Function Get-MsalAccessToken, Invoke-ScubaGraphRequest, Get-ScubaGearClientIdTable

    # Tenant id + initial (onmicrosoft.com) domain for the endpoint / anchor mailbox, resolved
    # fresh below via Graph REST from the live session established in Phase A.
    $tenantId     = $null
    $tenantDomain = $Organization
    # If the organization parameter is not provided, fall back to the tenant domain from the Graph context.
    # This ensures that the Exchange Online connection uses the correct tenant context.
    try {
        $org = @((Invoke-ScubaGraphRequest -Method GET -Uri 'v1.0/organization' -ErrorAction Stop).value)
        if (@($org).Count -gt 0) {
            if (-not $tenantId) { $tenantId = [string]$org[0].id }
            $initial = @($org[0].verifiedDomains | Where-Object { $_.isInitial })
            if (@($initial).Count -gt 0) { $tenantDomain = [string]$initial[0].name }
        }
    } catch { Write-ScubaAnalyzerLog  "Organization lookup for the EXO endpoint failed: $($_.Exception.Message)" -Level 'Warning' }
    # Ensure that we have both a tenant ID and a tenant domain before proceeding with the Exchange Online connection.
    if (-not $tenantId)     { throw "Cannot acquire an Exchange Online token: no Graph tenant context (connect to Graph first)." }
    if (-not $tenantDomain) { $tenantDomain = $Organization }

    # Acquire an access token for Exchange Online using either app-only certificate auth or delegated auth.
    $scope = if ($M365Environment -in @('commercial', 'gcc')) { 'https://outlook.office365.com/.default' } else { 'https://outlook.office365.us/.default' }
    if ($AppId -and $CertificateThumbprint) {
        # App-only certificate auth (non-interactive).
        $token = Get-MsalAccessToken -Scope $scope -CertificateThumbprint $CertificateThumbprint -AppID $AppId -Tenant $Organization -M365Environment $M365Environment
    } else {
        # ScubaGear's public client id for delegated EXO tokens.
        $ClientIdHash = Get-ScubaGearClientIdTable
        $token = Get-MsalAccessToken -Scope $scope -ClientId $ClientIdHash.exo -Tenant $tenantDomain -M365Environment $M365Environment
    }

    # Store the acquired access token and API endpoint in the shared hash for later use.
    $syncHash.EXOAccessToken = $token
    $frontDoorEndpoint = if ($M365Environment -in @('commercial', 'gcc')) { 'outlook.office365.com' } else { 'outlook.office365.us' }
    $syncHash.EXOApiEndpoint = "https://$frontDoorEndpoint/adminapi/beta/$tenantId/InvokeCommand"
    return $true
}

function Get-ScAExchangeData {
    <#
    .SYNOPSIS
    Runs an Exchange Online / EOP cmdlet (e.g. Get-RemoteDomain, Get-AntiPhishPolicy) via the
    Admin REST API using the token + endpoint from Connect-ScubaAnalyzerExchange - NO
    ExchangeOnlineManagement module. Throws so the caller can warn and fall back to manual review.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Organization', Justification = 'Kept for signature compatibility; the REST endpoint/token already carry tenant context.')]
    param(
        [Parameter(Mandatory)]$Fetch,
        [string]$Organization
    )

    # Ensure that the Exchange Online REST session is available before attempting to run the cmdlet.
    $cmdlet = [string]$Fetch.cmdlet
    if (-not $syncHash.EXOAccessToken -or -not $syncHash.EXOApiEndpoint) {
        throw "No Exchange Online REST session - Connect-ScubaAnalyzerExchange did not run or failed."
    }
    # Import the REST caller only; it has no ScubaConfig class dependency.
    Import-Module $syncHash.EXORestHelperPath -Force -ErrorAction Stop -Function Invoke-EXORestMethod

    # Invoke the specified Exchange Online cmdlet via the REST API and return the results.
    return @(Invoke-EXORestMethod -CmdletName $cmdlet -ApiEndpoint $syncHash.EXOApiEndpoint -AccessToken $syncHash.EXOAccessToken)
}

