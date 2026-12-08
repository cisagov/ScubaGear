Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../../../Modules/CreateReport')

InModuleScope CreateReport {
    Describe -Tag CreateReport -Name 'Get-P2LicenseCoverageWarning' {
        BeforeAll {
            $script:Url = "https://github.com/cisagov/ScubaGear/blob/v1.0.0/PowerShell/ScubaGear/baselines/aad.md#2-risk-based-policies"

            function New-Export {
                param($Enabled = 28, $Licensed = 12, [switch]$NoP2, [switch]$NoCoverage)
                $Export = [pscustomobject]@{
                    service_plans = @([pscustomobject]@{ ServicePlanName = $(if ($NoP2) { "EXCHANGE_S_ENTERPRISE" } else { "AAD_PREMIUM_P2" }) })
                }
                if (-not $NoCoverage) {
                    $Export | Add-Member -NotePropertyName p2_license_coverage -NotePropertyValue ([pscustomobject]@{
                        EnabledMemberUsers = $Enabled
                        P2LicensedEnabledMemberUsers = $Licensed
                        P2SkuCount = 1
                    })
                }
                $Export
            }
        }

        It 'warns with the counts and a link to the license requirements when licenses are missing' {
            $Warning = Get-P2LicenseCoverageWarning -SettingsExport (New-Export) -BaselineUrl $Url

            $Warning | Should -Match 'Only 12 of 28 enabled member users are assigned a license that includes Microsoft Entra ID P2'
            $Warning | Should -Match 'remain unprotected'
            $Warning | Should -Match ([regex]::Escape("href=`"$Url`""))
        }

        It 'does not warn when every enabled member user has a P2 license' {
            Get-P2LicenseCoverageWarning -SettingsExport (New-Export -Enabled 28 -Licensed 28) -BaselineUrl $Url | Should -BeNullOrEmpty
        }

        It 'does not warn when the counts could not be read' {
            Get-P2LicenseCoverageWarning -SettingsExport (New-Export -Enabled -1 -Licensed -1) -BaselineUrl $Url | Should -BeNullOrEmpty
        }

        It 'does not warn when there are no enabled member users' {
            Get-P2LicenseCoverageWarning -SettingsExport (New-Export -Enabled 0 -Licensed 0) -BaselineUrl $Url | Should -BeNullOrEmpty
        }

        It 'does not warn when the counts are not numbers' {
            Get-P2LicenseCoverageWarning -SettingsExport (New-Export -Enabled "n/a" -Licensed "n/a") -BaselineUrl $Url | Should -BeNullOrEmpty
        }

        It 'does not warn for a tenant without P2, which the control results already explain' {
            Get-P2LicenseCoverageWarning -SettingsExport (New-Export -NoP2) -BaselineUrl $Url | Should -BeNullOrEmpty
        }

        It 'does not warn for exports from older versions that lack the coverage' {
            Get-P2LicenseCoverageWarning -SettingsExport (New-Export -NoCoverage) -BaselineUrl $Url | Should -BeNullOrEmpty
        }
    }

    Describe -Tag CreateReport -Name 'New-Report P2 license coverage banner' {
        BeforeAll {
            Mock -CommandName Write-Warning {}

            $script:StubRoot = Join-Path -Path $TestDrive -ChildPath "P2Stubs"
            New-Item -Path $StubRoot -ItemType Directory
            New-Item -Path (Join-Path -Path $StubRoot -ChildPath "Unit/IndividualReports") -ItemType Directory -Force
            Copy-Item -Path (Join-Path -Path $PSScriptRoot -ChildPath "CreateReportStubs/*") -Destination $StubRoot -Recurse
            Copy-Item -Path (Join-Path -Path $StubRoot -ChildPath "TestResults.json") -Destination (Join-Path -Path $StubRoot -ChildPath "RegoOutput.json")

            $script:ReportParams = @{
                'IndividualReportPath' = (Join-Path -Path $StubRoot -ChildPath "Unit/IndividualReports")
                'OutPath'              = $StubRoot
                'OutProviderFileName'  = "ProviderSettingsExport"
                'OutRegoFileName'      = "RegoOutput"
                'DarkMode'             = $false
                'BaselineName'         = "AAD"
                'FullName'             = "Azure Active Directory"
                'SecureBaselines'      = Import-SecureBaseline -ProductNames aad -BaselinePath (Join-Path -Path $PSScriptRoot -ChildPath "..\..\..\..\baselines" -Resolve)
            }

            function Build-AadReport {
                param($Coverage)
                $SettingsPath = Join-Path -Path $StubRoot -ChildPath "ProviderSettingsExport.json"
                $Settings = Get-Content -Path $SettingsPath -Raw | ConvertFrom-Json
                $Settings.PSObject.Properties.Remove("p2_license_coverage")
                if ($null -ne $Coverage) {
                    $Settings | Add-Member -NotePropertyName p2_license_coverage -NotePropertyValue ([pscustomobject]$Coverage)
                }
                $Settings | ConvertTo-Json -Depth 20 | Set-Content -Path $SettingsPath

                $null = New-Report @ReportParams
                Get-Content -Path (Join-Path -Path $ReportParams.IndividualReportPath -ChildPath "AADReport.html") -Raw
            }
        }

        It 'shows the warning at the top of the Entra ID report when P2 licenses do not cover every user' {
            $Report = Build-AadReport -Coverage @{ EnabledMemberUsers = 28; P2LicensedEnabledMemberUsers = 12; P2SkuCount = 1 }

            $Report | Should -Match '<b>License coverage:</b> Only 12 of 28 enabled member users'
            $Report | Should -Match 'baselines/aad\.md#2-risk-based-policies'
            # The exclusions note stays in the same banner
            $Report | Should -Match 'Exclusions can introduce grave risks'
        }

        It 'does not show the warning when every user is covered' {
            $Report = Build-AadReport -Coverage @{ EnabledMemberUsers = 28; P2LicensedEnabledMemberUsers = 28; P2SkuCount = 1 }

            $Report | Should -Not -Match 'License coverage:'
            $Report | Should -Match 'Exclusions can introduce grave risks'
        }

        It 'does not show the warning for a provider export without the coverage' {
            $Report = Build-AadReport -Coverage $null

            $Report | Should -Not -Match 'License coverage:'
        }
    }
}
