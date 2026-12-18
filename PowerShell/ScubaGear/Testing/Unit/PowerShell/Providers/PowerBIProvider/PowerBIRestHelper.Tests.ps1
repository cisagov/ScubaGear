using module '..\..\..\..\..\Modules\ScubaConfig\ScubaConfig.psm1'

Describe -Tag 'PowerBIRestHelper' -Name 'M365Environment validation' {
    BeforeAll {
        Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../../../../Modules/Utility/Utility.psm1') -Force
        $HelperPath = '../../../../../Modules/Providers/ProviderHelpers/PowerBIRestHelper.psm1'
        Import-Module (Join-Path -Path $PSScriptRoot -ChildPath $HelperPath) -Force

        # Utility still validates Environment with its own ValidateSet; strip it so these tests exercise only PowerBIRestHelper.
        Mock -ModuleName PowerBIRestHelper Get-ScubaGearOAuthScope { 'https://analysis.windows.net/powerbi/api/.default' } -RemoveParameterValidation Environment
        Mock -ModuleName PowerBIRestHelper Get-ScubaGearServiceEndpoint { 'https://api.powerbi.com' } -RemoveParameterValidation Environment
    }

    Context 'Rejects unsupported environments before any downstream call' {
        It '<Name> rejects <Environment>' -ForEach @(
            @{ Name = 'Get-PowerBIScope'; Environment = 'not-an-env' }
            @{ Name = 'Get-PowerBIBaseUrl'; Environment = 'not-an-env' }
            @{ Name = 'Get-PowerBIScope'; Environment = '' }
            @{ Name = 'Get-PowerBIBaseUrl'; Environment = '' }
        ) {
            { & $Name -M365Environment $Environment } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
            Should -Invoke -ModuleName PowerBIRestHelper Get-ScubaGearOAuthScope -Times 0 -Exactly
            Should -Invoke -ModuleName PowerBIRestHelper Get-ScubaGearServiceEndpoint -Times 0 -Exactly
        }
    }

    Context 'Accepts every schema environment' {
        It 'Accepts <_> for both helpers' -ForEach @([ScubaConfig]::GetSupportedEnvironments()) {
            Get-PowerBIScope -M365Environment $_ | Should -Be 'https://analysis.windows.net/powerbi/api/.default'
            Get-PowerBIBaseUrl -M365Environment $_ | Should -Be 'https://api.powerbi.com'
        }

        It 'Keeps environment matching case-insensitive' {
            Get-PowerBIScope -M365Environment 'Commercial' | Should -Be 'https://analysis.windows.net/powerbi/api/.default'
            Get-PowerBIBaseUrl -M365Environment 'GCCHIGH' | Should -Be 'https://api.powerbi.com'
        }
    }

    Context 'Reads supported environments from the schema at call time' {
        It 'Accepts an environment added to the schema in memory and rejects it after restore' {
            # PowerShell caches the parsed helper, so when other test files reload ScubaConfig in the same session,
            # the ValidateScript can bind to an older [ScubaConfig] type than this file or the module scope sees.
            # Mutate the schema of the exact type each ValidateScript resolves.
            $ValidatorTypes = @('Get-PowerBIScope', 'Get-PowerBIBaseUrl') | ForEach-Object {
                $Attribute = (Get-Command $_).Parameters['M365Environment'].Attributes |
                    Where-Object { $_ -is [System.Management.Automation.ValidateScriptAttribute] }
                $Attribute.ScriptBlock.Ast.Find({
                    param($Node) $Node -is [System.Management.Automation.Language.TypeExpressionAst]
                }, $true).TypeName.GetReflectionType()
            } | Select-Object -Unique
            $Schemas = @($ValidatorTypes | ForEach-Object { $_::GetConfigSchema() })
            $OriginalEnvironments = @($Schemas | ForEach-Object { , $_.properties.M365Environment.enum })
            try {
                for ($i = 0; $i -lt $Schemas.Count; $i++) {
                    $Schemas[$i].properties.M365Environment.enum = @($OriginalEnvironments[$i]) + 'testcloud'
                }
                Get-PowerBIScope -M365Environment 'testcloud' | Should -Be 'https://analysis.windows.net/powerbi/api/.default'
                Get-PowerBIBaseUrl -M365Environment 'testcloud' | Should -Be 'https://api.powerbi.com'
            }
            finally {
                for ($i = 0; $i -lt $Schemas.Count; $i++) {
                    $Schemas[$i].properties.M365Environment.enum = $OriginalEnvironments[$i]
                }
            }

            $ValidatorTypes | ForEach-Object { $_::GetSupportedEnvironments() | Should -Not -Contain 'testcloud' }
            { Get-PowerBIScope -M365Environment 'testcloud' } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
            { Get-PowerBIBaseUrl -M365Environment 'testcloud' } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
        }
    }
}

AfterAll {
    Remove-Module PowerBIRestHelper -Force -ErrorAction SilentlyContinue
    Remove-Module Utility -Force -ErrorAction SilentlyContinue
}
