Import-Module -Name $PSScriptRoot/../ExportEXOProvider.psm1 -Function Get-ScubaSpfRecord, Get-ScubaDkimRecord, Get-ScubaDmarcRecord
Import-Module -Name $PSScriptRoot/../ExportAADProvider.psm1 -Function Get-PrivilegedRole, Get-PrivilegedUser
Import-Module -Name $PSScriptRoot/AADRiskyPermissionsHelper.psm1 -Function Get-ApplicationsWithRiskyPermissions, Get-ServicePrincipalsWithRiskyPermissions, Format-RiskyApplications, Format-RiskyThirdPartyServicePrincipals, Get-ServicePrincipalsWithRiskyDelegatedPermissionClassifications
Import-Module -Name $PSScriptRoot/AADHybridExchangeHelper.psm1 -Function Get-LegacyExchangeServicePrincipal, Get-DedicatedExchangeHybridApplications
Import-Module -Name $PSScriptRoot/AADGroupMembershipHelper.psm1 -Function Get-RiskPolicyGroupMembers
Import-Module -Name $PSScriptRoot/LicenseHelper.psm1 -Function Get-P2LicenseCoverage
Import-Module -Name $PSScriptRoot/EXORestHelper.psm1 -Function Invoke-EXORestMethod
Import-Module -Name $PSScriptRoot/PowerPlatformRestHelper.psm1 -Function Get-PowerPlatformTenantSettingsRest, Get-PowerPlatformEnvironmentsRest, Get-PowerPlatformDlpPoliciesRest, Get-PowerPlatformTenantIsolationRest
Import-Module -Name $PSScriptRoot/TeamsRestHelper.psm1 -Function Get-TeamsMeetingPolicyRest, Get-TeamsTenantFederationConfigurationRest, Get-TeamsClientConfigurationRest, Get-TeamsAppPermissionPolicyRest, Get-TeamsMeetingBroadcastPolicyRest, Get-TeamsM365UnifiedTenantSettingsRest
Import-Module -Name $PSScriptRoot/SPORestHelper.psm1 -Function Get-SPOTenantRest
Import-Module -Name $PSScriptRoot/PowerBIRestHelper.psm1 -Function Get-PowerBITenantSettingsRest
Import-Module -Name $PSScriptRoot/../../Utility/Utility.psm1 -Function Invoke-GraphDirectly, ConvertFrom-GraphHashtable, Invoke-ScubaRestMethod
Import-Module -Name $PSScriptRoot/AADAppManagementPolicyHelper.psm1 -Function Get-AppManagementPoliciesApplyTo
Import-Module -Name $PSScriptRoot/../../Utility/ScubaLogging.psm1 -Function Write-ScubaLog, Trace-ScubaFunction

class CommandTracker {
    [string[]]$SuccessfulCommands = @()
    [string[]]$UnSuccessfulCommands = @()

    [System.Object[]] TryCommand([string]$Command, [hashtable]$CommandArgs, [bool]$SuppressWarning = $false) {
        <#
        .Description
        Wraps the given Command inside a try/catch, run with the provided
        arguments, and tracks successes/failures. Unless otherwise specified,
        ErrorAction defaults to "Stop"
        .Functionality
        Internal
        #>

        if (-Not $CommandArgs.ContainsKey("ErrorAction")) {
            $CommandArgs.ErrorAction = "Stop"
        }

        $isGraphDirect = $false
        $TrackedCommand = $Command
        $Result = @()

        # EXO REST calls are executed through a shared wrapper, but downstream report logic
        # expects the underlying EXO cmdlet name when checking command dependencies.
        if ($Command -eq "Invoke-EXORestMethod" -and $CommandArgs.ContainsKey("CmdletName") -and -not [string]::IsNullOrWhiteSpace($CommandArgs.CmdletName)) {
            $TrackedCommand = $CommandArgs.CmdletName
        }

        # Pre-process command arguments
        if ($CommandArgs.ContainsKey("GraphDirect")) {
            # Check if GraphDirect is set to true, if so set $isGraphDirect to true and remove the key. This will make a Graph API call using Invoke-GraphDirectly
            $isGraphDirect = $CommandArgs['GraphDirect'] -eq $true
            $CommandArgs.Remove("GraphDirect") # Remove GraphDirect as it is not needed for the command, its just a flag to indicate we want to use the Graph API directly

            if (-not $isGraphDirect) {
                # For standard PowerShell commands, remove M365Environment if present
                $CommandArgs.Remove("M365Environment")
            }
        }

        try {
            if ($isGraphDirect) {
                # This will pull the Graph API vice the PowerShell module
                Write-Verbose "Running $($Command) API Call"
                # We set LogErrors to false because we handle the logging of errors here in the TryCommand catch block.
                $ModCommand = Trace-ScubaFunction -FunctionName $TrackedCommand -LogErrors $false -ScriptBlock {
                    Invoke-GraphDirectly -Commandlet $Command @CommandArgs
                }
                $Result = $ModCommand

                # Check if $Result.value exists, if it does, return it if not return just $Result
                if ($Result.value) {
                    $Result = $Result.value
                }
            }
            else {
                Write-Verbose "Running $($Command) with arguments: $($CommandArgs)"
                # We set LogErrors to false because we handle the logging of errors here in the TryCommand catch block.
                $Result = Trace-ScubaFunction -FunctionName $TrackedCommand -LogErrors $false -ScriptBlock {
                    & $Command @CommandArgs
                }
            }

            $this.SuccessfulCommands += $TrackedCommand
        }
        catch {
            if (-not $SuppressWarning) {
                Write-Warning "Error running $($Command): $($_.Exception.Message)`n$($_.ScriptStackTrace)"
            }

            # Trim the absolute repo path from each stack frame so the structured log stays compact and readable.
            $CleanStackTrace = @(
                $_.ScriptStackTrace -split "`r?`n" |
                    ForEach-Object { ($_ -replace '(?i)^\s*at\s+', '') -replace '(?i),\s*.*?[\\/]PowerShell[\\/]ScubaGear[\\/]', ', ' } |
                    Where-Object { $_ }
            )

            # We set the log level to Info here because Write-ScubaLog will track Warning or Error as a terminating error.
            Write-ScubaLog -Message "Error running command '$Command': $($_.Exception.Message)" -Level "Info" -Source "TryCommand" -Data @{
                Command    = $Command
                Error      = $_.Exception.Message
                StackTrace = $CleanStackTrace
            }

            $this.UnSuccessfulCommands += $TrackedCommand
            $Result = @()
        }

        return $Result
    }

    [System.Object[]] TryCommand([string]$Command, [hashtable]$CommandArgs) {
        <#
        .Description
        Wraps the given Command inside a try/catch, run with the provided
        arguments, and tracks successes/failures. SuppressWarning defaults to false.
        .Functionality
        Internal
        #>

        return $this.TryCommand($Command, $CommandArgs, $false)
    }

    [System.Object[]] TryCommand([string]$Command) {
        <#
        .Description
        Wraps the given Command inside a try/catch and tracks successes/
        failures. No command arguments are specified beyond ErrorAction=Stop
        .Functionality
        Internal
        #>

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

function Get-CommandTracker {
    [CommandTracker]::New()
}