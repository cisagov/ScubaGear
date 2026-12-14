using module '..\..\..\..\..\Modules\ScubaConfig\ScubaConfig.psm1'

Describe -Tag 'AADProvider' -Name 'AAD M365Environment validation' {
    BeforeAll {
        $ModuleRoot = Join-Path -Path $PSScriptRoot -ChildPath '..\..\..\..\..\Modules'
        $ProviderRoot = Join-Path -Path $ModuleRoot -ChildPath 'Providers'

        Import-Module (Join-Path -Path $ModuleRoot -ChildPath 'Utility\Utility.psm1') -Force
        Import-Module (Join-Path -Path $ProviderRoot -ChildPath 'ExportAADProvider.psm1') -Force
        Import-Module (Join-Path -Path $ProviderRoot -ChildPath 'ProviderHelpers\AADAppManagementPolicyHelper.psm1') -Force
        Import-Module (Join-Path -Path $ProviderRoot -ChildPath 'ProviderHelpers\AADHybridExchangeHelper.psm1') -Force
        Import-Module (Join-Path -Path $ProviderRoot -ChildPath 'ProviderHelpers\AADRiskyPermissionsHelper.psm1') -Force

        $NominalTenant = [pscustomobject]@{
                DisplayName     = 'Contoso'
                Id              = 'tenant-id'
                VerifiedDomains = @([pscustomobject]@{ isInitial = $true; Name = 'contoso.onmicrosoft.com' })
            }
        Mock -ModuleName ExportAADProvider Resolve-ScubaOrganization { $NominalTenant }
        Mock -ModuleName ExportAADProvider Invoke-GraphDirectly { @{ Value = @() } }
        Mock -ModuleName ExportAADProvider Invoke-GraphBatchRequest { @() }
        Mock -ModuleName AADHybridExchangeHelper Invoke-GraphDirectly { @{ Value = $null } }
        Mock -ModuleName AADAppManagementPolicyHelper Invoke-GraphDirectly { @{ Value = @() } }
        Mock -ModuleName AADRiskyPermissionsHelper Invoke-GraphDirectly { @{ Value = @() } }
        Mock -ModuleName AADRiskyPermissionsHelper Invoke-GraphBatchRequest { @() } -RemoveParameterValidation M365Environment
        Mock -ModuleName AADRiskyPermissionsHelper Resolve-ScubaOrganization { $NominalTenant }
        # Export-AADProvider imports its helpers before any Graph call. A mock here proves parameter
        # validation fails before that import, and succeeds once the schema accepts the value.
        Mock -ModuleName ExportAADProvider Import-Module { throw 'reached-provider-body' }
    }

    Context 'Rejects unsupported environments before any downstream call' {
        It 'rejects an unknown environment for <Name>' -ForEach @(
            @{ Name = 'Export-AADProvider'; Parameters = @{ M365Environment = 'not-an-env' } }
            @{ Name = 'Get-AADTenantDetail'; Parameters = @{ M365Environment = 'not-an-env' } }
            @{ Name = 'Get-PrivilegedUser'; Parameters = @{ TenantHasPremiumLicense = $false; M365Environment = 'not-an-env' } }
            @{ Name = 'Get-PrivilegedRole'; Parameters = @{ TenantHasPremiumLicense = $false; M365Environment = 'not-an-env' } }
            @{ Name = 'GetConfigurationsForPimGroups'; Parameters = @{ PrivilegedRoleArray = @('role'); AllRoleAssignments = @('assignment'); M365Environment = 'not-an-env' } }
            @{ Name = 'GetConfigurationsForRoles'; Parameters = @{ PrivilegedRoleArray = @('role'); AllRoleAssignments = @('assignment'); M365Environment = 'not-an-env' } }
            @{ Name = 'LoadObjectDataIntoPrivilegedUserHashtable'; Parameters = @{ RoleName = 'Global Administrator'; PrivilegedUsers = @{}; ObjectId = 'object-id'; TenantHasPremiumLicense = $false; M365Environment = 'not-an-env' } }
            @{ Name = 'Get-LegacyExchangeServicePrincipal'; Parameters = @{ M365Environment = 'not-an-env' } }
            @{ Name = 'Get-AppManagementPoliciesApplyTo'; Parameters = @{ AppPolicies = @(); M365Environment = 'not-an-env' } }
            @{ Name = 'Get-ApplicationsWithRiskyPermissions'; Parameters = @{ M365Environment = 'not-an-env' } }
            @{ Name = 'Get-ServicePrincipalsWithRiskyPermissions'; Parameters = @{ M365Environment = 'not-an-env' } }
            @{ Name = 'Get-ServicePrincipalsWithRiskyDelegatedPermissionClassifications'; Parameters = @{ M365Environment = 'not-an-env' } }
            @{ Name = 'Format-RiskyThirdPartyServicePrincipals'; Parameters = @{ RiskySPs = @([pscustomobject]@{ AppOwnerOrganizationId = 'other' }); M365Environment = 'not-an-env' } }
        ) {
            { & $Name @Parameters } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
        }

        It 'rejects an empty environment for <_>' -ForEach @(
            'Export-AADProvider'
            'Get-AADTenantDetail'
            'Get-LegacyExchangeServicePrincipal'
            'Get-ApplicationsWithRiskyPermissions'
        ) {
            { & $_ -M365Environment '' } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
        }

        It 'does not import helpers or call Graph when Export-AADProvider is given a bad environment' {
            { Export-AADProvider -M365Environment 'not-an-env' } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
            Should -Invoke -ModuleName ExportAADProvider -CommandName Import-Module -Times 0 -Exactly
            Should -Invoke -ModuleName ExportAADProvider -CommandName Invoke-GraphDirectly -Times 0 -Exactly
            Should -Invoke -ModuleName ExportAADProvider -CommandName Resolve-ScubaOrganization -Times 0 -Exactly
        }

        It 'rejects an unknown environment for internal Get-ResourcePermissions' {
            InModuleScope AADRiskyPermissionsHelper {
                { Get-ResourcePermissions -M365Environment 'not-an-env' -ResourceAppId 'app-id' } |
                    Should -Throw -ErrorId 'ParameterArgumentValidationError*'
            }
        }
    }

    Context 'Accepts every schema environment' {
        It 'accepts <_> for Get-AADTenantDetail' -ForEach @([ScubaConfig]::GetSupportedEnvironments()) {
            $Json = Get-AADTenantDetail -M365Environment $_
            ($Json | ConvertFrom-Json).DisplayName | Should -Be 'Contoso'
        }

        It 'keeps environment matching case-insensitive' {
            $Commercial = Get-AADTenantDetail -M365Environment 'Commercial'
            ($Commercial | ConvertFrom-Json).TenantId | Should -Be 'tenant-id'
            { Get-LegacyExchangeServicePrincipal -M365Environment 'GCCHIGH' } | Should -Not -Throw
            { Get-AppManagementPoliciesApplyTo -AppPolicies @() -M365Environment 'DoD' } | Should -Not -Throw
        }
    }

    Context 'Reads supported environments from the schema at call time' {
        It 'accepts an environment added in memory and rejects it after restore' {
            # PowerShell can bind ValidateScript to a different [ScubaConfig] type than this file sees
            # when other tests reload the class. Mutate the type each attribute actually resolves.
            $Commands = @(
                'Export-AADProvider'
                'Get-AADTenantDetail'
                'Get-LegacyExchangeServicePrincipal'
                'Get-ApplicationsWithRiskyPermissions'
            )
            $ValidatorTypes = $Commands | ForEach-Object {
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
                    $Schemas[$i].properties.M365Environment.enum = @($OriginalEnvironments[$i]) + 'intune'
                }

                { Export-AADProvider -M365Environment 'intune' } | Should -Throw '*reached-provider-body*'
                $Tenant = Get-AADTenantDetail -M365Environment 'intune' | ConvertFrom-Json
                $Tenant.DomainName | Should -Be 'contoso.onmicrosoft.com'
                { Get-LegacyExchangeServicePrincipal -M365Environment 'intune' } | Should -Not -Throw
                { Get-ApplicationsWithRiskyPermissions -M365Environment 'intune' } | Should -Not -Throw
            }
            finally {
                for ($i = 0; $i -lt $Schemas.Count; $i++) {
                    $Schemas[$i].properties.M365Environment.enum = $OriginalEnvironments[$i]
                }
            }

            $ValidatorTypes | ForEach-Object { $_::GetSupportedEnvironments() | Should -Not -Contain 'intune' }
            { Export-AADProvider -M365Environment 'intune' } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
            { Get-AADTenantDetail -M365Environment 'intune' } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
            { Get-LegacyExchangeServicePrincipal -M365Environment 'intune' } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
            { Get-ApplicationsWithRiskyPermissions -M365Environment 'intune' } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
        }
    }

    AfterAll {
        Remove-Module AADRiskyPermissionsHelper -Force -ErrorAction SilentlyContinue
        Remove-Module AADHybridExchangeHelper -Force -ErrorAction SilentlyContinue
        Remove-Module AADAppManagementPolicyHelper -Force -ErrorAction SilentlyContinue
        Remove-Module ExportAADProvider -Force -ErrorAction SilentlyContinue
        Remove-Module Utility -Force -ErrorAction SilentlyContinue
    }
}
