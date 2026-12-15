BeforeDiscovery {
    $HelperPath = Join-Path $PSScriptRoot '..\..\..\..\..\Modules\Providers\ProviderHelpers\AADB2BPolicyHelper.psm1'
    Import-Module $HelperPath -Force
    Import-Module (Join-Path (Split-Path $HelperPath) 'CommandTracker.psm1') -Force
}

InModuleScope CommandTracker {
    Describe 'B2B collection failure tracking' {
        It 'marks the helper unsuccessful when collection or parsing throws' {
            Mock Get-AADB2BManagementPolicy { throw 'B2B restrictions could not be established.' }
            $Tracker = Get-CommandTracker

            $Result = @($Tracker.TryCommand('Get-AADB2BManagementPolicy', @{ M365Environment = 'commercial' }))

            $Result.Count | Should -Be 0
            $Tracker.GetSuccessfulCommands() | Should -Not -Contain 'Get-AADB2BManagementPolicy'
            $Tracker.GetUnSuccessfulCommands() | Should -Contain 'Get-AADB2BManagementPolicy'
        }
    }
}

InModuleScope AADB2BPolicyHelper {
    Describe 'Get-AADB2BManagementPolicy' {
        BeforeEach {
            $script:Policies = @(
                [pscustomobject]@{
                    id = 'active-policy'
                    displayName = 'B2BManagementPolicy'
                    isOrganizationDefault = $true
                    definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{"AllowedDomains":["partner.example"]}}}')
                }
            )
            Mock Invoke-GraphDirectly { [pscustomobject]@{ value = $script:Policies } }
        }

        It 'reads the legacy endpoint and selects only the active named B2B policy' {
            $script:Policies += [pscustomobject]@{
                Id = 'inactive-policy'
                DisplayName = 'B2BManagementPolicy'
                IsOrganizationDefault = $false
                Definition = @('{invalid')
            }
            $script:Policies += [pscustomobject]@{
                Id = 'other-policy'
                DisplayName = 'OtherPolicy'
                IsOrganizationDefault = $true
                Definition = @('{invalid')
            }

            $Result = Get-AADB2BManagementPolicy -M365Environment gcc

            $Result.PolicyId | Should -Be 'active-policy'
            $Result.Mode | Should -Be 'AllowList'
            $Result.AllowedDomains | Should -Be @('partner.example')
            $Result.BlockedDomains.Count | Should -Be 0
            Should -Invoke Invoke-GraphDirectly -Times 1 -Exactly -ParameterFilter {
                $Uri -eq '/beta/legacy/policies' -and $Method -eq 'GET'
            }
        }

        It 'supports the documented definition property and a block-list-only configuration' {
            $script:Policies[0].Definition = @('{"B2BManagementPolicy":{"invitationsAllowedAndBlocked":{"AllowedDomains":[],"BlockedDomains":["blocked.example"]}}}')

            $Result = Get-AADB2BManagementPolicy -M365Environment commercial

            $Result.Mode | Should -Be 'BlockList'
            $Result.AllowedDomains.Count | Should -Be 0
            $Result.BlockedDomains | Should -Be @('blocked.example')
        }

        It 'rejects malformed or ambiguous definitions: <Name>' -ForEach @(
            @{ Name = 'invalid JSON'; Definition = @('{invalid') }
            @{ Name = 'missing definition'; Definition = @() }
            @{ Name = 'multiple definitions'; Definition = @('{}', '{}') }
            @{ Name = 'wrong root'; Definition = @('{"OtherPolicy":{}}') }
            @{ Name = 'missing restrictions'; Definition = @('{"B2BManagementPolicy":{"Version":1}}') }
            @{ Name = 'both restriction properties'; Definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{},"invitationsAllowedAndBlocked":{}}}') }
            @{ Name = 'both lists'; Definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{"AllowedDomains":["partner.example"],"BlockedDomains":["blocked.example"]}}}') }
            @{ Name = 'neither list'; Definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{}}}') }
            @{ Name = 'empty allow list'; Definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{"AllowedDomains":[]}}}') }
            @{ Name = 'string instead of array'; Definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{"AllowedDomains":"partner.example"}}}') }
            @{ Name = 'wildcard domain'; Definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{"AllowedDomains":["*"]}}}') }
            @{ Name = 'blank domain'; Definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{"AllowedDomains":[""]}}}') }
            @{ Name = 'null domain'; Definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{"AllowedDomains":[null]}}}') }
            @{ Name = 'HTML in domain'; Definition = @('{"B2BManagementPolicy":{"InvitationsAllowedAndBlockedDomainsPolicy":{"AllowedDomains":["<script>.example"]}}}') }
        ) {
            $script:Policies[0].Definition = $Definition
            { Get-AADB2BManagementPolicy -M365Environment commercial } | Should -Throw
        }

        It 'represents a successfully retrieved empty collection as unrestricted in <Environment>' -ForEach @(
            @{ Environment = 'commercial' }
            @{ Environment = 'gcc' }
            @{ Environment = 'gcchigh' }
        ) {
            $script:Policies = @()
            $Result = Get-AADB2BManagementPolicy -M365Environment $Environment

            $Result.Mode | Should -Be 'Unrestricted'
            $Result.PolicyId | Should -BeNullOrEmpty
            $Result.AllowedDomains.Count | Should -Be 0
            $Result.BlockedDomains.Count | Should -Be 0
        }

        It 'does not treat an unrelated default policy as B2B configuration' {
            $script:Policies[0].DisplayName = 'OtherPolicy'
            { Get-AADB2BManagementPolicy -M365Environment commercial } | Should -Throw '*found 0*'
        }

        It 'rejects multiple organization-default policies' {
            $script:Policies += $script:Policies[0]
            { Get-AADB2BManagementPolicy -M365Environment commercial } | Should -Throw '*found 2*'
        }

        It 'does not coerce the string false to an active policy' {
            $script:Policies[0].IsOrganizationDefault = 'false'
            { Get-AADB2BManagementPolicy -M365Environment commercial } | Should -Throw '*found 0*'
        }

        It 'rejects a response without a collection wrapper' {
            Mock Invoke-GraphDirectly { [pscustomobject]@{} }
            { Get-AADB2BManagementPolicy -M365Environment commercial } | Should -Throw '*Value array*'
        }

        It 'does not interpret a null collection as unrestricted' {
            Mock Invoke-GraphDirectly { [pscustomobject]@{ value = $null } }
            { Get-AADB2BManagementPolicy -M365Environment gcchigh } | Should -Throw '*Value array*'
        }

        It 'propagates collection failures to the command tracker without a fallback request' {
            Mock Invoke-GraphDirectly { throw '403 Forbidden' }
            { Get-AADB2BManagementPolicy -M365Environment gcc } | Should -Throw '*403 Forbidden*'
            Should -Invoke Invoke-GraphDirectly -Times 1 -Exactly
        }

        It 'does not request an unsupported cloud' {
            { Get-AADB2BManagementPolicy -M365Environment dod } | Should -Throw
            Should -Invoke Invoke-GraphDirectly -Times 0 -Exactly
        }
    }
}
