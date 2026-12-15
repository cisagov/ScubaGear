<#
 # Due to how the Error handling was implemented, mocked API calls have to be mocked inside a
 # mocked CommandTracker class
#>

$ProviderPath = '../../../../../Modules/Providers'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "$($ProviderPath)/ExportAADProvider.psm1") -Function Export-AADProvider -Force
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "$($ProviderPath)/ProviderHelpers/CommandTracker.psm1") -Force
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "$($ProviderPath)/ProviderHelpers/AADConditionalAccessHelper.psm1") -Force

InModuleScope -ModuleName ExportAADProvider {
    Describe -Tag 'ExportAADProvider' -Name "Export-AADProvider" {
        BeforeAll {
            function Get-MgBetaUserCount { 10 }
            class MockCommandTracker {
                [hashtable]$MockCommands
                [string[]]$SuccessfulCommands
                [string[]]$UnSuccessfulCommands

                MockCommandTracker() {
                    $this.MockCommands = @{}
                    $this.SuccessfulCommands = @()
                    $this.UnSuccessfulCommands = @()

                    $this.AddDefaultMockCommands()
                }

                [System.Object[]] TryCommand([string]$Command, [hashtable]$CommandArgs) {
                    try {
                        if ($this.MockCommands.ContainsKey($Command)) {
                            $this.SuccessfulCommands += $Command
                            $MockFunction = $this.MockCommands[$Command]
                            return & $MockFunction $CommandArgs
                        }
                        else {
                            throw "A mock function does not exist for $($Command). $($_)"
                        }
                    }
                    catch {
                        Write-Warning "Error occurred in mock TryCommand. $($_)"
                        $this.UnSuccessfulCommands += $Command
                        return @()
                    }
                }

                [System.Object[]] TryCommand([string]$Command) {
                    return $this.TryCommand($Command, @{})
                }

                [void] AddSuccessfulCommand([string]$Command) {
                    $this.SuccessfulCommands += $Command
                }

                [void] AddUnSuccessfulCommand([string]$Command) {
                    $this.UnSuccessfulCommands += $Command
                }

                [string[]] GetUnSuccessfulCommands() {
                    return $this.UnSuccessfulCommands
                }

                [string[]] GetSuccessfulCommands() {
                    return $this.SuccessfulCommands
                }

                [void] AddMockCommand([string]$CommandName, [scriptblock]$MockFunction) {
                    $this.MockCommands[$CommandName] = $MockFunction
                }

                [void] AddDefaultMockCommands() {
                    $this.AddMockCommand("Get-MgBetaIdentityConditionalAccessPolicy", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-MgBetaSubscribedSku", {
                        return [pscustomobject]@{
                            ServicePlans = @(
                                @{
                                    ProvisioningStatus = 'Success'
                                }
                            )
                            ServicePlanName = 'AAD_PREMIUM_P2'
                            SkuPartNumber = 'AAD_Tester'
                            SkuId = '00000-00000-00000-00000'
                            ConsumedUnits = 5
                            PrepaidUnits = @{
                                Enabled = 10
                                Suspended = 0
                                Warning = 0
                            }
                        }
                    })

                    $this.AddMockCommand("Get-MgBetaUserCount", {
                        return 10
                    })

                    $this.AddMockCommand("Get-PrivilegedUser", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-PrivilegedRole", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-MgBetaPolicyAuthorizationPolicy", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-AADB2BManagementPolicy", {
                        return [pscustomobject]@{
                            PolicyId = 'test-b2b-policy'
                            Mode = 'AllowList'
                            AllowedDomains = @('partner.example')
                            BlockedDomains = @()
                        }
                    })

                    $this.AddMockCommand("Get-MgPolicyDefaultAppManagementPolicy", {
                        return [pscustomobject]@{
                            ApplicationRestrictions = @{
                                PasswordCredentials = @(
                                    @{RestrictionType = 'passwordAddition'; State = 'enabled'; MaxLifetime = $null},
                                    @{RestrictionType = 'symmetricKeyAddition'; State = 'enabled'; MaxLifetime = $null}
                                )
                                KeyCredentials = @(
                                    @{RestrictionType = 'asymmetricKeyLifetime'; State = 'enabled'; MaxLifetime = 'P180D'}
                                )
                            }
                            ServicePrincipalRestrictions = @{
                                PasswordCredentials = @(
                                    @{RestrictionType = 'passwordAddition'; State = 'enabled'; MaxLifetime = $null},
                                    @{RestrictionType = 'symmetricKeyAddition'; State = 'enabled'; MaxLifetime = $null}
                                )
                                KeyCredentials = @(
                                    @{RestrictionType = 'asymmetricKeyLifetime'; State = 'enabled'; MaxLifetime = 'P180D'}
                                )
                            }
                        }
                    })

                    $this.AddMockCommand("Get-MgBetaDirectorySetting", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-MgBetaPolicyAuthenticationMethodPolicy", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-MgBetaDomain", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-ApplicationsWithRiskyPermissions", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-ServicePrincipalsWithRiskyPermissions", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Format-RiskyApplications", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Format-RiskyThirdPartyServicePrincipals", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-ServicePrincipalsWithRiskyDelegatedPermissionClassifications", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-LegacyExchangeServicePrincipal", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-DedicatedExchangeHybridApplications", {
                        return [pscustomobject]@{}
                    })

                    $this.AddMockCommand("Get-SignInRiskGroupMembers", {
                        return @()
                    })

                    $this.AddMockCommand("Get-MgBetaPolicyDefaultAppManagementPolicy", {
                        return [pscustomobject]@{
                            ApplicationRestrictions = @{
                                PasswordCredentials = @()
                                KeyCredentials = @()
                            }
                            ServicePrincipalRestrictions = @{
                                PasswordCredentials = @()
                                KeyCredentials = @()
                            }
                        }
                    })

                    $this.AddMockCommand("Get-MgBetaPolicyAppManagementPolicy", {
                        return @()
                    })
                }
            }

            $MockCommandTracker = [MockCommandTracker]::New()
            function Get-CommandTracker {}
            Mock -ModuleName 'ExportAADProvider' Get-CommandTracker {
                return $MockCommandTracker
            }

            class MockCapTracker {
                [string] ExportCapPolicies([System.Object]$Caps) {
                    return "[]"
                }
            }

            function Get-CapTracker {}
            Mock -ModuleName 'ExportAADProvider' Get-CapTracker  {
                return [MockCapTracker]::New()
            }

            function Test-SCuBAValidProviderJson {
                param (
                    [string]
                    $Json
                )
                $Json = $Json.TrimEnd(",")
                $Json = "{$($Json)}"
                $ValidJson = $true
                try {
                    ConvertFrom-Json $Json -ErrorAction Stop | Out-Null
                }
                catch {
                    $ValidJson = $false
                }
                $ValidJson
            }
        }

        It "With a AAD P2 license, returns valid JSON" {
            $Json = Export-AADProvider
            $ValidJson = Test-SCuBAValidProviderJson -Json $Json | Select-Object -Last 1
            $ValidJson | Should -Be $true
        }

        It "returns valid JSON if Format-RiskyApplications and Format-ThirdPartyServicePrincipals return $null" {
            # Override defaults
            $MockCommandTracker.AddMockCommand("Format-RiskyApplications", { return $null })
            $MockCommandTracker.AddMockCommand("Format-RiskyThirdPartyServicePrincipals", { return $null })

            $Json = Export-AADProvider
            $ValidJson = Test-SCuBAValidProviderJson -Json $Json | Select-Object -Last 1
            $ValidJson | Should -Be $true
        }

        It "returns valid JSON if Format-RiskyApplications and Format-ThirdPartyServicePrincipals both return @($null)" {
            # Override defaults
            $MockCommandTracker.AddMockCommand("Format-RiskyApplications", { return @($null) })
            $MockCommandTracker.AddMockCommand("Format-RiskyThirdPartyServicePrincipals", { return @($null) })

            $Json = Export-AADProvider
            $ValidJson = Test-SCuBAValidProviderJson -Json $Json | Select-Object -Last 1
            $ValidJson | Should -Be $true
        }

        It "sets total_user_count to -1 if Get-MgBetaUserCount fails" {
            # Force TryCommand to catch and return @() for user count retrieval.
            $MockCommandTracker.AddMockCommand("Get-MgBetaUserCount", { throw "Get-MgBetaUserCount failed" })

            try {
                $Json = Export-AADProvider
                $Json = $Json.TrimEnd(",")
                $Json = "{$($Json)}"
                $ParsedJson = ConvertFrom-Json -InputObject $Json

                $ParsedJson.total_user_count | Should -Be -1
            }
            finally {
                # Restore default behavior so this failure-mode mock does not leak into later tests.
                $MockCommandTracker.AddMockCommand("Get-MgBetaUserCount", { return 10 })
            }
        }

        It "includes app_management_policy in the JSON output" {
            $Json = Export-AADProvider
            $Json | Should -Match '"default_app_management_policy":'
            $Json | Should -Match '"app_management_policies":'
        }

        It "exports the normalized B2B policy and its tracked command for GCC" {
            $Json = Export-AADProvider -M365Environment gcc
            $ParsedJson = ConvertFrom-Json -InputObject "{$($Json.TrimEnd(','))}"

            $ParsedJson.b2b_management_policy.Count | Should -Be 1
            $ParsedJson.b2b_management_policy[0].AllowedDomains | Should -Be @('partner.example')
            $ParsedJson.aad_successful_commands | Should -Contain 'Get-AADB2BManagementPolicy'
        }

        It "exports unrestricted GCC High invitations with a successful collection dependency" {
            $MockCommandTracker.AddMockCommand("Get-AADB2BManagementPolicy", {
                return [pscustomobject]@{
                    PolicyId = $null
                    Mode = 'Unrestricted'
                    AllowedDomains = @()
                    BlockedDomains = @()
                }
            })
            try {
                $CallsBefore = @($MockCommandTracker.SuccessfulCommands | Where-Object { $_ -eq 'Get-AADB2BManagementPolicy' }).Count
                $Json = Export-AADProvider -M365Environment gcchigh
                $ParsedJson = ConvertFrom-Json -InputObject "{$($Json.TrimEnd(','))}"

                $ParsedJson.b2b_management_policy.Count | Should -Be 1
                $ParsedJson.b2b_management_policy[0].Mode | Should -Be 'Unrestricted'
                @($MockCommandTracker.SuccessfulCommands | Where-Object { $_ -eq 'Get-AADB2BManagementPolicy' }).Count | Should -Be ($CallsBefore + 1)
            }
            finally {
                $MockCommandTracker.AddMockCommand("Get-AADB2BManagementPolicy", {
                    return [pscustomobject]@{
                        PolicyId = 'test-b2b-policy'
                        Mode = 'AllowList'
                        AllowedDomains = @('partner.example')
                        BlockedDomains = @()
                    }
                })
            }
        }

        It "does not collect B2B policy data in <Environment>" -ForEach @(
            @{ Environment = 'dod' }
        ) {
            $CallsBefore = @($MockCommandTracker.SuccessfulCommands | Where-Object { $_ -eq 'Get-AADB2BManagementPolicy' }).Count
            $Json = Export-AADProvider -M365Environment $Environment
            $ParsedJson = ConvertFrom-Json -InputObject "{$($Json.TrimEnd(','))}"

            $ParsedJson.b2b_management_policy.Count | Should -Be 0
            @($MockCommandTracker.SuccessfulCommands | Where-Object { $_ -eq 'Get-AADB2BManagementPolicy' }).Count | Should -Be $CallsBefore
        }

        It "exports group_members as an empty object when no group membership is read" {
            $Json = Export-AADProvider
            $ParsedJson = ConvertFrom-Json -InputObject "{$($Json.TrimEnd(','))}"

            $ParsedJson.PSObject.Properties.Name | Should -Contain "group_members"
            @($ParsedJson.group_members.PSObject.Properties).Count | Should -Be 0
        }

        It "exports the members of the groups that were read and omits the groups that were not" {
            $MockCommandTracker.AddMockCommand("Get-SignInRiskGroupMembers", {
                return @(
                    [pscustomobject]@{ Id = "group-one"; Resolved = $true; MemberIds = @("user-one", "user-two") },
                    [pscustomobject]@{ Id = "group-single"; Resolved = $true; MemberIds = @("user-three") },
                    [pscustomobject]@{ Id = "group-empty"; Resolved = $true; MemberIds = @() },
                    [pscustomobject]@{ Id = "group-unread"; Resolved = $false; MemberIds = @() }
                )
            })

            try {
                $Json = Export-AADProvider
                $ParsedJson = ConvertFrom-Json -InputObject "{$($Json.TrimEnd(','))}"
                $GroupMembers = $ParsedJson.group_members

                @($GroupMembers.'group-one') | Should -Be @("user-one", "user-two")
                @($GroupMembers.'group-single') | Should -Be @("user-three")
                @($GroupMembers.'group-empty').Count | Should -Be 0
                $GroupMembers.PSObject.Properties.Name | Should -Contain "group-empty"
                $GroupMembers.PSObject.Properties.Name | Should -Not -Contain "group-unread"
            }
            finally {
                $MockCommandTracker.AddMockCommand("Get-SignInRiskGroupMembers", { return @() })
            }
        }
    }
}
AfterAll {
    Remove-Module ExportAADProvider -Force -ErrorAction 'SilentlyContinue'
    Remove-Module CommandTracker -Force -ErrorAction 'SilentlyContinue'
    Remove-Module AADConditionalAccessHelper -Force -ErrorAction 'SilentlyContinue'
}
