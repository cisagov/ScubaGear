$ModulesPath = "../../../../../../Modules"
$AADGroupMembershipHelper = "$($ModulesPath)/Providers/ProviderHelpers/AADGroupMembershipHelper.psm1"
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath $AADGroupMembershipHelper) -Force

InModuleScope AADGroupMembershipHelper {
    Describe -Tag 'AADGroupMembershipHelper' -Name 'Get-GroupUserMemberId' {
        BeforeAll {
            # Maps a group ID to the members that Graph returns for it
            $script:GroupData = @{}
            Mock Invoke-GraphDirectly {
                $Members = $script:GroupData[$ID]
                if ($null -eq $Members) {
                    throw "Group $ID was not found"
                }
                [PSCustomObject]@{ Value = @($Members) }
            } -ModuleName AADGroupMembershipHelper

            function New-Member {
                param ($Id, $Type = "user")
                [PSCustomObject]@{ Id = $Id; "@odata.type" = "#microsoft.graph.$Type" }
            }
        }

        It 'returns the users that are members of the group' {
            $script:GroupData = @{ "g1" = @((New-Member "u1"), (New-Member "u2")) }
            Get-GroupUserMemberId -GroupId "g1" -M365Environment "commercial" | Should -Be @("u1", "u2")
        }

        It 'returns an empty list for a group without members' {
            $script:GroupData = @{ "g1" = @() }
            $Result = @(Get-GroupUserMemberId -GroupId "g1" -M365Environment "commercial")
            $Result.Count | Should -Be 0
        }

        It 'ignores members that are not users' {
            $script:GroupData = @{ "g1" = @((New-Member "u1"), (New-Member "sp1" "servicePrincipal"), (New-Member "d1" "device")) }
            Get-GroupUserMemberId -GroupId "g1" -M365Environment "commercial" | Should -Be @("u1")
        }

        It 'includes the users of nested groups without duplicates' {
            $script:GroupData = @{
                "g1" = @((New-Member "u1"), (New-Member "g2" "group"))
                "g2" = @((New-Member "u1"), (New-Member "u2"), (New-Member "g3" "group"))
                "g3" = @((New-Member "u3"))
            }
            $Result = @(Get-GroupUserMemberId -GroupId "g1" -M365Environment "commercial")
            $Result | Should -Be @("u1", "u2", "u3")
        }

        It 'stops at circular group nesting' {
            $script:GroupData = @{
                "g1" = @((New-Member "u1"), (New-Member "g2" "group"))
                "g2" = @((New-Member "u2"), (New-Member "g1" "group"))
            }
            $Result = @(Get-GroupUserMemberId -GroupId "g1" -M365Environment "commercial")
            $Result | Should -Be @("u1", "u2")
        }

        It 'throws if a nested group cannot be read' {
            $script:GroupData = @{ "g1" = @((New-Member "u1"), (New-Member "missing" "group")) }
            { Get-GroupUserMemberId -GroupId "g1" -M365Environment "commercial" } | Should -Throw "*missing was not found*"
        }
    }

    Describe -Tag 'AADGroupMembershipHelper' -Name 'Get-RiskPolicyGroupMembers' {
        BeforeAll {
            $script:GroupData = @{}
            Mock Invoke-GraphDirectly {
                $Members = $script:GroupData[$ID]
                if ($null -eq $Members) {
                    throw "Group $ID was not found"
                }
                [PSCustomObject]@{ Value = @($Members) }
            } -ModuleName AADGroupMembershipHelper
            Mock Write-Warning {} -ModuleName AADGroupMembershipHelper

            function New-Policy {
                param ($State = "enabled", $SignInRisk = @("high", "medium"), $UserRisk = @(), $IncludeGroups = @(), $ExcludeGroups = @())
                [PSCustomObject]@{
                    State      = $State
                    Conditions = [PSCustomObject]@{
                        SignInRiskLevels = $SignInRisk
                        UserRiskLevels   = $UserRisk
                        Users            = [PSCustomObject]@{ IncludeGroups = $IncludeGroups; ExcludeGroups = $ExcludeGroups }
                    }
                }
            }
        }

        It 'reads the included and excluded groups of enabled sign-in risk and user risk policies once' {
            $script:GroupData = @{
                "g1" = @([PSCustomObject]@{ Id = "u1"; "@odata.type" = "#microsoft.graph.user" })
                "g2" = @([PSCustomObject]@{ Id = "u2"; "@odata.type" = "#microsoft.graph.user" })
            }
            $Policies = @(
                (New-Policy -ExcludeGroups @("g1")),
                (New-Policy -SignInRisk @() -UserRisk @("high", "medium") -IncludeGroups @("g1", "g2"))
            )

            $Result = @(Get-RiskPolicyGroupMembers -Policies $Policies -M365Environment "commercial")

            $Result.Count | Should -Be 2
            ($Result | Where-Object Id -eq "g1").MemberIds | Should -Be @("u1")
            ($Result | Where-Object Id -eq "g2").MemberIds | Should -Be @("u2")
            $Result.Resolved | Should -Not -Contain $false
        }

        It 'ignores policies that are not enabled or have no risk condition' {
            $script:GroupData = @{ "g1" = @() }
            $Policies = @(
                (New-Policy -State "disabled" -ExcludeGroups @("g1")),
                (New-Policy -State "enabledForReportingButNotEnforced" -ExcludeGroups @("g1")),
                (New-Policy -SignInRisk @() -ExcludeGroups @("g1")),
                (New-Policy -SignInRisk $null -UserRisk $null -ExcludeGroups @("g1"))
            )

            $Result = @(Get-RiskPolicyGroupMembers -Policies $Policies -M365Environment "commercial")
            $Result.Count | Should -Be 0
        }

        It 'returns a group that cannot be read as not resolved and continues' {
            $script:GroupData = @{ "g2" = @([PSCustomObject]@{ Id = "u2"; "@odata.type" = "#microsoft.graph.user" }) }
            $Policies = @(New-Policy -ExcludeGroups @("g1", "g2"))

            $Result = @(Get-RiskPolicyGroupMembers -Policies $Policies -M365Environment "commercial")

            $Result.Count | Should -Be 2
            ($Result | Where-Object Id -eq "g1").Resolved | Should -BeFalse
            ($Result | Where-Object Id -eq "g2").Resolved | Should -BeTrue
            ($Result | Where-Object Id -eq "g2").MemberIds | Should -Be @("u2")
            Should -Invoke -CommandName Write-Warning -Times 1 -ModuleName AADGroupMembershipHelper
        }

        It 'reads the additional groups even when no risk policy references them' {
            $script:GroupData = @{
                "g1" = @([PSCustomObject]@{ Id = "u1"; "@odata.type" = "#microsoft.graph.user" })
                "g3" = @([PSCustomObject]@{ Id = "u3"; "@odata.type" = "#microsoft.graph.user" })
            }
            $Policies = @(New-Policy -ExcludeGroups @("g1"))

            $Result = @(Get-RiskPolicyGroupMembers -Policies $Policies -M365Environment "commercial" -AdditionalGroupIds @("g1", "g3"))

            $Result.Count | Should -Be 2
            ($Result | Where-Object Id -eq "g3").MemberIds | Should -Be @("u3")
        }

        It 'returns an additional group that cannot be read as not resolved' {
            $script:GroupData = @{}

            $Result = @(Get-RiskPolicyGroupMembers -Policies @() -M365Environment "commercial" -AdditionalGroupIds @("g9"))

            $Result.Count | Should -Be 1
            $Result[0].Resolved | Should -BeFalse
        }

        It 'returns nothing when no policies are provided' {
            $Result = @(Get-RiskPolicyGroupMembers -Policies @() -M365Environment "commercial")
            $Result.Count | Should -Be 0
        }
    }
}

AfterAll {
    Remove-Module AADGroupMembershipHelper -Force -ErrorAction 'SilentlyContinue'
}
