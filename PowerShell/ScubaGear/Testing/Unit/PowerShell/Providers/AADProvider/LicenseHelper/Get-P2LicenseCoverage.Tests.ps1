$ModulesPath = "../../../../../../Modules"
$LicenseHelper = "$($ModulesPath)/Providers/ProviderHelpers/LicenseHelper.psm1"
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath $LicenseHelper) -Force

InModuleScope LicenseHelper {
    Describe -Tag 'LicenseHelper' -Name 'Get-P2LicenseCoverage' {
        BeforeAll {
            # The counts Graph returns, depending on whether the request filters on licenses
            $script:EnabledMembers = 28
            $script:LicensedMembers = 12
            $script:Requests = @()
            Mock Invoke-GraphDirectly {
                $script:Requests += [PSCustomObject]@{ Uri = $Uri; Headers = $Headers }
                if ([uri]::UnescapeDataString($Uri) -match "assignedLicenses") { return $script:LicensedMembers }
                return $script:EnabledMembers
            } -ModuleName LicenseHelper

            function New-Sku {
                param ($Id, $Plan = "AAD_PREMIUM_P2", $Status = "Enabled", $Provisioning = "Success")
                [PSCustomObject]@{
                    SkuId            = $Id
                    CapabilityStatus = $Status
                    ServicePlans     = @([PSCustomObject]@{ ServicePlanName = $Plan; ProvisioningStatus = $Provisioning })
                }
            }
        }

        BeforeEach {
            $script:Requests = @()
        }

        It 'counts enabled member users and the ones holding a SKU that includes P2' {
            $Result = Get-P2LicenseCoverage -SubscribedSku @((New-Sku "sku-p2"), (New-Sku "sku-other" -Plan "EXCHANGE_S_ENTERPRISE"))

            $Result.EnabledMemberUsers | Should -Be 28
            $Result.P2LicensedEnabledMemberUsers | Should -Be 12
            $Result.P2SkuCount | Should -Be 1
        }

        It 'only counts member users with enabled accounts, and licenses from the P2 SKUs' {
            $null = Get-P2LicenseCoverage -SubscribedSku @((New-Sku "sku-p2"), (New-Sku "sku-p2-b"))

            $Filters = @($script:Requests | ForEach-Object { [uri]::UnescapeDataString($_.Uri) })
            $Filters.Count | Should -Be 2
            $Filters[0] | Should -BeLike "*userType eq 'Member' and accountEnabled eq true"
            $Filters[1] | Should -BeLike "*userType eq 'Member' and accountEnabled eq true and (assignedLicenses/any(s:s/skuId eq sku-p2) or assignedLicenses/any(s:s/skuId eq sku-p2-b))"
        }

        It 'requests an advanced count' {
            $null = Get-P2LicenseCoverage -SubscribedSku @(New-Sku "sku-p2")
            $script:Requests | ForEach-Object { $_.Uri | Should -BeLike '/beta/users/$count?$filter=*' }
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
    }
}

AfterAll {
    Remove-Module LicenseHelper -Force -ErrorAction 'SilentlyContinue'
}
