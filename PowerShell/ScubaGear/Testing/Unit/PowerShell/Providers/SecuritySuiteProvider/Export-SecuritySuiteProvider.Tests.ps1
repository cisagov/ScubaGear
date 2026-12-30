<#
 # SecuritySuite provider uses EXO Admin API calls directly.
#>

using module '..\..\..\..\..\Modules\ScubaConfig\ScubaConfig.psm1'

$ProviderPath = '../../../../../Modules/Providers'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "$($ProviderPath)/ExportSecuritySuiteProvider.psm1") -Function Export-SecuritySuiteProvider -Force

InModuleScope -ModuleName ExportSecuritySuiteProvider {
    Describe -Tag 'ExportSecuritySuiteProvider' -Name 'Export-SecuritySuiteProvider' -ForEach @(
        [ScubaConfig]::GetSupportedEnvironments()
    ) {
        BeforeAll {
            class MockCommandTracker {
                [string[]]$SuccessfulCommands = @()
                [string[]]$UnSuccessfulCommands = @()

                [System.Object[]] TryCommand([string]$Command, [hashtable]$CommandArgs, [bool]$SuppressWarning) {
                    $this.SuccessfulCommands += $Command
                    return @([pscustomobject]@{ Name = $Command })
                }

                [System.Object[]] TryCommand([string]$Command, [hashtable]$CommandArgs) {
                    return $this.TryCommand($Command, $CommandArgs, $false)
                }

                [System.Object[]] TryCommand([string]$Command) {
                    return $this.TryCommand($Command, @{}, $false)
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
            }

            function Get-CommandTracker {}
            # The provider imports these at run time, but Import-Module is mocked below
            $ModulesPath = Join-Path -Path $PSScriptRoot -ChildPath '../../../../../Modules'
            Import-Module (Join-Path -Path $ModulesPath -ChildPath 'Providers/ProviderHelpers/EXORestHelper.psm1') -Function Invoke-EXORestMethod
            Import-Module (Join-Path -Path $ModulesPath -ChildPath 'Utility/ScubaLogging.psm1') -Function Write-ScubaLog

            function Trace-ScubaFunction {
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
                param($FunctionName, $Parameters, [scriptblock]$ScriptBlock, $LogReturnValue, $LogErrors)
                & $ScriptBlock
            }

            Mock -ModuleName ExportSecuritySuiteProvider Import-Module {}
            Mock -ModuleName ExportSecuritySuiteProvider Write-ScubaLog {}
            Mock -ModuleName ExportSecuritySuiteProvider Get-CommandTracker {
                return [MockCommandTracker]::New()
            }
            Mock -ModuleName ExportSecuritySuiteProvider Invoke-EXORestMethod {
                Write-Information "Mocked Invoke-EXORestMethod called with CmdletName: $CmdletName" -InformationAction Continue
                switch ($CmdletName) {
                    'Get-AntiPhishRule' {
                        @(
                            [pscustomobject]@{ Name = 'Custom policy 10'; Priority = 10 }
                            [pscustomobject]@{ Name = 'Standard Preset Security Policy'; Priority = 99 }
                            [pscustomobject]@{ Name = 'Custom policy 0'; Priority = 0 }
                            [pscustomobject]@{ Name = 'Strict Preset Security Policy'; Priority = 99 }
                        )
                    }
                    'Get-DlpComplianceRule' {
                        [pscustomobject]@{
                            Name = $CmdletName
                            ContentContainsSensitiveInformation = @()
                        }
                    }
                    default {
                        [pscustomobject]@{ Name = $CmdletName }
                    }
                }
            }

            function Test-SCuBAValidProviderJson {
                param (
                    [string]
                    $Json
                )
                $Json = $Json.TrimEnd(',')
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

        It "When called with -M365Environment '<_>', returns valid JSON" {
            $Json = Export-SecuritySuiteProvider -M365Environment $_ -AccessToken 'token' -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
            $ValidJson = Test-SCuBAValidProviderJson -Json $Json | Select-Object -Last 1
            $ValidJson | Should -Be $true
        }

        It "When called with -M365Environment '<_>', records expected command names" {
            $Json = Export-SecuritySuiteProvider -M365Environment $_ -AccessToken 'token' -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
            $Parsed = ('{' + $Json.TrimEnd(',') + '}') | ConvertFrom-Json
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-AdminAuditLogConfig'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-EOPProtectionPolicyRule'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-AntiPhishPolicy'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-AntiPhishRule'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-AcceptedDomain'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-HostedConnectionFilterPolicy'

            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-SafeLinksPolicy'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-SafeLinksRule'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-HostedContentFilterPolicy'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-HostedContentFilterRule'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-MalwareFilterPolicy'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-MalwareFilterRule'

            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-SafeAttachmentPolicy'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-SafeAttachmentRule'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-ATPBuiltInProtectionRule'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-AtpPolicyForO365'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-ATPProtectionPolicyRule'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-DlpCompliancePolicy'

            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-DlpComplianceRule'
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-ProtectionAlert'
        }

        It "When called with -M365Environment '<_>', orders policy tables by preset and priority" {
            $Json = Export-SecuritySuiteProvider -M365Environment $_ -AccessToken 'token' -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
            $Parsed = ('{' + $Json.TrimEnd(',') + '}') | ConvertFrom-Json

            $Parsed.anti_phish_rules.Name | Should -Be @(
                'Strict Preset Security Policy'
                'Standard Preset Security Policy'
                'Custom policy 0'
                'Custom policy 10'
            )
        }

        It "Logs detailed Exchange failures and only warns with the command name" {
            Mock -ModuleName ExportSecuritySuiteProvider Write-ScubaLog {}
            Mock -ModuleName ExportSecuritySuiteProvider Invoke-EXORestMethod {
                if ($CmdletName -eq 'Get-AdminAuditLogConfig') { throw 'sensitive endpoint failure' }
                [pscustomobject]@{ Name = $CmdletName; ContentContainsSensitiveInformation = @() }
            }
            $Result = @(Export-SecuritySuiteProvider -M365Environment $_ -AccessToken 'token' -ApiEndpoint 'https://example.test/exo' 3>&1)
            $Warning = @($Result | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
            $Warning.Count | Should -Be 1
            $Warning[0].Message | Should -Be "Provider command 'Get-AdminAuditLogConfig' failed. See the debug log for details."
            $Parsed = ('{' + ($Result | Where-Object { $_ -is [string] }).TrimEnd(',') + '}') | ConvertFrom-Json
            $Parsed.securitysuite_unsuccessful_commands | Should -Contain 'Get-AdminAuditLogConfig'
            Should -Invoke Write-ScubaLog -ModuleName ExportSecuritySuiteProvider -Times 1 -ParameterFilter {
                $Data.Command -eq 'Get-AdminAuditLogConfig' -and $Data.Error -eq 'sensitive endpoint failure' -and $Data.StackTrace
            }
        }

        It "Logs failed compliance attempts even when the fallback succeeds" {
            Mock -ModuleName ExportSecuritySuiteProvider Write-ScubaLog {}
            Mock -ModuleName ExportSecuritySuiteProvider Invoke-EXORestMethod {
                if ($CmdletName -eq 'Get-DlpCompliancePolicy' -and $ApiEndpoint -eq 'https://example.test/compliance') {
                    throw 'compliance endpoint failure'
                }
                [pscustomobject]@{ Name = $CmdletName; ContentContainsSensitiveInformation = @() }
            }
            $Result = @(Export-SecuritySuiteProvider -M365Environment $_ -AccessToken 'token' -ApiEndpoint 'https://example.test/exo' -ComplianceAccessToken 'token' -ComplianceApiEndpoint 'https://example.test/compliance' 3>&1)
            @($Result | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }).Count | Should -Be 0
            $Parsed = ('{' + ($Result | Where-Object { $_ -is [string] }).TrimEnd(',') + '}') | ConvertFrom-Json
            $Parsed.securitysuite_successful_commands | Should -Contain 'Get-DlpCompliancePolicy'
            Should -Invoke Write-ScubaLog -ModuleName ExportSecuritySuiteProvider -Times 1 -ParameterFilter {
                $Data.Command -eq 'Get-DlpCompliancePolicy' -and $Data.Endpoint -eq 'Security & Compliance' -and $Data.Error -eq 'compliance endpoint failure' -and $Data.StackTrace
            }
        }

        It "Logs both failed compliance endpoints without emitting suppressed warnings" {
            Mock -ModuleName ExportSecuritySuiteProvider Write-ScubaLog {}
            Mock -ModuleName ExportSecuritySuiteProvider Invoke-EXORestMethod {
                if ($CmdletName -eq 'Get-DlpCompliancePolicy') { throw 'endpoint failure' }
                [pscustomobject]@{ Name = $CmdletName; ContentContainsSensitiveInformation = @() }
            }
            $Result = @(Export-SecuritySuiteProvider -M365Environment $_ -AccessToken 'token' -ApiEndpoint 'https://example.test/exo' -ComplianceAccessToken 'token' -ComplianceApiEndpoint 'https://example.test/compliance' 3>&1)
            @($Result | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }).Count | Should -Be 0
            $Parsed = ('{' + ($Result | Where-Object { $_ -is [string] }).TrimEnd(',') + '}') | ConvertFrom-Json
            $Parsed.securitysuite_unsuccessful_commands | Should -Contain 'Get-DlpCompliancePolicy'
            Should -Invoke Write-ScubaLog -ModuleName ExportSecuritySuiteProvider -Times 1 -ParameterFilter {
                $Data.Command -eq 'Get-DlpCompliancePolicy' -and $Data.Endpoint -eq 'Security & Compliance' -and $Data.Error -eq 'endpoint failure'
            }
            Should -Invoke Write-ScubaLog -ModuleName ExportSecuritySuiteProvider -Times 1 -ParameterFilter {
                $Data.Command -eq 'Get-DlpCompliancePolicy' -and $Data.Endpoint -eq 'Exchange Online' -and $Data.Error -eq 'endpoint failure'
            }
        }
    }
}

AfterAll {
    Remove-Module ExportSecuritySuiteProvider -Force -ErrorAction SilentlyContinue
    Remove-Module CommandTracker -Force -ErrorAction SilentlyContinue
}
