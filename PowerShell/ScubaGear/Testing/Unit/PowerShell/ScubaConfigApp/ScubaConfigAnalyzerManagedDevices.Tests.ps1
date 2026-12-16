Describe -Tag 'Analyzer' -Name 'Managed-device Conditional Access alternatives' {
    BeforeAll {
        $root = (Resolve-Path "$PSScriptRoot\..\..\..\..").Path
        $app = Join-Path $root 'Modules\ScubaConfigApp'
        $helpers = Join-Path $app 'ScubaConfigAnalyzerHelpers'
        $script:moduleNames = @(
            'ScubaConfigAnalyzerSchemaHelper'
            'ScubaConfigAnalyzerExclusionHelper'
            'ScubaConfigAnalyzerCaHelper'
        )
        foreach ($name in $moduleNames) {
            Import-Module "$helpers\$name.psm1" -Force
        }

        $control = Get-Content "$app\ScubaConfigAnalyzer_Control_en-US.json" -Raw | ConvertFrom-Json
        $script:validations = Get-Content "$root\schemas\ScubaGearResultsBaselineSchema.json" -Raw |
            ConvertFrom-Json |
            Select-Object -ExpandProperty baselineValidations |
            Select-Object -ExpandProperty aad
        $definitions = @{}
        foreach ($definition in $control.exclusionDefinitions.PSObject.Properties) {
            $definitions[$definition.Name] = $definition.Value
        }
        $state = @{
            ScACaRules = $control.conditionalAccessAnalysis
            ScAExclusionDefinitions = $definitions
            ScAFriendlyNames = $control.RequirementFriendlyNames
        }
        foreach ($name in $moduleNames) {
            & (Get-Module $name) { param($State) $script:syncHash = $State } $state
        }

        function Get-ManagedDevicePolicy {
            param(
                [string[]]$BuiltInControls,
                [string]$Operator = 'OR',
                [string]$ControlId
            )

            $applications = if ($ControlId -eq 'MS.AAD.3.7v1') {
                [pscustomobject]@{ IncludeApplications = @('All') }
            }
            else {
                [pscustomobject]@{
                    IncludeApplications = @()
                    IncludeUserActions = @('urn:user:registersecurityinfo')
                }
            }

            [pscustomobject]@{
                Id = 'managed-device-policy'
                DisplayName = 'Managed device policy'
                State = 'enabled'
                Conditions = [pscustomobject]@{
                    Users = [pscustomobject]@{
                        IncludeUsers = @('All')
                        ExcludeUsers = @()
                        ExcludeGroups = @()
                        ExcludeGuestsOrExternalUsers = $null
                    }
                    Applications = $applications
                }
                GrantControls = [pscustomobject]@{
                    BuiltInControls = $BuiltInControls
                    Operator = $Operator
                }
            }
        }
    }

    It 'models <ControlId> as alternatives without an operator requirement' -ForEach @(
        @{ ControlId = 'MS.AAD.3.7v1' }
        @{ ControlId = 'MS.AAD.3.8v1' }
    ) {
        $validation = $validations | Where-Object id -EQ $ControlId
        $grantRequirement = $validation.validationLogic.requirements.grantControls

        $grantRequirement.PSObject.Properties.Name | Should -Contain 'anyOf'
        $grantRequirement.PSObject.Properties.Name | Should -Not -Contain 'operator'
        @($grantRequirement.anyOf).Count | Should -Be 2
    }

    It 'accepts <ControlId> with <BuiltInControl> and operator <Operator>' -ForEach @(
        @{ ControlId = 'MS.AAD.3.7v1'; BuiltInControl = 'compliantDevice'; Operator = 'OR' }
        @{ ControlId = 'MS.AAD.3.7v1'; BuiltInControl = 'domainJoinedDevice'; Operator = 'AND' }
        @{ ControlId = 'MS.AAD.3.8v1'; BuiltInControl = 'compliantDevice'; Operator = 'AND' }
        @{ ControlId = 'MS.AAD.3.8v1'; BuiltInControl = 'domainJoinedDevice'; Operator = 'OR' }
    ) {
        $validation = $validations | Where-Object id -EQ $ControlId
        $policy = Get-ManagedDevicePolicy -BuiltInControls @($BuiltInControl) `
            -Operator $Operator -ControlId $ControlId
        $results = [pscustomobject]@{
            Raw = [pscustomobject]@{ conditional_access_policies = @($policy) }
        }

        $analysis = Get-ScAPolicyAnalysis -ControlId $ControlId -Results $results `
            -ValidationSchema $validation

        $analysis.TotalPoliciesFound | Should -Be 1
        $analysis.AllPolicies[0].SettingIssueCount | Should -Be 0
        (Get-ScAActionClassification -PolicyAnalysis $analysis).Action | Should -Be 'NONE'
    }

    It 'rejects <ControlId> when neither managed-device control is present' -ForEach @(
        @{ ControlId = 'MS.AAD.3.7v1' }
        @{ ControlId = 'MS.AAD.3.8v1' }
    ) {
        $validation = $validations | Where-Object id -EQ $ControlId
        $policy = Get-ManagedDevicePolicy -BuiltInControls @('mfa') -ControlId $ControlId
        $results = [pscustomobject]@{
            Raw = [pscustomobject]@{ conditional_access_policies = @($policy) }
        }

        $analysis = Get-ScAPolicyAnalysis -ControlId $ControlId -Results $results `
            -ValidationSchema $validation

        $analysis.TotalPoliciesFound | Should -Be 0
        (Get-ScAActionClassification -PolicyAnalysis $analysis).Action | Should -Be 'CREATE_POLICY'
    }
}
