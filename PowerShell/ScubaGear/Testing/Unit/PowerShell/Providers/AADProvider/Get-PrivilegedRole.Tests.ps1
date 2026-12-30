$ProviderPath = '../../../../../Modules/Providers'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "$($ProviderPath)/ExportAADProvider.psm1") -Function 'Get-PrivilegedRole' -Force

InModuleScope ExportAADProvider {
    BeforeAll {
        function Get-MgBetaDirectoryRoleTemplate {throw 'this will be mocked'}
        Mock -ModuleName ExportAADProvider Get-MgBetaDirectoryRoleTemplate {}
        function Get-MgBetaPolicyRoleManagementPolicyAssignment {throw 'this will be mocked'}
        Mock -ModuleName ExportAADProvider Get-MgBetaPolicyRoleManagementPolicyAssignment {}
        function Get-MgBetaRoleManagementDirectoryRoleAssignmentScheduleInstance {throw 'this will be mocked'}
        Mock -ModuleName ExportAADProvider Get-MgBetaRoleManagementDirectoryRoleAssignmentScheduleInstance {}
        function Get-MgBetaPolicyRoleManagementPolicyRule {throw 'this will be mocked'}
        Mock -ModuleName ExportAADProvider Get-MgBetaPolicyRoleManagementPolicyRule {}
    }
    Describe -Tag 'AADProvider' -Name "Get-PrivilegedRole" {
        It "With no premimum license, returns a not null PowerShell object" {
            {Get-PrivilegedRole} | Should -Not -BeNullOrEmpty
        }
        It "With premimum license, returns a not null PowerShell object" {
            {Get-PrivilegedRole -TenantHasPremiumLicense} | Should -Not -BeNullOrEmpty
        }

        It "passes M365Environment through to GetConfigurationsForRoles and its Graph calls" {
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly { return @{ Value = @() } }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaDirectoryRoleTemplate' } {
                return @{
                    Value = @(
                        [pscustomobject]@{ DisplayName = 'Global Administrator'; Id = 'role-template-id' }
                        [pscustomobject]@{ DisplayName = 'Not Privileged'; Id = 'other-id' }
                    )
                }
            }
            # Two items so the result stays an array. A one-item result unwraps to a
            # single object, and Get-PrivilegedRole then appends eligible assignments with +=.
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaRoleManagementDirectoryRoleAssignmentScheduleInstance' } {
                return @{ Value = ,@([pscustomobject]@{ RoleDefinitionId = 'role-template-id'; PrincipalId = 'user-1' })
                }
            }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaPolicyRoleManagementPolicyAssignment' } {
                return @{ Value = @([pscustomobject]@{ RoleDefinitionId = 'role-template-id'; PolicyId = 'policy-1' })
                }
            }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaPolicyRoleManagementPolicyRule' } {
                return @{ Value = @([pscustomobject]@{ Id = 'rule-1' }) }
            }

            $Roles = @(Get-PrivilegedRole -TenantHasPremiumLicense $true -M365Environment 'gcc')

            $Roles.DisplayName | Should -Be 'Global Administrator'
            $Roles.Rules.Id | Should -Be 'rule-1'
            $Roles.Rules.RuleSource | Should -Be 'Global Administrator'

            Should -Invoke -ModuleName ExportAADProvider -CommandName Invoke-GraphDirectly -Times 1 -Exactly -ParameterFilter {
                $commandlet -eq 'Get-MgBetaPolicyRoleManagementPolicyAssignment' -and $M365Environment -eq 'gcc'
            }
            Should -Invoke -ModuleName ExportAADProvider -CommandName Invoke-GraphDirectly -Times 1 -Exactly -ParameterFilter {
                $commandlet -eq 'Get-MgBetaPolicyRoleManagementPolicyRule' -and $M365Environment -eq 'gcc' -and $ID -eq 'policy-1'
            }
        }

        It "adds the principal type and group members to role assignments made outside of PIM" {
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly { return @{ Value = @() } }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaDirectoryRoleTemplate' } {
                return @{ Value = @([pscustomobject]@{ DisplayName = 'Global Administrator'; Id = 'role-template-id' }) }
            }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaRoleManagementDirectoryRoleAssignmentScheduleInstance' } {
                return @{ Value = @(
                    [pscustomobject]@{ RoleDefinitionId = 'role-template-id'; PrincipalId = 'user-1'; StartDateTime = $null }
                    [pscustomobject]@{ RoleDefinitionId = 'role-template-id'; PrincipalId = 'group-1'; StartDateTime = $null }
                    [pscustomobject]@{ RoleDefinitionId = 'role-template-id'; PrincipalId = 'group-2'; StartDateTime = $null }
                    [pscustomobject]@{ RoleDefinitionId = 'role-template-id'; PrincipalId = 'user-2'; StartDateTime = '2026-01-01T00:00:00Z' }
                ) }
            }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaDirectoryObject' } {
                $Type = if ($Id -eq 'user-1') { '#microsoft.graph.user' } else { '#microsoft.graph.group' }
                return [pscustomobject]@{ '@odata.type' = $Type; id = $Id }
            }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaGroupMember' -and $Id -eq 'group-1' } {
                return @{ Value = @(
                    [pscustomobject]@{ '@odata.type' = '#microsoft.graph.user'; Id = 'user-3' }
                    [pscustomobject]@{ '@odata.type' = '#microsoft.graph.servicePrincipal'; Id = 'sp-1' }
                ) }
            }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaGroupMember' -and $Id -eq 'group-2' } {
                throw 'Graph failure'
            }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaPolicyRoleManagementPolicyAssignment' } {
                return @{ Value = @([pscustomobject]@{ RoleDefinitionId = 'role-template-id'; PolicyId = 'policy-1' }) }
            }
            Mock -ModuleName ExportAADProvider Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaPolicyRoleManagementPolicyRule' } {
                return @{ Value = @([pscustomobject]@{ Id = 'rule-1' }) }
            }
            Mock -ModuleName ExportAADProvider Write-ScubaLog {}

            $Roles = @(Get-PrivilegedRole -TenantHasPremiumLicense $true -M365Environment 'commercial')
            $Assignments = @($Roles[0].Assignments)

            $User = $Assignments | Where-Object PrincipalId -eq 'user-1'
            $User.PrincipalType | Should -Be 'user'
            $User.GroupMembers | Should -BeNullOrEmpty

            $Group = $Assignments | Where-Object PrincipalId -eq 'group-1'
            $Group.PrincipalType | Should -Be 'group'
            $Group.GroupMembers.Id | Should -Be @('user-3', 'sp-1')
            $Group.GroupMembers.MemberType | Should -Be @('user', 'serviceprincipal')

            # A failed member lookup leaves the members unknown so the assignment is still reported
            $Unreadable = $Assignments | Where-Object PrincipalId -eq 'group-2'
            $Unreadable.PrincipalType | Should -Be 'group'
            $Unreadable.GroupMembers | Should -BeNullOrEmpty

            # Assignments made through PIM have a start date and are not looked up
            $PimAssignment = $Assignments | Where-Object PrincipalId -eq 'user-2'
            $PimAssignment.PSObject.Properties.Name | Should -Not -Contain 'PrincipalType'
            Should -Invoke -ModuleName ExportAADProvider -CommandName Invoke-GraphDirectly -Times 3 -Exactly -ParameterFilter {
                $commandlet -eq 'Get-MgBetaDirectoryObject'
            }
        }
    }
}

AfterAll {    Remove-Module ExportAADProvider -Force -ErrorAction SilentlyContinue
}