using module '..\..\..\..\..\Modules\ScubaConfig\ScubaConfig.psm1'

Describe -Tag 'ExportSecuritySuiteProvider' -Name 'SecuritySuite M365Environment validation' {
    BeforeAll {
        $ModuleRoot = Join-Path -Path $PSScriptRoot -ChildPath '..\..\..\..\..\Modules'
        $ProviderRoot = Join-Path -Path $ModuleRoot -ChildPath 'Providers'

        Import-Module (Join-Path -Path $ProviderRoot -ChildPath 'ExportSecuritySuiteProvider.psm1') -Force

        # Export-SecuritySuiteProvider imports helpers before any API call. A mock here proves
        # parameter validation fails before that import, and succeeds once the schema accepts the value.
        Mock -ModuleName ExportSecuritySuiteProvider Import-Module { throw 'reached-provider-body' }
    }

    Context 'Rejects unsupported environments before any downstream call' {
        It 'rejects an unknown environment for Export-SecuritySuiteProvider' {
            {
                Export-SecuritySuiteProvider `
                    -M365Environment 'not-an-env' `
                    -AccessToken 'token' `
                    -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
            } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
        }

        It 'rejects an empty environment for Export-SecuritySuiteProvider' {
            {
                Export-SecuritySuiteProvider `
                    -M365Environment '' `
                    -AccessToken 'token' `
                    -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
            } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
        }

        It 'rejects a wrong-cased environment for Export-SecuritySuiteProvider' {
            {
                Export-SecuritySuiteProvider `
                    -M365Environment 'Commercial' `
                    -AccessToken 'token' `
                    -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
            } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
        }

        It 'does not import helpers when Export-SecuritySuiteProvider is given a bad environment' {
            {
                Export-SecuritySuiteProvider `
                    -M365Environment 'not-an-env' `
                    -AccessToken 'token' `
                    -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
            } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
            Should -Invoke -ModuleName ExportSecuritySuiteProvider -CommandName Import-Module -Times 0 -Exactly
        }
    }

    Context 'Accepts every schema environment' {
        It 'accepts <_> for Export-SecuritySuiteProvider' -ForEach @([ScubaConfig]::GetSupportedEnvironments()) {
            {
                Export-SecuritySuiteProvider `
                    -M365Environment $_ `
                    -AccessToken 'token' `
                    -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
            } | Should -Throw '*reached-provider-body*'
        }
    }

    Context 'Reads supported environments from the schema at call time' {
        It 'accepts an environment added in memory and rejects it after restore' {
            # PowerShell can bind ValidateScript to a different [ScubaConfig] type than this file sees
            # when other tests reload the class. Mutate the type each attribute actually resolves.
            $Attribute = (Get-Command Export-SecuritySuiteProvider).Parameters['M365Environment'].Attributes |
                Where-Object { $_ -is [System.Management.Automation.ValidateScriptAttribute] }
            $ValidatorType = $Attribute.ScriptBlock.Ast.Find({
                    param($Node) $Node -is [System.Management.Automation.Language.TypeExpressionAst]
                }, $true).TypeName.GetReflectionType()

            $Schema = $ValidatorType::GetConfigSchema()
            $OriginalEnvironments = @($Schema.properties.M365Environment.enum)
            try {
                $Schema.properties.M365Environment.enum = @($OriginalEnvironments) + 'intune'

                {
                    Export-SecuritySuiteProvider `
                        -M365Environment 'intune' `
                        -AccessToken 'token' `
                        -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
                } | Should -Throw '*reached-provider-body*'
            }
            finally {
                $Schema.properties.M365Environment.enum = $OriginalEnvironments
            }

            $ValidatorType::GetSupportedEnvironments() | Should -Not -Contain 'intune'
            {
                Export-SecuritySuiteProvider `
                    -M365Environment 'intune' `
                    -AccessToken 'token' `
                    -ApiEndpoint 'https://example.test/adminapi/beta/tenant/InvokeCommand'
            } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
        }
    }

    AfterAll {
        Remove-Module ExportSecuritySuiteProvider -Force -ErrorAction SilentlyContinue
    }
}
