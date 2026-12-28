$ModulesPath = "../../../../../../Modules"
$LicenseHelper = "$($ModulesPath)/Providers/ProviderHelpers/LicenseHelper.psm1"
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath $LicenseHelper) -Force

InModuleScope LicenseHelper {
    Describe -Tag 'LicenseHelper' -Name 'Get-P2LicenseCoverage' {
        BeforeAll {
            # The enabled member count, and the users Graph lists for the P2 SKU filter
            $script:EnabledMembers = 28
            $script:LicensedUsers = @()
            $script:Requests = @()
            Mock Invoke-GraphDirectly {
                $script:Requests += [PSCustomObject]@{ Uri = $Uri; Headers = $Headers }
                if ($Uri -like '/beta/users/$count*') { return $script:EnabledMembers }
                return [PSCustomObject]@{ value = $script:LicensedUsers }
            } -ModuleName LicenseHelper

            function New-Sku {
                param ($Id, $Plan = "AAD_PREMIUM_P2", $Status = "Enabled", $Provisioning = "Success", $PlanId = "plan-$Id")
                [PSCustomObject]@{
                    SkuId            = $Id
                    CapabilityStatus = $Status
                    ServicePlans     = @([PSCustomObject]@{ ServicePlanId = $PlanId; ServicePlanName = $Plan; ProvisioningStatus = $Provisioning })
                }
            }

            function New-User {
                param ([object[]]$Licenses)
                [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); assignedLicenses = $Licenses }
            }

            function New-License {
                param ($SkuId, $DisabledPlans = @())
                [PSCustomObject]@{ skuId = $SkuId; disabledPlans = $DisabledPlans }
            }
        }

        BeforeEach {
            $script:Requests = @()
            $script:LicensedUsers = @()
        }

        It 'counts enabled member users and the ones holding a SKU that includes P2' {
            $script:LicensedUsers = 1..12 | ForEach-Object { New-User @(New-License "sku-p2") }
            $Result = Get-P2LicenseCoverage -SubscribedSku @((New-Sku "sku-p2"), (New-Sku "sku-other" -Plan "EXCHANGE_S_ENTERPRISE"))

            $Result.EnabledMemberUsers | Should -Be 28
            $Result.P2LicensedEnabledMemberUsers | Should -Be 12
            $Result.P2SkuCount | Should -Be 1
        }

        It 'does not count a user whose P2 service plan is disabled on the license' {
            $script:LicensedUsers = @(
                (New-User @(New-License "sku-p2")),
                (New-User @(New-License "sku-p2" -DisabledPlans @("plan-sku-p2"))),
                (New-User @(New-License "sku-p2" -DisabledPlans @("some-other-plan")))
            )
            $Result = Get-P2LicenseCoverage -SubscribedSku @(New-Sku "sku-p2")

            $Result.P2LicensedEnabledMemberUsers | Should -Be 2
        }

        It 'counts a user once when any of their P2 licenses has the plan enabled' {
            $script:LicensedUsers = @(
                (New-User @((New-License "sku-p2" -DisabledPlans @("plan-sku-p2")), (New-License "sku-p2-b"))),
                (New-User @((New-License "sku-p2"), (New-License "sku-p2-b"))),
                (New-User @((New-License "sku-p2" -DisabledPlans @("plan-sku-p2")), (New-License "sku-p2-b" -DisabledPlans @("plan-sku-p2-b"))))
            )
            $Result = Get-P2LicenseCoverage -SubscribedSku @((New-Sku "sku-p2"), (New-Sku "sku-p2-b"))

            $Result.P2LicensedEnabledMemberUsers | Should -Be 2
        }

        It 'ignores licenses for SKUs that do not include P2' {
            $script:LicensedUsers = @(
                (New-User @((New-License "sku-other"), (New-License "sku-p2" -DisabledPlans @("plan-sku-p2"))))
            )
            $Result = Get-P2LicenseCoverage -SubscribedSku @((New-Sku "sku-p2"), (New-Sku "sku-other" -Plan "EXCHANGE_S_ENTERPRISE"))

            $Result.P2LicensedEnabledMemberUsers | Should -Be 0
        }

        It 'only counts member users with enabled accounts, and licenses from the P2 SKUs' {
            $null = Get-P2LicenseCoverage -SubscribedSku @((New-Sku "sku-p2"), (New-Sku "sku-p2-b"))

            $Requests = @($script:Requests | ForEach-Object { [uri]::UnescapeDataString($_.Uri) })
            $Requests.Count | Should -Be 2
            $Requests[0] | Should -BeLike "*userType eq 'Member' and accountEnabled eq true"
            $Requests[1] | Should -BeLike "*userType eq 'Member' and accountEnabled eq true and (assignedLicenses/any(s:s/skuId eq sku-p2) or assignedLicenses/any(s:s/skuId eq sku-p2-b))"
        }

        It 'requests an advanced count and an advanced user listing with the assigned licenses' {
            $null = Get-P2LicenseCoverage -SubscribedSku @(New-Sku "sku-p2")
            $script:Requests[0].Uri | Should -BeLike '/beta/users/$count?$filter=*'
            $script:Requests[1].Uri | Should -BeLike '/beta/users?$select=id,assignedLicenses&$top=999&$count=true&$filter=*'
            $script:Requests | ForEach-Object { $_.Headers.ConsistencyLevel | Should -Be "eventual" }
        }

        It 'ignores SKUs that are not enabled or whose P2 plan is not provisioned' {
            $Skus = @(
                (New-Sku "suspended" -Status "Suspended"),
                (New-Sku "deleted" -Status "Deleted"),
                (New-Sku "pending" -Provisioning "PendingInput"),
                (New-Sku "good")
            )
            $Result = Get-P2LicenseCoverage -SubscribedSku $Skus

            $Result.P2SkuCount | Should -Be 1
            [uri]::UnescapeDataString($script:Requests[1].Uri) | Should -BeLike "*(assignedLicenses/any(s:s/skuId eq good))"
        }

        It 'reports no licensed users without asking Graph for licenses when no SKU includes P2' {
            $Result = Get-P2LicenseCoverage -SubscribedSku @(New-Sku "sku-other" -Plan "EXCHANGE_S_ENTERPRISE")

            $Result.EnabledMemberUsers | Should -Be 28
            $Result.P2LicensedEnabledMemberUsers | Should -Be 0
            $Result.P2SkuCount | Should -Be 0
            $script:Requests.Count | Should -Be 1
        }

        It 'handles a tenant with a single SKU returned as an object' {
            $Result = Get-P2LicenseCoverage -SubscribedSku (New-Sku "sku-p2")
            $Result.P2SkuCount | Should -Be 1
        }

        It 'handles a tenant with no SKUs' {
            $Result = Get-P2LicenseCoverage -SubscribedSku @()
            $Result.P2LicensedEnabledMemberUsers | Should -Be 0
        }

        It 'throws when more SKUs include P2 than the request can carry' {
            $Skus = 1..26 | ForEach-Object { New-Sku "sku-$_" }
            { Get-P2LicenseCoverage -SubscribedSku $Skus } | Should -Throw "*more than the 25 supported*"
            $script:Requests.Count | Should -Be 0
        }

        It 'throws when Graph does not return a count' {
            Mock Invoke-GraphDirectly { return "not a number" } -ModuleName LicenseHelper
            { Get-P2LicenseCoverage -SubscribedSku @(New-Sku "sku-p2") } | Should -Throw "*Unexpected response*"
        }

        It 'throws when Graph does not return a user list' {
            Mock Invoke-GraphDirectly {
                if ($Uri -like '/beta/users/$count*') { return 28 }
                return "not a list"
            } -ModuleName LicenseHelper
            { Get-P2LicenseCoverage -SubscribedSku @(New-Sku "sku-p2") } | Should -Throw "*Unexpected response listing users*"
        }
    }
}

AfterAll {
    Remove-Module LicenseHelper -Force -ErrorAction 'SilentlyContinue'
}
