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
    }
}

AfterAll {
    Remove-Module ExportAADProvider -Force -ErrorAction SilentlyContinue
}