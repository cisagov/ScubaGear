$ProviderPath = '../../../../../Modules/Utility'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "$($ProviderPath)/Utility.psm1") -Function 'Invoke-GraphDirectly' -Force

InModuleScope Utility {
    $ID = [guid]::NewGuid().Guid

    $testCases = @(
        @{ Cmdlet = "Get-MgBetaRoleManagementDirectoryRoleEligibilityScheduleInstance"; Path = "roleManagement/directory/roleEligibilityScheduleInstances"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaIdentityGovernancePrivilegedAccessGroupEligibilityScheduleInstance"; Path = "identityGovernance/privilegedAccess/group/eligibilityScheduleInstances/?`$filter=groupId eq '$ID'"; NeedsID = $true; IdValue = $ID },
        @{ Cmdlet = "Get-MgBetaIdentityGovernancePrivilegedAccessGroup"; Path = "identityGovernance/privilegedAccess/group/resources"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaRoleManagementDirectoryRoleAssignmentScheduleInstance"; Path = "roleManagement/directory/roleAssignmentScheduleInstances"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaIdentityConditionalAccessPolicy"; Path = "identity/conditionalAccess/policies"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaUserCount"; Path = "users/`$count"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaPolicyAuthorizationPolicy"; Path = "policies/authorizationPolicy"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaPolicyAuthenticationMethodPolicy"; Path = "policies/authenticationMethodsPolicy"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaUser"; Path = "users/"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaGroupMember"; Path = "groups/$ID/members"; NeedsID = $true; IdValue = $ID },
        @{ Cmdlet = "Get-MgBetaPolicyRoleManagementPolicyAssignment"; Path = "policies/roleManagementPolicyAssignments"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaPolicyRoleManagementPolicyRule"; Path = "policies/roleManagementPolicies/$ID/rules"; NeedsID = $true; IdValue = $ID },
        @{ Cmdlet = "Get-MgBetaSubscribedSku"; Path = "subscribedSkus"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaDirectorySetting"; Path = "settings"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaOrganization"; Path = "organization"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaDirectoryRole"; Path = "directoryRoles"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaDirectoryRoleMember"; Path = "directoryRoles/$ID/members"; NeedsID = $true; IdValue = $ID },
        @{ Cmdlet = "Get-MgBetaDirectoryObject"; Path = "directoryObjects/$ID"; NeedsID = $true; IdValue = $ID },
        @{ Cmdlet = "Get-MgBetaServicePrincipal"; Path = "servicePrincipals/$ID"; NeedsID = $true; IdValue = $ID },
        @{ Cmdlet = "Get-MgBetaDirectoryRoleTemplate"; Path = "directoryRoleTemplates"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaApplication"; Path = "applications"; NeedsID = $false; IdValue = $null },
        @{ Cmdlet = "Get-MgBetaApplicationFederatedIdentityCredential"; Path = "applications/$ID/federatedIdentityCredentials"; NeedsID = $true; IdValue = $ID }
    )

    $environments = @(
        @{ Name = "commercial"; Url = "https://graph.microsoft.com/beta" }
        @{ Name = "gcc";        Url = "https://graph.microsoft.com/beta" }
        @{ Name = "gcchigh";    Url = "https://graph.microsoft.us/beta" }
        @{ Name = "dod";        Url = "https://dod-graph.microsoft.us/beta" }
    )

    # Build the test cases dynamically for each environment
    # This will create a combination of each environment with each test case
    $combinedCases = [System.Collections.ArrayList]::new()
    foreach ($env in $environments) {
        foreach ($testCase in $testCases) {
            $null = $combinedCases.Add(@{
                EnvName = $env.Name
                EnvUrl  = $env.Url
                Cmdlet  = $testCase.Cmdlet
                Path    = $testCase.Path
                NeedsID = $testCase.NeedsID
                IdValue = $testCase.IdValue
            })
        }
    }

    Describe -Tag 'Utility' -Name "Invoke-GraphDirectly" {
        BeforeAll {
            Mock -ModuleName Utility Invoke-GraphDirectly -MockWith {
                param($Commandlet, $M365Environment, $ID)
                $Commandlet = ""
                if(-not $ID){
                    # Mock Invoke-GraphDirectly to retrieve the Graph API URL to verify the configuration file hasn't been modified
                    return (Get-ScubaGearGraphEndpoint -CmdletName $Cmdlet -Environment $M365Environment)
                }else{
                    # Mock Invoke-GraphDirectly to retrieve the Graph API URL and insert the ID to verify the configuration file hasn't been modified
                    return (Get-ScubaGearGraphEndpoint -CmdletName $Cmdlet -Environment $M365Environment -Id $ID)
                }
            }
        }

        # Tests to ensure that corrent Microsoft Graph API URL is returned. The URL is stored in the permissions configuration file (ScubaGearApiCatalog.json).
        It "should return the expected value from Invoke-GraphDirectly for <Cmdlet> in <EnvName>" -TestCases $combinedCases {
            param($EnvName, $EnvUrl, $Cmdlet, $Path, $NeedsID, $IdValue)

            $expected = "$EnvUrl/$Path"

            if ($NeedsID -and $IdValue) {
                $result = Invoke-GraphDirectly -Commandlet $Cmdlet -M365Environment $EnvName -Id $IdValue
            } else {
                $result = Invoke-GraphDirectly -Commandlet $Cmdlet -M365Environment $EnvName
            }

            $result | Should -Be $expected
        }

        # Tests to ensure that the correct API header is returned for each cmdlet that requires it. The API header is stored in the permissions configuration file (ScubaGearApiCatalog.json).
        $ApiHeaderCases = @(
            @{ Cmdlet = "Get-MgBetaUserCount"; Path = "users/`$count"; NeedsID = $false; IdValue = $null; apiHeader = @{ConsistencyLevel = "eventual"} }
            @{ Cmdlet = "Get-MgBetaIdentityConditionalAccessPolicy"; Path = "identity/conditionalAccess/policies"; NeedsID = $false; IdValue = $null; apiHeader = @{Prefer = "include-unknown-enum-members"} }
        )

        $combinedApiHeaderCases = @()
        foreach ($testCase in $apiHeaderCases) {
            $combinedApiHeaderCases += @{
                Cmdlet         = $testCase.Cmdlet
                apiHeaderKey   = $testCase.apiHeader.Keys
                apiHeaderValue = $testCase.apiHeader.Values
            }
        }

        It "should return the expected API header for <Cmdlet>" -TestCases $combinedApiHeaderCases {
            param($Cmdlet, $apiHeaderKey, $apiHeaderValue)

            $expected = Get-ScubaGearApiHeader -CmdletName $Cmdlet

            $expectedKey = $expected.psobject.Properties.name
            $expectedValue = $expected.psobject.Properties.value

            $expectedKey | Should -Be $apiHeaderKey
            $expectedValue | Should -Be $apiHeaderValue
        }
    }

    Describe -Tag 'Utility' -Name "ConvertFrom-GraphHashtable" {
        It "normalizes Invoke-RestMethod objects to the Graph SDK property shape" {
            $Response = [pscustomobject]@{
                value = @(
                    [pscustomobject]@{
                        servicePlanName = 'AAD_PREMIUM_P2'
                        servicePlans = @(
                            [pscustomobject]@{ provisioningStatus = 'Success' }
                        )
                        defaultUserRolePermissions = [pscustomobject]@{
                            allowedToCreateApps = $true
                        }
                    }
                )
            }

            $Json = ConvertFrom-GraphHashtable -GraphData $Response | ConvertTo-Json -Depth 5

            $Json.Contains('"Value"') | Should -BeTrue
            $Json.Contains('"ServicePlanName"') | Should -BeTrue
            $Json.Contains('"ProvisioningStatus"') | Should -BeTrue
            $Json.Contains('"DefaultUserRolePermissions"') | Should -BeTrue
            $Json.Contains('"AllowedToCreateApps"') | Should -BeTrue
            $Json.Contains('"servicePlanName"') | Should -BeFalse
        }

        It "preserves wrapped primitive responses" {
            $Response = [pscustomobject]42

            $Result = ConvertFrom-GraphHashtable -GraphData $Response

            $Result | Should -Be 42
            $Result.GetType() | Should -Be ([int])
        }

        It "preserves null properties and array elements" {
            $Response = [pscustomobject]@{
                nullableProperty = $null
                items = @($null, [pscustomobject]@{ id = '1' })
            }

            $Result = ConvertFrom-GraphHashtable -GraphData $Response

            $Result.NullableProperty | Should -BeNullOrEmpty
            $Result.Items[0] | Should -BeNullOrEmpty
            $Result.Items[1].Id | Should -Be '1'
        }
    }

    Describe -Tag 'Utility' -Name "Invoke-GraphDirectly queryParams path (regression)" {
        BeforeAll {
            Mock Invoke-ScubaGraphRequest -MockWith { @{ value = @() } }
        }

        # Guards against the $Uri parameter colliding (case-insensitively) with the internal
        # $uriBuilder used when building the query string. The prior collision coerced the
        # UriBuilder to a string and threw "The property 'Query' cannot be found on this object".
        It "does not throw and appends the query string when -queryParams is supplied" {
            { Invoke-GraphDirectly -commandlet "Get-MgBetaApplication" -M365Environment "commercial" -queryParams @{ '$top' = '5' } } | Should -Not -Throw
            Should -Invoke Invoke-ScubaGraphRequest -Times 1 -Exactly -ParameterFilter {
                $Uri -match 'applications' -and $Uri -match '(\$|%24)top=5'
            }
        }
    }
    Describe -Tag 'Utility' -Name "Invoke-GraphDirectly Conditional Access request headers" {
        BeforeAll {
            Mock Invoke-ScubaGraphRequest -MockWith { @{ value = @() } }
        }

        # Without this header Graph can map newer grant-control values (e.g. riskRemediation) to unknownFutureValue,
        # which would make correctly configured policies fail the MS.AAD.2.1v2 and MS.AAD.2.5v1 checks.
        It "requests newer grant-control enum values in <EnvName>" -ForEach ($environments | ForEach-Object { @{ EnvName = $_.Name } }) {
            $null = Invoke-GraphDirectly -Commandlet 'Get-MgBetaIdentityConditionalAccessPolicy' -M365Environment $EnvName

            Should -Invoke Invoke-ScubaGraphRequest -Times 1 -Exactly -ParameterFilter {
                $Uri -match '/beta/identity/conditionalAccess/policies$' -and
                $Headers['Prefer'] -eq 'include-unknown-enum-members'
            }
        }
    }
}

AfterAll {
    Remove-Module Utility -Force -ErrorAction SilentlyContinue
    Remove-Module PermissionsHelper -Force -ErrorAction SilentlyContinue
}