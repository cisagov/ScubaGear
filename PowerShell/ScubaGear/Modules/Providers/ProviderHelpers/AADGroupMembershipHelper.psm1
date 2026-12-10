Import-Module -Name $PSScriptRoot/../../Utility/Utility.psm1 -Function Invoke-GraphDirectly

# Nested groups are followed to this depth, which is far deeper than Microsoft Entra ID allows for
# nested group membership, so it only guards against unexpected data.
$script:MaxGroupNestingDepth = 10

function Get-GroupUserMemberId {
    <#
    .Description
    Returns the object IDs of all users that are members of the group, including the users that are
    members of nested groups. Members that are not users, such as devices or service principals, are ignored.
    Throws if the membership of the group or of any nested group cannot be read.

    .Functionality
    Internal
    #>
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $GroupId,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $M365Environment,

        [System.Collections.Generic.HashSet[string]]
        $VisitedGroupIds = (New-Object 'System.Collections.Generic.HashSet[string]'),

        [int]
        $Depth = 0
    )
    process {
        # A group that has already been read, which also stops circular nesting
        if (-not $VisitedGroupIds.Add($GroupId)) {
            return @()
        }
        if ($Depth -gt $script:MaxGroupNestingDepth) {
            throw "Group $GroupId is nested more than $($script:MaxGroupNestingDepth) levels deep."
        }

        $Members = (Invoke-GraphDirectly -Commandlet "Get-MgBetaGroupMember" -M365Environment $M365Environment -Id $GroupId).Value

        $UserIds = @()
        foreach ($Member in @($Members)) {
            $MemberType = $Member."@odata.type" -replace "#microsoft.graph."
            if ($MemberType -eq "user") {
                $UserIds += $Member.Id
            }
            elseif ($MemberType -eq "group") {
                $UserIds += Get-GroupUserMemberId -GroupId $Member.Id -M365Environment $M365Environment -VisitedGroupIds $VisitedGroupIds -Depth ($Depth + 1)
            }
        }

        return @($UserIds | Select-Object -Unique)
    }
}

function Get-RiskPolicyGroupMembers {
    <#
    .Description
    Reads the members of the groups that are included in or excluded from the enabled conditional access policies
    that have a sign-in risk or user risk condition. The Rego for MS.AAD.2.3v2, MS.AAD.2.4v1 and MS.AAD.2.5v1 uses the
    members to tell whether a user excluded or exempted from one policy is targeted by another when the policies do not
    list the same users and groups.

    Returns one record per group with the Id, whether the membership was Resolved, and the MemberIds
    (users only, including the members of nested groups). A group that cannot be read is returned
    as not resolved instead of stopping the export.

    .PARAMETER AdditionalGroupIds
    Group IDs to read in addition to the groups referenced by the policies, such as the groups exempted from
    MS.AAD.2.1v2 in the configuration file.

    .Functionality
    Internal
    #>
    param (
        [Object[]]
        $Policies,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $M365Environment,

        [string[]]
        $AdditionalGroupIds = @()
    )
    process {
        $RiskPolicies = @($Policies | Where-Object {
            $_.State -eq "enabled" -and (
                @($_.Conditions.SignInRiskLevels | Where-Object { $_ }).Count -gt 0 -or
                @($_.Conditions.UserRiskLevels | Where-Object { $_ }).Count -gt 0
            )
        })

        $GroupIds = @(
            foreach ($Policy in $RiskPolicies) {
                $Policy.Conditions.Users.IncludeGroups
                $Policy.Conditions.Users.ExcludeGroups
            }
            $AdditionalGroupIds
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique

        foreach ($GroupId in @($GroupIds)) {
            try {
                [PSCustomObject]@{
                    Id        = $GroupId
                    Resolved  = $true
                    MemberIds = @(Get-GroupUserMemberId -GroupId $GroupId -M365Environment $M365Environment)
                }
            }
            catch {
                Write-Warning "Unable to read the members of group $GroupId used by a risk-based conditional access policy or exempted in the configuration file: $($_.Exception.Message)"
                [PSCustomObject]@{
                    Id        = $GroupId
                    Resolved  = $false
                    MemberIds = @()
                }
            }
        }
    }
}

Export-ModuleMember -Function @(
    "Get-GroupUserMemberId",
    "Get-RiskPolicyGroupMembers"
)
