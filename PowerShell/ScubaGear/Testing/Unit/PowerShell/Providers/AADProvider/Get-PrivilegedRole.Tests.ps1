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

        Describe -Tag 'AADProvider' -Name 'PIM group membership evidence' {
            BeforeEach {
                $script:Roles = @([pscustomobject]@{
                    DisplayName = 'Global Administrator'
                    RoleTemplateId = 'role-1'
                    Assignments = @([pscustomobject]@{ PrincipalId = 'group-1'; EndDateTime = $null })
                })
                $script:Assignments = @([pscustomobject]@{ PrincipalId = 'group-1'; RoleDefinitionId = 'role-1' })
                Mock Invoke-GraphDirectly { @{ Value = @() } }
                Mock Invoke-GraphDirectly -ParameterFilter { $commandlet -eq 'Get-MgBetaIdentityGovernancePrivilegedAccessGroup' } {
                    @{ Value = @([pscustomobject]@{ Id = 'group-1' }) }
                }
                Mock Invoke-GraphBatchRequest -ParameterFilter { $UrlScript.ToString() -like '*/groups/*' } {
                    @{ 'group-1' = @{ status = 200; body = @{ displayName = 'GRPerm'; isAssignableToRole = $true } } }
                }
                Mock Invoke-GraphBatchRequest -ParameterFilter { $UrlScript.ToString() -like '*roleManagementPolicyAssignments*' } {
                    @{ 'group-1' = @{ status = 200; body = @{ value = @(@{ policyId = 'policy-1' }) } } }
                }
                Mock Invoke-GraphBatchRequest -ParameterFilter { $UrlScript.ToString() -like '*roleManagementPolicies/*/rules*' } {
                    @{ 'policy-1' = @{ status = 200; body = @{ value = @(@{ id = 'Expiration_Admin_Assignment'; isExpirationRequired = $true }) } } }
                }
            }

            It 'exports normalized membership evidence once per group and preserves policy rules' {
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/members' } {
                    @{ Value = @(@{ id = 'user-1'; '@odata.type' = '#microsoft.graph.user' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/assignmentScheduleInstances?*' } {
                    @{ Value = @(@{ principalId = 'user-1'; assignmentType = 'activated'; accessId = 'member'; endDateTime = '2026-12-17T22:00:00Z' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/eligibilityScheduleInstances?*' } {
                    @{ Value = @(@{ principalId = 'user-1'; accessId = 'member' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/directoryObjects/getByIds' } {
                    @{ value = @(@{ id = 'user-1'; '@odata.type' = '#microsoft.graph.user' }) }
                }
                GetConfigurationsForPimGroups -PrivilegedRoleArray $script:Roles -AllRoleAssignments ($script:Assignments + $script:Assignments) -M365Environment gcc

                $script:Roles[0].PimGroups.Count | Should -Be 1
                $script:Roles[0].PimGroups[0].IsAssignableToRole | Should -BeTrue
                $script:Roles[0].PimGroups[0].Members[0].Id | Should -Be 'user-1'
                $script:Roles[0].PimGroups[0].ActiveAssignments[0].AssignmentType | Should -Be 'activated'
                $script:Roles[0].PimGroups[0].EligibleAssignments[0].PrincipalId | Should -Be 'user-1'
                $script:Roles[0].PimGroups[0].EligibleAssignments[0].PrincipalType | Should -Be 'user'
                $script:Roles[0].PimGroups[0].NestedGroups.Count | Should -Be 0
                $script:Roles[0].Rules[0].RuleSource | Should -Be 'GRPerm'
                Should -Invoke Invoke-GraphDirectly -Times 3 -Exactly -ParameterFilter { $Uri -like '*group-1*' }
                Should -Invoke Invoke-GraphDirectly -Times 1 -Exactly -ParameterFilter {
                    $Uri -like '*eligibilityScheduleInstances?*' -and $Uri -notmatch ' '
                }
            }

            It 'collects vetting evidence for a group nested as an eligible member' {
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/groups/group-1/members' } { @{ Value = @() } }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/eligibilityScheduleInstances?*' } {
                    @{ Value = @(@{ principalId = 'nested-1'; accessId = 'member'; memberType = 'direct' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/directoryObjects/getByIds' } {
                    @{ value = @(@{ id = 'nested-1'; '@odata.type' = '#microsoft.graph.group' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/groups/nested-1?*' } {
                    @{ id = 'nested-1'; displayName = 'NestedGroup'; isAssignableToRole = $true }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/groups/nested-1/members*' } {
                    @{ Value = @(@{ id = 'user-2'; '@odata.type' = '#microsoft.graph.user' }) }
                }
                GetConfigurationsForPimGroups -PrivilegedRoleArray $script:Roles -AllRoleAssignments $script:Assignments -M365Environment commercial

                $Eligible = $script:Roles[0].PimGroups[0].EligibleAssignments
                $Eligible[0].PrincipalType | Should -Be 'group'
                $Nested = $script:Roles[0].PimGroups[0].NestedGroups
                $Nested.Count | Should -Be 1
                $Nested[0].Id | Should -Be 'nested-1'
                $Nested[0].IsAssignableToRole | Should -BeTrue
                $Nested[0].IsDynamic | Should -BeFalse
                $Nested[0].Members[0].Id | Should -Be 'user-2'
                $Nested[0].EligibleAssignments.Count | Should -Be 0
            }

            It 'flags a nested dynamic membership group' {
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/groups/group-1/members' } { @{ Value = @() } }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/eligibilityScheduleInstances?*' } {
                    @{ Value = @(@{ principalId = 'nested-1'; accessId = 'member'; memberType = 'direct' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/directoryObjects/getByIds' } {
                    @{ value = @(@{ id = 'nested-1'; '@odata.type' = '#microsoft.graph.group' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/groups/nested-1?*' } {
                    @{ id = 'nested-1'; displayName = 'DynamicGroup'; isAssignableToRole = $null; groupTypes = @('DynamicMembership') }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/groups/nested-1/members*' } {
                    @{ Value = @(@{ id = 'user-2'; '@odata.type' = '#microsoft.graph.user' }) }
                }
                GetConfigurationsForPimGroups -PrivilegedRoleArray $script:Roles -AllRoleAssignments $script:Assignments -M365Environment commercial

                $Nested = $script:Roles[0].PimGroups[0].NestedGroups
                $Nested[0].IsDynamic | Should -BeTrue
                $Nested[0].IsAssignableToRole | Should -Not -BeTrue
                Should -Invoke Invoke-GraphDirectly -Times 0 -Exactly -ParameterFilter {
                    $Uri -like '*eligibilityScheduleInstances?*' -and $Uri -like '*nested-1*'
                }
            }

            It 'leaves a nested group unvetted when its evidence cannot be read' {
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/groups/group-1/members' } { @{ Value = @() } }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/eligibilityScheduleInstances?*' } {
                    @{ Value = @(@{ principalId = 'nested-1'; accessId = 'member'; memberType = 'direct' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/directoryObjects/getByIds' } {
                    @{ value = @(@{ id = 'nested-1'; '@odata.type' = '#microsoft.graph.group' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/groups/nested-1?*' } { throw 'nested-read-denied' }
                { GetConfigurationsForPimGroups -PrivilegedRoleArray $script:Roles -AllRoleAssignments $script:Assignments -M365Environment commercial } |
                    Should -Not -Throw
                $script:Roles[0].PimGroups[0].NestedGroups.Count | Should -Be 0
                $script:Roles[0].PimGroups[0].EligibleAssignments[0].PrincipalType | Should -Be 'group'
            }

            It 'marks eligible principals that cannot be resolved as unknown' {
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/groups/group-1/members' } { @{ Value = @() } }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/eligibilityScheduleInstances?*' } {
                    @{ Value = @(@{ principalId = 'missing-1'; accessId = 'member'; memberType = 'direct' }) }
                }
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/directoryObjects/getByIds' } { @{ value = @() } }
                GetConfigurationsForPimGroups -PrivilegedRoleArray $script:Roles -AllRoleAssignments $script:Assignments -M365Environment commercial
                $script:Roles[0].PimGroups[0].EligibleAssignments[0].PrincipalType | Should -Be 'unknown'
            }

            It 'exports empty membership collections without mistaking them for missing data' {
                GetConfigurationsForPimGroups -PrivilegedRoleArray $script:Roles -AllRoleAssignments $script:Assignments -M365Environment commercial
                $script:Roles[0].PimGroups[0].Members.Count | Should -Be 0
                $script:Roles[0].PimGroups[0].ActiveAssignments.Count | Should -Be 0
                $script:Roles[0].PimGroups[0].EligibleAssignments.Count | Should -Be 0
            }

            It 'does not collect membership evidence for time-limited active role assignments' {
                $script:Roles[0].Assignments[0].EndDateTime = '2027-01-01T00:00:00Z'
                GetConfigurationsForPimGroups -PrivilegedRoleArray $script:Roles -AllRoleAssignments $script:Assignments -M365Environment commercial
                $script:Roles[0].PimGroups | Should -BeNullOrEmpty
                Should -Invoke Invoke-GraphDirectly -Times 0 -Exactly -ParameterFilter { $Uri -like '*group-1*' }
            }

            It 'propagates failed membership reads rather than granting an exemption' {
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/members' } { throw 'membership-read-denied' }
                { GetConfigurationsForPimGroups -PrivilegedRoleArray $script:Roles -AllRoleAssignments $script:Assignments -M365Environment commercial } |
                    Should -Throw '*membership-read-denied*'
                $script:Roles[0].PimGroups | Should -BeNullOrEmpty
            }

            It 'rejects a response missing the membership collection' {
                Mock Invoke-GraphDirectly -ParameterFilter { $Uri -like '*/members' } { @{} }
                { GetConfigurationsForPimGroups -PrivilegedRoleArray $script:Roles -AllRoleAssignments $script:Assignments -M365Environment commercial } |
                    Should -Throw '*Missing membership data*'
            }
        }
    }
}

AfterAll {
    Remove-Module ExportAADProvider -Force -ErrorAction SilentlyContinue
}