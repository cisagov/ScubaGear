Import-Module -Name $PSScriptRoot/../../Utility/Utility.psm1 -Function Invoke-GraphDirectly

function Get-P2LicenseCoverage {
    <#
    .SYNOPSIS
    Counts the enabled member users and how many of them are assigned a license that includes Microsoft Entra ID P2.

    .DESCRIPTION
    The user risk and sign-in risk Conditional Access policies only evaluate users who are assigned a
    Microsoft Entra ID P2 license, so a tenant that licenses only some users leaves the others unprotected.
    Graph cannot filter users by service plan, so the users who hold a subscribed SKU that includes the
    AAD_PREMIUM_P2 service plan are listed with their assignedLicenses. A user is counted only when at least
    one of those licenses does not list the P2 service plan in disabledPlans, because a license with the plan
    switched off does not make the user subject to the risk policies. Group-based licensing is covered because
    assignedLicenses lists the licenses that were assigned through groups.
    Guest users are not counted because they are not licensed directly, and disabled accounts are not counted
    because they cannot sign in.

    .PARAMETER SubscribedSku
    Array/object returned from Get-MgBetaSubscribedSku.

    .OUTPUTS
    Object with EnabledMemberUsers, P2LicensedEnabledMemberUsers and P2SkuCount.
    #>
    param (
        [Parameter(Mandatory=$false)]
        $SubscribedSku
    )

    # Each SKU adds a clause to the request URI, which is far shorter than the length Graph accepts at this limit.
    $MaxP2Skus = 25

    # Maps each SKU that includes P2 to the id of its P2 service plan, which is what disabledPlans lists
    $P2PlanBySku = @{}
    $P2SkuIds = @()
    foreach ($Sku in @($SubscribedSku)) {
        if ($Sku.CapabilityStatus -ne "Enabled") { continue }
        $P2Plan = @($Sku.ServicePlans | Where-Object {
            $_.ServicePlanName -eq "AAD_PREMIUM_P2" -and $_.ProvisioningStatus -eq "Success"
        })[0]
        if ($null -ne $P2Plan) {
            $P2PlanBySku[[string]$Sku.SkuId] = [string]$P2Plan.ServicePlanId
            # Hashtable keys have no guaranteed order, so the ids are kept separately to build a stable filter
            $P2SkuIds += [string]$Sku.SkuId
        }
    }
    if ($P2SkuIds.Count -gt $MaxP2Skus) {
        throw "The tenant has $($P2SkuIds.Count) SKUs that include Microsoft Entra ID P2, more than the $MaxP2Skus supported when counting licensed users."
    }

    $MemberFilter = "userType eq 'Member' and accountEnabled eq true"
    $Count = {
        param([string]$Filter)
        $Uri = '/beta/users/$count?$filter=' + [uri]::EscapeDataString($Filter)
        $Response = @(Invoke-GraphDirectly -Uri $Uri -Headers @{ ConsistencyLevel = "eventual" })
        $Parsed = 0
        if ($Response.Count -eq 0 -or -not [int]::TryParse([string]$Response[0], [ref]$Parsed)) {
            throw "Unexpected response counting users with the filter '$Filter': $($Response | ConvertTo-Json -Depth 2 -Compress)"
        }
        $Parsed
    }

    $Enabled = & $Count $MemberFilter
    $Licensed = 0
    if ($P2SkuIds.Count -gt 0) {
        $LicenseFilter = ($P2SkuIds | ForEach-Object { "assignedLicenses/any(s:s/skuId eq $_)" }) -join " or "
        $Filter = "$MemberFilter and ($LicenseFilter)"
        # The advanced query parameters need ConsistencyLevel eventual and $count=true. Paging is followed by the request.
        $Uri = '/beta/users?$select=id,assignedLicenses&$top=999&$count=true&$filter=' + [uri]::EscapeDataString($Filter)
        $Response = Invoke-GraphDirectly -Uri $Uri -Headers @{ ConsistencyLevel = "eventual" }
        if ($null -eq $Response -or $Response.PSObject.Properties.Name -notcontains 'value') {
            throw "Unexpected response listing users with the filter '$Filter': $($Response | ConvertTo-Json -Depth 2 -Compress)"
        }

        foreach ($User in @($Response.value)) {
            foreach ($License in @($User.assignedLicenses)) {
                $PlanId = $P2PlanBySku[[string]$License.skuId]
                if ($null -ne $PlanId -and @($License.disabledPlans) -notcontains $PlanId) {
                    $Licensed++
                    break
                }
            }
        }
    }

    return [PSCustomObject]@{
        EnabledMemberUsers            = $Enabled
        P2LicensedEnabledMemberUsers  = $Licensed
        P2SkuCount                    = $P2SkuIds.Count
    }
}

function Get-AADLicenseState {
    <#
    .SYNOPSIS
    Returns a simple, robust view of the tenant's license state for Entra ID scenarios.

    .DESCRIPTION
    Derives license state from subscribed SKUs/service plans. This avoids relying on
    commerce/billing APIs that are not consistently available via Graph. The goal is to
    give the provider a safe, non-crashing signal for gating optional calls and for
    reporting.

    .PARAMETER SubscribedSku
    Array/object returned from Get-MgBetaSubscribedSku (or equivalent Tracker call).

    .PARAMETER LicenseWarningDays
    Threshold in days for marking licenses as expiring soon. Currently unused because
    expiration data is not available from the provided inputs. Kept for future extension.

    .OUTPUTS
    Hashtable with keys: state, has_any_sku, has_active_plans, is_expired, days_until_expiration,
    is_expiring_soon, state_reason
    #>
    param (
        [Parameter(Mandatory=$false)]
        $SubscribedSku,

        [Parameter(Mandatory=$false)]
        [int]
        $LicenseWarningDays = 30
    )

    $hasAnySku = $false
    $hasActivePlans = $false

    try {
        $hasAnySku = @($SubscribedSku).Count -gt 0
    } catch {
        $hasAnySku = $false
    }

    if ($hasAnySku) {
        try {
            $servicePlans = $SubscribedSku.ServicePlans
            if ($servicePlans) {
                $hasActivePlans = ($servicePlans | Where-Object -Property ProvisioningStatus -eq -Value "Success") | ForEach-Object { $_ } | Measure-Object | Select-Object -ExpandProperty Count
                $hasActivePlans = [bool]($hasActivePlans -gt 0)
            } else {
                $hasActivePlans = $false
            }
        } catch {
            $hasActivePlans = $false
        }
    }

    # Derive state
    $state = "Unknown"
    $reason = "State could not be determined from subscribed SKUs."

    if (-not $hasAnySku) {
        $state = "NoLicense"
        $reason = "No subscribed SKUs were found for the tenant."
    }
    elseif ($hasActivePlans) {
        $state = "Active"
        $reason = "At least one service plan is provisioned successfully."
    }
    else {
        $state = "Inactive"
        $reason = "Subscribed SKUs exist but no service plans are provisioned successfully."
    }

    # Expiration signals are not available from SubscribedSku; keep null/false for now
    $result = @{
        state = $state
        has_any_sku = $hasAnySku
        has_active_plans = $hasActivePlans
        is_expired = ($state -eq "Inactive") # best-effort; may represent disabled/expired/suspended
        days_until_expiration = $null
        is_expiring_soon = $false
        state_reason = $reason
        warning_days_threshold = $LicenseWarningDays
    }

    return $result
}



