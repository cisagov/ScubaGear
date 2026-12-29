$ProviderPath = '../../../../../Modules/Providers'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "$($ProviderPath)/ExportAADProvider.psm1") -Function 'LoadObjectDataIntoPrivilegedUserHashtable' -Force

InModuleScope ExportAADProvider {
    Describe -Tag 'LoadObjectDataIntoPrivilegedUserHashtable' -Name 'Not Found' {
        BeforeAll {
        }

        It 'Deleted user triggers Request_ResourceNotFound exception' {
            # Set up the parameters for the test
            $RoleName = "Global Administrator"  # Mock role
            $PrivilegedUsers = @{}  # Empty hashtable for privileged users
            $ObjectId = [Guid]::NewGuid().Guid  # Random GUID for ObjectId
            $TenantHasPremiumLicense = $true
            $M365Environment = "commercial"

            # Simulate the "Request_ResourceNotFound" exception
            Mock Invoke-GraphDirectly {
                throw [System.Exception]::new("Request_ResourceNotFound")
            } -ParameterFilter { $commandlet -eq "Get-MgBetaDirectoryObject" -or $Uri -match "/directoryObjects" } -ModuleName ExportAADProvider

            # Track warnings using Assert-MockCalled further down
            Mock Write-Warning { }

            # Call the function under test
            LoadObjectDataIntoPrivilegedUserHashtable -RoleName $RoleName -PrivilegedUsers $PrivilegedUsers -ObjectId $ObjectId -TenantHasPremiumLicense $TenantHasPremiumLicense -M365Environment $M365Environment

            # Ensure the Write-Warning was called because Get-MgBetaDirectoryObject throws an exception
            Should -Invoke -CommandName Write-Warning -Times 1

            # Check that the function returned early and did not add anything to $PrivilegedUsers
            $PrivilegedUsers.Count | Should -Be 0
        }

        It 'Deleted user triggers REST 404 Not Found exception' {
            $PrivilegedUsers = @{}

            Mock Invoke-GraphDirectly {
                throw [System.Exception]::new("The remote server returned an error: (404) Not Found.")
            } -ParameterFilter { $commandlet -eq "Get-MgBetaDirectoryObject" } -ModuleName ExportAADProvider
            Mock Write-Warning { }

            LoadObjectDataIntoPrivilegedUserHashtable -RoleName "Global Administrator" `
                -PrivilegedUsers $PrivilegedUsers -ObjectId ([Guid]::NewGuid().Guid) `
                -TenantHasPremiumLicense $true -M365Environment "gcc"

            Should -Invoke -CommandName Write-Warning -Times 1
            $PrivilegedUsers.Count | Should -Be 0
        }

        It 'Objecttype is a user' {
            # Set up the parameters for the test
            $RoleName = "Global Administrator"  # Mock role
            $PrivilegedUsers = @{}  # Empty hashtable for privileged users
            $ObjectId = [Guid]::NewGuid().Guid  # Random GUID for ObjectId
            $TenantHasPremiumLicense = $true
            $M365Environment = "commercial"

            Mock Invoke-GraphDirectly {
                return [PSCustomObject]@{
                    "@odata.type" = "#microsoft.graph.user"  # Simulates a user type
                }
            } -ParameterFilter { $commandlet -eq "Get-MgBetaDirectoryObject" -or $Uri -match "/directoryObjects" } -ModuleName ExportAADProvider

            Mock Invoke-GraphDirectly -MockWith {
                param ($Commandlet)
                    switch ($Commandlet) {
                        "Get-MgBetaUser" {
                            [PSCustomObject]@{
                            DisplayName            = "John Doe"
                            OnPremisesImmutableId  = "ABC123"
                            }
                        }
                        default {
                            throw [System.Exception]::new("Unknown Commandlet: $Commandlet")
                        }
                    }
            }

            # Test 1 - Do NOT pass ObjectType
            LoadObjectDataIntoPrivilegedUserHashtable -RoleName $RoleName -PrivilegedUsers $PrivilegedUsers -ObjectId $ObjectId -TenantHasPremiumLicense $TenantHasPremiumLicense -M365Environment $M365Environment
            # Assertions to ensure the user was processed correctly
             $PrivilegedUsers[$ObjectId].id | Should -Be $ObjectId
             $PrivilegedUsers[$ObjectId].DisplayName | Should -Be "John Doe"
             $PrivilegedUsers[$ObjectId].OnPremisesImmutableId | Should -Be "ABC123"
             $PrivilegedUsers[$ObjectId].roles | Should -Contain $RoleName

            # Test 2 - Pass ObjectType
            $PrivilegedUsers = @{}
            $Objecttype = "user"
            LoadObjectDataIntoPrivilegedUserHashtable -Objecttype $Objecttype -RoleName $RoleName -PrivilegedUsers $PrivilegedUsers -ObjectId $ObjectId -TenantHasPremiumLicense $TenantHasPremiumLicense  -M365Environment $M365Environment

            # Assertions to ensure the user was processed correctly
            $PrivilegedUsers[$ObjectId].id | Should -Be $ObjectId
            $PrivilegedUsers[$ObjectId].DisplayName | Should -Be "John Doe"
            $PrivilegedUsers[$ObjectId].OnPremisesImmutableId | Should -Be "ABC123"
            $PrivilegedUsers[$ObjectId].roles | Should -Contain $RoleName
        }

        It 'retains active group members when the PIM eligibility endpoint returns 404' {
            $PrivilegedUsers = @{}
            $GroupMemberId = [Guid]::NewGuid().Guid

            Mock Invoke-GraphDirectly {
                param($Commandlet)
                switch ($Commandlet) {
                    "Get-MgBetaGroupMember" {
                        [pscustomobject]@{ Value = @([pscustomobject]@{
                            Id = $GroupMemberId
                            "@odata.type" = "#microsoft.graph.user"
                        }) }
                    }
                    "Get-MgBetaUser" {
                        [pscustomobject]@{ DisplayName = "Test User"; OnPremisesImmutableId = $null }
                    }
                    "Get-MgBetaIdentityGovernancePrivilegedAccessGroupEligibilityScheduleInstance" {
                        throw [System.Exception]::new("The remote server returned an error: (404) Not Found.")
                    }
                }
            } -ModuleName ExportAADProvider

            LoadObjectDataIntoPrivilegedUserHashtable -Objecttype "group" -RoleName "Global Administrator" `
                -PrivilegedUsers $PrivilegedUsers -ObjectId ([Guid]::NewGuid().Guid) `
                -TenantHasPremiumLicense $true -M365Environment "gcc"

            $PrivilegedUsers.Count | Should -Be 1
            $PrivilegedUsers[$GroupMemberId].roles | Should -Contain "Global Administrator"
        }

        It 'skips the PIM eligibility query for a nested dynamic group and still counts its members' {
            $PrivilegedUsers = @{}
            $TopGroupId = [Guid]::NewGuid().Guid
            $DynamicGroupId = [Guid]::NewGuid().Guid
            $DynamicMemberId = [Guid]::NewGuid().Guid

            Mock Invoke-GraphDirectly {
                param($Commandlet, $Id)
                switch ($Commandlet) {
                    "Get-MgBetaDirectoryObject" {
                        [pscustomobject]@{ "@odata.type" = "#microsoft.graph.group"; GroupTypes = @("DynamicMembership") }
                    }
                    "Get-MgBetaGroupMember" {
                        if ($Id -eq $DynamicGroupId) {
                            [pscustomobject]@{ Value = @([pscustomobject]@{ Id = $DynamicMemberId; "@odata.type" = "#microsoft.graph.user" }) }
                        }
                        else { [pscustomobject]@{ Value = @() } }
                    }
                    "Get-MgBetaUser" { [pscustomobject]@{ DisplayName = "Dynamic Member"; OnPremisesImmutableId = $null } }
                    "Get-MgBetaIdentityGovernancePrivilegedAccessGroupEligibilityScheduleInstance" {
                        if ($Id -eq $DynamicGroupId) { throw [System.Exception]::new("Response status code does not indicate success: BadRequest (Bad Request).") }
                        [pscustomobject]@{ Value = @([pscustomobject]@{ PrincipalId = $DynamicGroupId; AccessId = "member" }) }
                    }
                }
            } -ModuleName ExportAADProvider

            { LoadObjectDataIntoPrivilegedUserHashtable -Objecttype "group" -RoleName "Global Administrator" `
                -PrivilegedUsers $PrivilegedUsers -ObjectId $TopGroupId `
                -TenantHasPremiumLicense $true -M365Environment "commercial" } | Should -Not -Throw

            $PrivilegedUsers[$DynamicMemberId].roles | Should -Contain "Global Administrator"
            Should -Invoke Invoke-GraphDirectly -ModuleName ExportAADProvider -Times 0 -Exactly -ParameterFilter {
                $Commandlet -eq "Get-MgBetaIdentityGovernancePrivilegedAccessGroupEligibilityScheduleInstance" -and $Id -eq $DynamicGroupId
            }
        }

        It 'warns with the group ID and continues when the PIM eligibility query returns BadRequest' {
            $PrivilegedUsers = @{}
            $GroupId = [Guid]::NewGuid().Guid
            $MemberId = [Guid]::NewGuid().Guid

            Mock Invoke-GraphDirectly {
                param($Commandlet)
                switch ($Commandlet) {
                    "Get-MgBetaGroupMember" {
                        [pscustomobject]@{ Value = @([pscustomobject]@{ Id = $MemberId; "@odata.type" = "#microsoft.graph.user" }) }
                    }
                    "Get-MgBetaUser" { [pscustomobject]@{ DisplayName = "Test User"; OnPremisesImmutableId = $null } }
                    "Get-MgBetaIdentityGovernancePrivilegedAccessGroupEligibilityScheduleInstance" {
                        throw [System.Exception]::new("Response status code does not indicate success: BadRequest (Bad Request).")
                    }
                }
            } -ModuleName ExportAADProvider
            Mock Write-Warning { } -ModuleName ExportAADProvider

            { LoadObjectDataIntoPrivilegedUserHashtable -Objecttype "group" -RoleName "Global Administrator" `
                -PrivilegedUsers $PrivilegedUsers -ObjectId $GroupId `
                -TenantHasPremiumLicense $true -M365Environment "commercial" } | Should -Not -Throw

            $PrivilegedUsers[$MemberId].roles | Should -Contain "Global Administrator"
            Should -Invoke Write-Warning -ModuleName ExportAADProvider -Times 1 -Exactly -ParameterFilter { $Message -like "*$GroupId*" }
        }

        It 'still throws for other PIM eligibility errors' {
            Mock Invoke-GraphDirectly {
                param($Commandlet)
                switch ($Commandlet) {
                    "Get-MgBetaGroupMember" { [pscustomobject]@{ Value = @() } }
                    "Get-MgBetaIdentityGovernancePrivilegedAccessGroupEligibilityScheduleInstance" {
                        throw [System.Exception]::new("The remote server returned an error: (403) Forbidden.")
                    }
                }
            } -ModuleName ExportAADProvider

            { LoadObjectDataIntoPrivilegedUserHashtable -Objecttype "group" -RoleName "Global Administrator" `
                -PrivilegedUsers @{} -ObjectId ([Guid]::NewGuid().Guid) `
                -TenantHasPremiumLicense $true -M365Environment "commercial" } | Should -Throw "*403*"
        }

        It 'Objecttype is a group' {
            # Set up the parameters for the test
            $RoleName = "Global Administrator"  # Mock role
            $PrivilegedUsers = @{}  # Empty hashtable for privileged users
            $ObjectId = [Guid]::NewGuid().Guid  # Random GUID for ObjectId, simulating a group ID
            $TenantHasPremiumLicense = $true
            $M365Environment = "commercial"

            Mock Invoke-GraphDirectly {
                return [PSCustomObject]@{
                    "@odata.type" = "#microsoft.graph.group"  # Simulates a group type
                }
            } -ParameterFilter { $commandlet -eq "Get-MgBetaDirectoryObject" -or $Uri -match "/directoryObjects" } -ModuleName ExportAADProvider

            Mock Invoke-GraphDirectly -MockWith {
                param ($Commandlet, $ID)
                    switch ($Commandlet) {
                        "Get-MgBetaUser" {
                            [PSCustomObject]@{
                                DisplayName            = "User $ID"
                                OnPremisesImmutableId  = "ImmutableId-$ID"  # Simulates a user with a unique ID
                            }
                        }
                        "Get-MgBetaGroupMember" {
                           $Value = @(
                                [PSCustomObject]@{
                                    Id = [Guid]::NewGuid().Guid
                                    "@odata.type" = "#microsoft.graph.user"  # First user in the group
                                },
                                [PSCustomObject]@{
                                    Id = [Guid]::NewGuid().Guid
                                    "@odata.type" = "#microsoft.graph.user"  # Second user in the group
                                }
                            )
                            [PSCustomObject]@{
                                Value = $Value
                            }
                        }
                        "Get-MgBetaIdentityGovernancePrivilegedAccessGroupEligibilityScheduleInstance" {
                            # Simulate a PIM eligible group member
                            @(
                                [PSCustomObject]@{
                                    PrincipalId = [Guid]::NewGuid().Guid  # First PIM eligible user
                                    AccessId    = "member"  # Simulates eligible PIM member
                                },
                                [PSCustomObject]@{
                                    PrincipalId = [Guid]::NewGuid().Guid  # Second PIM eligible user
                                    AccessId    = "member"  # Simulates eligible PIM member
                                }
                            )
                        }
                        default {
                            throw [System.Exception]::new("Unknown Commandlet: $Commandlet")
                        }
                    }
            }

            ########## Test 1 - Do NOT pass ObjectType
            LoadObjectDataIntoPrivilegedUserHashtable -RoleName $RoleName -PrivilegedUsers $PrivilegedUsers -ObjectId $ObjectId -TenantHasPremiumLicense $TenantHasPremiumLicense -M365Environment $M365Environment

            # Assertions to ensure the group members were processed correctly
            $PrivilegedUsers.Count | Should -Be 2  # Two users should have been added

            # Ensure both users have their properties set correctly
            foreach ($Key in $PrivilegedUsers.Keys) {
                $PrivilegedUsers[$Key].id | Should -Be $Key
                $PrivilegedUsers[$Key].roles | Should -Contain $RoleName
                $PrivilegedUsers[$Key].DisplayName | Should -Match "User"
                $PrivilegedUsers[$Key].OnPremisesImmutableId | Should -Match "ImmutableId"
            }

            ########## Test 2 - Pass ObjectType
            $PrivilegedUsers = @{}
            $Objecttype = "group"
            LoadObjectDataIntoPrivilegedUserHashtable -Objecttype $Objecttype -RoleName $RoleName -PrivilegedUsers $PrivilegedUsers -ObjectId $ObjectId -TenantHasPremiumLicense $TenantHasPremiumLicense -M365Environment $M365Environment

            # Assertions to ensure the group members were processed correctly
            $PrivilegedUsers.Count | Should -Be 2  # Two users should have been added

            # Ensure both users have their properties set correctly
            foreach ($Key in $PrivilegedUsers.Keys) {
                $PrivilegedUsers[$Key].id | Should -Be $Key
                $PrivilegedUsers[$Key].roles | Should -Contain $RoleName
                $PrivilegedUsers[$Key].DisplayName | Should -Match "User"
                $PrivilegedUsers[$Key].OnPremisesImmutableId | Should -Match "ImmutableId"
            }

            ########## Test 3 - Trigger recursion by mocking Invoke-GraphDirectly to return some users
            $PrivilegedUsers = @{}
            $Objecttype = "group"

            LoadObjectDataIntoPrivilegedUserHashtable -Objecttype $Objecttype -RoleName $RoleName -PrivilegedUsers $PrivilegedUsers -ObjectId $ObjectId -TenantHasPremiumLicense $TenantHasPremiumLicense -M365Environment $M365Environment
            LoadObjectDataIntoPrivilegedUserHashtable -Objecttype $Objecttype -RoleName $RoleName -PrivilegedUsers $PrivilegedUsers -ObjectId $ObjectId -TenantHasPremiumLicense $TenantHasPremiumLicense -M365Environment $M365Environment
            LoadObjectDataIntoPrivilegedUserHashtable -Objecttype $Objecttype -RoleName $RoleName -PrivilegedUsers $PrivilegedUsers -ObjectId $ObjectId -TenantHasPremiumLicense $TenantHasPremiumLicense -M365Environment $M365Environment

            # Two group members that each trigger the recursion 2 levels deep = 2 + 2 + 2 = 6
            $PrivilegedUsers.Count | Should -Be 6

            # Ensure all users have their properties set correctly
            foreach ($Key in $PrivilegedUsers.Keys) {
                $PrivilegedUsers[$Key].id | Should -Be $Key
                $PrivilegedUsers[$Key].roles | Should -Contain $RoleName
                $PrivilegedUsers[$Key].DisplayName | Should -Match "User"
                $PrivilegedUsers[$Key].OnPremisesImmutableId | Should -Match "ImmutableId"
            }
        }
    }
}

AfterAll {
    Remove-Module ExportAADProvider -Force -ErrorAction SilentlyContinue
}