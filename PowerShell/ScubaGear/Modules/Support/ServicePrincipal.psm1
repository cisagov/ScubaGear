using module '..\ScubaConfig\ScubaConfig.psm1'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../Permissions/PermissionsHelper.psm1') -Force
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "../Connection/ConnectHelpers.psm1") -Function Connect-GraphHelper, Get-MsalAccessToken -force
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "../Utility/Utility.psm1") -Function Invoke-GraphDirectly, ConvertFrom-GraphHashtable, Invoke-GraphBatchRequest, Invoke-ScubaRestMethod, Get-ScubaGearGraphEndpoint, Get-ScubaGearRestEndpoint, Get-ScubaGearCatalog -force
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "../Providers/ProviderHelpers/PowerPlatformRestHelper.psm1") -Function Get-PowerPlatformBaseUrl, Get-PowerPlatformScope -Force
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath "../Providers/ProviderHelpers/PowerBIRestHelper.psm1") -Function Get-PowerBIBaseUrl, Get-PowerBIScope, Get-PowerBITenantSettingsRest -Force

function Compare-ScubaGearRole {
    <#
    .SYNOPSIS
        Compares the service principal roles against the ScubaGearSPRole array.

    .DESCRIPTION
        Compares directly assigned directory roles against the required roles, returning missing roles and assignments that are not required.

    .PARAMETER ServicePrincipalID
        Used to define the AppID of the service principal that will be checked for roles.

    .PARAMETER Roles
        The roles that are required for the ScubaGear application.

    .PARAMETER M365Environment
        Used to define the environment that the application will be created in. The options are commercial, gcc, gcchigh, dod

    .PARAMETER SkipConnect
        Used to skip the connection to Microsoft Graph.

    .EXAMPLE
        Compare-ScubaGearRole -ServicePrincipalID "AppID" -Roles $ScubaGearSPRole -M365Environment commercial

        This example will compare the service principal roles against the ScubaGearSPRole array.

    .EXAMPLE
        Compare-ScubaGearRole -ServicePrincipalID "AppID" -Roles $ScubaGearSPRole -M365Environment commercial -SkipConnect

        This example will compare the service principal roles against the ScubaGearSPRole array and skip the connection to Microsoft Graph.

    .OUTPUTS
        PSCustomObject containing:
        - RoleName: Name of the role being checked
        - RoleID: ID of the role being checked
        - Missing: Boolean indicating if the role is missing
            - MissingRoles: All required directory roles that are missing
            - CurrentRoles: Current role assignments with assignment IDs
            - ExtraRoles: Directory role assignments not required for the selected products

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
    #>
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ServicePrincipalID,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [string[]]$Roles,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        # Add the SkipConnect parameter
        [Parameter(Mandatory = $false)]
        [switch]$SkipConnect
    )

    $M365Environment = $M365Environment.ToLower()

    # Only connect if not skipping connection
    if (-not $SkipConnect) {
        try {
            $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("RoleManagement.Read.Directory")
            Write-Verbose "Connected to Microsoft Graph in Compare-ScubaGearRole"
        } catch {
            Write-Warning "Failed to connect to Microsoft Graph: $($_.Exception.Message)"
        }
    } else {
        Write-Verbose "Skipping Microsoft Graph connection in Compare-ScubaGearRole"
    }

    $roleAssignments = @((Invoke-GraphDirectly -Commandlet Get-MgRoleManagementDirectoryRoleAssignment -M365Environment $M365Environment -queryParams @{
        '$filter' = "principalId eq '$ServicePrincipalID'"
    }).Value)
    $currentRoles = @(
        foreach ($assignment in $roleAssignments) {
            $assignmentId = if ($assignment.Id) { $assignment.Id } else { $assignment.id }
            $roleDefinitionId = if ($assignment.RoleDefinitionId) { $assignment.RoleDefinitionId } else { $assignment.roleDefinitionId }
            if (-not $assignmentId -or -not $roleDefinitionId) {
                throw "Role assignment for service principal '$ServicePrincipalID' did not include its assignment ID and role definition ID."
            }

            $roleDefinitionResponse = Invoke-GraphDirectly -Commandlet Get-MgRoleManagementDirectoryRoleDefinition `
                -M365Environment $M365Environment -id $roleDefinitionId
            $roleDefinitions = if ($roleDefinitionResponse.PSObject.Properties['Value']) {
                @($roleDefinitionResponse.Value)
            } else {
                @($roleDefinitionResponse)
            }
            $roleDefinition = $roleDefinitions | Where-Object {
                $definitionId = if ($_.Id) { $_.Id } else { $_.id }
                $definitionId -eq $roleDefinitionId
            } | Select-Object -First 1
            if (-not $roleDefinition -or -not $roleDefinition.DisplayName) {
                throw "Could not resolve role definition '$roleDefinitionId' for service principal '$ServicePrincipalID'."
            }

            [PSCustomObject]@{
                RoleName         = $roleDefinition.DisplayName
                RoleDefinitionId = $roleDefinitionId
                AssignmentId     = $assignmentId
            }
        }
    )
    $requiredRoleNames = @($Roles | Select-Object -Unique)
    $currentRoleNames = @($currentRoles | ForEach-Object { $_.RoleName } | Select-Object -Unique)
    $missingRoles = @($requiredRoleNames | Where-Object { $_ -notin $currentRoleNames })
    $missingRoleDefinitions = @(
        foreach ($roleName in $missingRoles) {
            $definitionResponse = Invoke-GraphDirectly -Commandlet Get-MgRoleManagementDirectoryRoleDefinition `
                -M365Environment $M365Environment -queryParams @{ '$filter' = "displayName eq '$roleName'" }
            if ($definitionResponse.PSObject.Properties['Value']) {
                $definitionResponse.Value
            } else {
                $definitionResponse
            }
        }
    )
    $extraRoles = @($currentRoles | Where-Object { $_.RoleName -notin $requiredRoleNames })

    return [PSCustomObject]@{
        RoleName    = if ($missingRoles.Count -eq 1) { $missingRoles[0] } else { $missingRoles }
        RoleID      = @($missingRoleDefinitions | ForEach-Object { $_.Id } | Where-Object { $_ })
        Missing     = ($missingRoles.Count -gt 0)
        MissingRoles = if ($missingRoles.Count -gt 0) { $missingRoles } else { $false }
        CurrentRoles = $currentRoles
        ExtraRoles   = if ($extraRoles.Count -gt 0) { $extraRoles } else { $false }
    }
}

function Compare-ScubaGearPermission {
    <#
    .SYNOPSIS
        Compares the service principal's actual granted permissions against the required permissions.

    .DESCRIPTION
        This function checks the service principal's actual granted permissions (via admin consent) against the required permissions for ScubaGear.
        It does NOT check the app registration manifest (requiredResourceAccess) - only what has been actually granted.
        If the service principal is missing any required permissions or has extra permissions, the function will return them.

    .PARAMETER ServicePrincipalID
        Used to define the AppID of the service principal that will be checked for permissions.

    .PARAMETER AppRoleIDs
        The AppRoleIDs that are required for the ScubaGear application. This can be obtained from the Get-ScubaGearEntraMinimumPermissions function.

    .PARAMETER M365Environment
        Used to define the environment that the application will be created in. The options are commercial, gcc, gcchigh, dod

    .PARAMETER SkipConnect
        Used to skip the connection to Microsoft Graph.

    .PARAMETER SPPerms
        Used to pass in the service principal permissions if already obtained. This can be used to skip the call to Microsoft Graph to get the service principal permissions.

    .PARAMETER ProductNames
        Used to filter the required permissions by product. This can be used to only check for permissions required by specific products. Valid values are "aad", "exo", "sharepoint", "teams", "powerplatform", "securitysuite", "powerbi", and "*". The default is to check for all permissions.

    .EXAMPLE
        Compare-ScubaGearPermission -ServicePrincipalID "AppID" -AppRoleIDs $AppRoleIDs -M365Environment commercial

        This example will compare the service principal permissions against the required permissions.

    .EXAMPLE
        Compare-ScubaGearPermission -ServicePrincipalID "AppID" -AppRoleIDs $AppRoleIDs -M365Environment commercial -SkipConnect

        This example will compare the service principal permissions against the required permissions and skip the connection to Microsoft Graph.

    .EXAMPLE
        Compare-ScubaGearPermission -ServicePrincipalID "AppID" -AppRoleIDs $AppRoleIDs -M365Environment commercial -ProductNames "aad","exo"

        This example will compare the service principal permissions against the required permissions for only Azure AD and Exchange Online.

    .OUTPUTS
        PSCustomObject containing:
        - MissingPermissions: Array of missing permissions
        - ExtraPermissions: Array of extra permissions
        - HasMissingPermissions: Boolean indicating if there are missing permissions
        - HasExtraPermissions: Boolean indicating if there are extra permissions

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
    #>
    param (
        [Parameter(Mandatory = $false)]
        [ValidateNotNullOrEmpty()]
        [string]$ServicePrincipalID,

        [Parameter(Mandatory = $true)]
        [object]$AppRoleIDs,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        [Parameter(Mandatory = $false)]
        [switch]$SkipConnect,

        [Parameter(Mandatory = $false)]
        [Object]$SPPerms,

        [Parameter(Mandatory = $false)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetAllValidProductNames() })]
        [string[]]$ProductNames
    )

    $M365Environment = $M365Environment.ToLower()

    # Only connect if not skipping connection
    if (-not $SkipConnect) {
        try {
            $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("Application.Read.All")
            Write-Verbose "Connected to Microsoft Graph in Compare-ScubaGearPermission"

            # Check actual granted permissions via app role assignments (admin consent status)
            $SPPerms = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipalAppRoleAssignment -M365Environment $M365Environment -id $ServicePrincipalID).Value
        } catch {
            Write-Warning "Failed to connect to Microsoft Graph: $($_.Exception.Message)"
        }
    } else {
        Write-Verbose "Skipping Microsoft Graph connection in Compare-ScubaGearPermission"
    }

    $SPMissingPerms = @()
    $ExtraPerms = @()

    # FILTER AppRoleIDs to only include permissions for the specified products
    if ($ProductNames -and $ProductNames.Count -gt 0) {
        Write-Verbose "Filtering permissions for products: $($ProductNames -join ', ')"
        $FilteredAppRoleIDs = $AppRoleIDs | Where-Object {
            $permProduct = $_.Product
            # Check if any of the permission's products match the requested products
            $match = $false
            foreach ($product in $ProductNames) {
                if ($permProduct -contains $product) {
                    $match = $true
                    break
                }
            }
            $match
        }
    } else {
        # If no ProductNames specified, use all permissions
        $FilteredAppRoleIDs = $AppRoleIDs
    }

    # Handle case where NO application permissions are required (e.g., Security Suite - role-only)
    # Some products only require directory roles and no application permissions
    if ($null -eq $FilteredAppRoleIDs -or $FilteredAppRoleIDs.Count -eq 0) {
        Write-Verbose "No application permissions required for product(s): $($ProductNames -join ', ')"

        # Check if SP has any permissions - if so, they're ALL extra
        if ($null -ne $SPPerms -and $SPPerms.Count -gt 0) {
            Write-Output "Service Principal has $($SPPerms.Count) permissions, but none are required for $($ProductNames -join ', ') (role-only product)."

            # All current permissions are extra
            $ExtraPerms = @()

            # Collect all unique resource IDs
            $uniqueResourceIds = @{}
            foreach ($perm in $SPPerms) {
                $resourceId = if ($perm.resourceId) { $perm.resourceId } else { $perm.ResourceID }
                if ($resourceId -and -not $uniqueResourceIds.ContainsKey($resourceId)) {
                    $uniqueResourceIds[$resourceId] = $true
                }
            }

            # Fetch all service principals in one call
            if ($uniqueResourceIds.Keys.Count -gt 0) {
                $filterConditions = ($uniqueResourceIds.Keys | ForEach-Object { "id eq '$_'" }) -join " or "
                $servicePrincipalsResponse = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal `
                                            -M365Environment $M365Environment `
                                            -queryParams @{ '$filter' = $filterConditions }).Value

                $spLookup = @{}
                foreach ($sp in $servicePrincipalsResponse) {
                    $spLookup[$sp.Id] = $sp
                }
            }

            # Process all current permissions as extra
            foreach ($perm in $SPPerms) {
                $resourceId = if ($perm.resourceId) { $perm.resourceId } else { $perm.ResourceID }
                $appRoleId = if ($perm.appRoleId) { $perm.appRoleId } else { $perm.AppRoleId }

                $graphServicePrincipal = $spLookup[$resourceId]
                if ($graphServicePrincipal) {
                    $APIPermission = $graphServicePrincipal.AppRoles | Where-Object { $_.Id -eq $appRoleId }
                    if ($APIPermission) {
                        $ExtraPerms += $APIPermission.Value
                    }
                }
            }
        } else {
            Write-Output "No application permissions found and none required for $($ProductNames -join ', ') (role-only product)."
        }

        # Return early with results
        $PermissionsObject = [PSCustomObject]@{
            MissingPermissions    = @()
            ExtraPermissions      = $ExtraPerms
            HasMissingPermissions = $false
            HasExtraPermissions   = ($ExtraPerms.Count -gt 0)
        }
        return $PermissionsObject
    }

    # Handle case where service principal has NO permissions at all
    if ($null -eq $SPPerms -or $SPPerms.Count -eq 0) {
        Write-Output "No service principal permissions found, all granted permissions are missing."

        # All filtered permissions are missing
        foreach ($appRole in $FilteredAppRoleIDs) {
            $SPMissingPerms += [PSCustomObject]@{
                InputObject = $appRole.AppRoleID
                resourceAPIAppId = $appRole.resourceAPIAppId
                leastPermissions = $appRole.APIName
            }
        }
    } else {
        # Service principal HAS some permissions - do comparison
        Write-Verbose "Comparing $($FilteredAppRoleIDs.Count) required permissions against $($SPPerms.Count) current permissions"

        # Extract AppRoleID properties for comparison - using filtered list
        $AppRoleIDsList = $FilteredAppRoleIDs | Select-Object -ExpandProperty AppRoleID

        # Handle both camelCase (from batch API) and PascalCase (from SDK) property names
        $SPPermsList = $SPPerms | ForEach-Object {
            if ($_.appRoleId) { $_.appRoleId } else { $_.AppRoleId }
        }

        # Compare the AppRoleIDs array against the service principal permissions
        $Diff = Compare-Object -ReferenceObject $AppRoleIDsList -DifferenceObject $SPPermsList -IncludeEqual -ErrorAction SilentlyContinue

        # Determine if the service principal is missing any permissions
        $SPMissingPerms = $Diff | Where-Object {$_.SideIndicator -eq "<="}
        $SPMissingPerms = $SPMissingPerms | Select-Object InputObject -Unique

        if ($null -ne $FilteredAppRoleIDs -and $null -ne $SPMissingPerms) {
            ForEach ($SPMissingPerm in $SPMissingPerms) {
                # Find the matching object in $FilteredAppRoleIDs (not $AppRoleIDs)
                $matchingAppRole = $FilteredAppRoleIDs | Where-Object { $_.AppRoleID -eq $SPMissingPerm.InputObject } | Select-Object -Unique

                if ($matchingAppRole) {
                    $SPMissingPerm | Add-Member -MemberType NoteProperty -Name resourceAPIAppId -Value $matchingAppRole.resourceAPIAppId -Force
                    $SPMissingPerm | Add-Member -MemberType NoteProperty -Name leastPermissions -Value $matchingAppRole.APIName -Force
                }
            }
        }

        $missingPermsCount = $SPMissingPerms.leastPermissions.Count
        if($missingPermsCount -eq 0){
            Write-Output "Service Principal has all granted permissions (admin consent verified)."
        }else{
            Write-Output "Service Principal is missing $missingPermsCount granted permissions (admin consent required)."
        }

        # Determine if the service principal has any extra permissions
        # ONLY flag as extra if they're NOT needed by ANY of the specified products
        $SPExtraPerms = $Diff | Where-Object {$_.SideIndicator -eq "=>"}

        # Collect all unique resource IDs - handle both property name cases
        $uniqueResourceIds = @{}
        foreach ($ExtraPerm in $SPExtraPerms) {
            $matchingPerm = $SPPerms | Where-Object {
                $appRoleId = if ($_.appRoleId) { $_.appRoleId } else { $_.AppRoleId }
                $appRoleId -eq $($ExtraPerm).InputObject
            }
            $resourceId = if ($matchingPerm.resourceId) { $matchingPerm.resourceId } else { $matchingPerm.ResourceID }
            if ($resourceId -and -not $uniqueResourceIds.ContainsKey($resourceId)) {
                $uniqueResourceIds[$resourceId] = $true
            }
        }

        # Fetch all service principals in one call
        if ($uniqueResourceIds.Keys.Count -gt 0) {
            $filterConditions = ($uniqueResourceIds.Keys | ForEach-Object { "id eq '$_'" }) -join " or "
            $servicePrincipalsResponse = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal `
                                        -M365Environment $M365Environment `
                                        -queryParams @{ '$filter' = $filterConditions }).Value

            $spLookup = @{}
            foreach ($sp in $servicePrincipalsResponse) {
                $spLookup[$sp.Id] = $sp
            }
        }

        # Process extra permissions - only include if NOT needed by specified products
        foreach ($ExtraPerm in $SPExtraPerms) {
            $matchingPerm = $SPPerms | Where-Object {
                $appRoleId = if ($_.appRoleId) { $_.appRoleId } else { $_.AppRoleId }
                $appRoleId -eq $($ExtraPerm).InputObject
            }
            $ExtraSPPermsResourceID = if ($matchingPerm.resourceId) { $matchingPerm.resourceId } else { $matchingPerm.ResourceID }
            $graphServicePrincipal = $spLookup[$ExtraSPPermsResourceID]

            if ($graphServicePrincipal) {
                $APIPermission = $graphServicePrincipal.AppRoles | Where-Object { $_.Id -eq $ExtraPerm.InputObject }

                if ($APIPermission) {
                    $APIPermissionName = $APIPermission.Value

                    # Check if this "extra" permission is actually needed by one of the specified products
                    $neededByRequestedProduct = $false
                    if ($ProductNames -and $ProductNames.Count -gt 0) {
                        $permissionInAllProducts = $AppRoleIDs | Where-Object { $_.APIName -eq $APIPermissionName }
                        foreach ($permDef in $permissionInAllProducts) {
                            foreach ($product in $ProductNames) {
                                if ($permDef.Product -contains $product) {
                                    $neededByRequestedProduct = $true
                                    break
                                }
                            }
                            if ($neededByRequestedProduct) { break }
                        }
                    }

                    # Only add to ExtraPerms if NOT needed by any requested product
                    if (-not $neededByRequestedProduct) {
                        $ExtraPerms += $APIPermissionName
                    }
                }
            }
        }
    }

    # Before returning the results, restructure the object
    $formattedMissingPerms = @()
    foreach ($perm in $SPMissingPerms) {
        $matchingAppRole = $FilteredAppRoleIDs | Where-Object { $_.AppRoleID -eq $perm.InputObject }

        $formattedMissingPerms += [PSCustomObject]@{
            ResourceAPI = $perm.resourceAPIAppId
            Permission  = $perm.leastPermissions
            AppRoleID   = $perm.InputObject
            Product     = $matchingAppRole.Product
        }
    }

    $formattedExtraPerms = @()
    foreach ($perm in $ExtraPerms) {
        if ($perm) {
            $formattedExtraPerms += $perm
        }
    }

    $PermissionsObject = [PSCustomObject]@{
        MissingPermissions    = $formattedMissingPerms
        ExtraPermissions      = $formattedExtraPerms
        HasMissingPermissions = ($formattedMissingPerms.Count -gt 0)
        HasExtraPermissions   = ($formattedExtraPerms.Count -gt 0)
    }

    return $PermissionsObject
}

function Set-ScubaGearRole {
    [CmdletBinding(SupportsShouldProcess = $true)]
    <#
    .SYNOPSIS
        Assigns a service principal to the roles specified by the ScubaGearSPRole parameter.

    .DESCRIPTION
        This function will assign a service principal to the roles specified by the ScubaGearSPRole parameter.

    .PARAMETER ServicePrincipalID
        Used to define the AppID of the service principal that will be added to the roles specified by the ScubaGearSPRole parameter.

    .PARAMETER roleDefinitionID
        The role definition ID that is required for the ScubaGear application. Current roles are defined in the ScubaGearApiCatalog.json file.

    .PARAMETER M365Environment
        Used to define the environment that the application will be created in. The options are commercial, gcc, gcchigh, dod

    .EXAMPLE
        Set-ScubaGearRole -ServicePrincipalID "AppID" -roleDefinitionID "RoleDefinitionID" -M365Environment commercial

        This example will assign the service principal to the roles specified by the roleDefinitionID parameter.

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
    #>
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ServicePrincipalId,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$roleDefinitionID,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        [Parameter(Mandatory = $false)]
        [switch]$SkipConnect
    )

    $M365Environment = $M365Environment.ToLower()

    # Connect to Microsoft Graph
    if (-not $SkipConnect) {
        try {
            $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("RoleManagement.ReadWrite.Directory")
            Write-Verbose "Successfully connected to Microsoft Graph"
        } catch {
            Write-Warning "Failed to connect to Microsoft Graph: $($_.Exception.Message)"
        }
    }

    try {
        # Use PIM role assignment to ensure proper start date and compliance with ScubaGear requirements
        # This creates an active assignment with a defined start date instead of a permanent assignment with no start date
        $startDateTime = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")

        $body = @{
            action = "adminAssign"
            justification = "ScubaGear service principal role assignment"
            roleDefinitionId = $roleDefinitionId
            directoryScopeId = "/"
            principalId = $ServicePrincipalId
            scheduleInfo = @{
                startDateTime = $startDateTime
                expiration = @{
                    type = "noExpiration"
                }
            }
        }

        $target = "Service Principal [$ServicePrincipalId] to Role [$roleDefinitionId] in $M365Environment"

        if ($PSCmdlet.ShouldProcess($target, "Assign service principal to role")) {
            # Use PIM role assignment request to create an active assignment with proper start date
            $Null = Invoke-GraphDirectly -Commandlet New-MgRoleManagementDirectoryRoleAssignmentScheduleRequest -M365Environment $M365Environment -Body $body

            # Get the role definition name
            $RoleName = (Invoke-GraphDirectly -Commandlet Get-MgRoleManagementDirectoryRoleDefinition -M365Environment $M365Environment -id $roleDefinitionID).value.DisplayName
            Write-Output "Assigned service principal to role: $RoleName (Active assignment with start date)"
        }
    } catch {
        Write-Warning "Failed to assign service principal to role $roleDefinitionID : $($_.Exception.Message)"
    }
}

function Get-ScubaGearAppRoleID {
    <#
    .SYNOPSIS
        Retrieves the AppRole IDs for the permissions specified in the ScubaGearSPPermissions parameter.

    .DESCRIPTION
        This function will retrieve the AppRole IDs for the permissions specified in the ScubaGearSPPermissions parameter.

    .PARAMETER ScubaGearSPPermissions
        The permissions that are required for the ScubaGear application. Current permissions are defined in the ScubaGearApiCatalog.json file.

    .PARAMETER M365Environment
        Used to define the environment that the application will be created in. The options are commercial, gcc, gcchigh, dod

    .PARAMETER SkipConnect
        Used to skip the connection to Microsoft Graph.

    .EXAMPLE
        Get-ScubaGearAppRoleID -ScubaGearSPPermissions $ScubaGearSPPermissions -M365Environment commercial
        This example will retrieve the AppRole IDs for the permissions specified in the ScubaGearSPPermissions parameter.

    .EXAMPLE
        Get-ScubaGearAppRoleID -ScubaGearSPPermissions $ScubaGearSPPermissions -M365Environment commercial -SkipConnect
        This example will retrieve the AppRole IDs for the permissions specified in the ScubaGearSPPermissions parameter and skip the connection to Microsoft Graph.

    .OUTPUTS
        PSCustomObject[] - Array of permission objects, each containing:
        - resourceAPIAppId: The resource API application ID (e.g., Microsoft Graph API ID)
        - APIName: The permission name (e.g., 'Directory.Read.All')
        - AppRoleID: The unique GUID for the app role
        - Product: The ScubaGear product that requires this permission (e.g., 'aad', 'exo')

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later

    #>
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [object]$ScubaGearSPPermissions,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        [Parameter(Mandatory = $false)]
        [switch]$SkipConnect
    )

    $M365Environment = $M365Environment.ToLower()

    # Only connect if not skipping connection
    if (-not $SkipConnect) {
        try {
            $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("RoleManagement.Read.Directory")
            Write-Verbose "Connected to Microsoft Graph in Get-ScubaGearAppRoleID"
        } catch {
            Write-Warning "Failed to connect to Microsoft Graph: $($_.Exception.Message)"
        }
    } else {
        Write-Verbose "Skipping Microsoft Graph connection in Get-ScubaGearAppRoleID"
    }

    $AppRoleIDs = @()

    # GCC High/DoD list Exchange.ManageAsApp under two resource app IDs; each needs its own lookup
    $expandedPermissions = foreach ($permission in $ScubaGearSPPermissions) {
        foreach ($resourceId in @($permission.resourceAPIAppId)) {
            [PSCustomObject]@{
                resourceAPIAppId = $resourceId
                leastPermissions = $permission.leastPermissions
                scubaGearProduct = $permission.scubaGearProduct
            }
        }
    }

    # Group permissions by resourceAPIAppId to minimize API calls
    $groupedPermissions = $expandedPermissions | Group-Object -Property resourceAPIAppId

    foreach ($group in $groupedPermissions) {
        $resourceAPIAppId = $group.Name

        try {
            # Fetch the service principal for this resource API
            Write-Verbose "Fetching service principal for $resourceAPIAppId"
            $ProductResource = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                '$filter' = "appId eq '$resourceAPIAppId'"
            }).Value

            if (-not $ProductResource) {
                Write-Warning "Service principal not found for resource API ID: $resourceAPIAppId"
                continue
            }

            # Get all permissions for this resource at once
            foreach ($permission in $group.Group) {
                $APIPermissionNames = $permission.leastPermissions
                $ProductName = $permission.scubaGearProduct  # CAPTURE THIS

                foreach ($ID in $APIPermissionNames) {
                    $AppRoleID = ($ProductResource.AppRoles | Where-Object { $_.Value -eq "$ID" }).id

                    if ($AppRoleID) {
                        # Create a new object for each permission
                        $AppRoleObject = [PSCustomObject]@{
                            resourceAPIAppId = $resourceAPIAppId
                            APIName          = $ID
                            AppRoleID        = $AppRoleID
                            Product          = $ProductName  # ADD THIS
                        }

                        # Add the object to the array
                        $AppRoleIDs += $AppRoleObject
                    } else {
                        Write-Warning "AppRole ID not found for permission: $ID in resource $resourceAPIAppId"
                    }
                }
            }
        } catch {
            Write-Warning "Failed to process permissions for resource API ID $resourceAPIAppId : $($_.Exception.Message)"
        }
    }

    return $AppRoleIDs
}

function Set-AppRegistrationPermission {
    <#
    .SYNOPSIS
        Updates the app registration with the required permissions.

    .DESCRIPTION
        This function will update the app registration with the required permissions. It will also create app role assignments for the service principal.

    .PARAMETER AppID
        Used to define the AppID of the service principal that will be updated with the required permissions.

    .PARAMETER ScubaGearSPPermissions
        The permissions that are required for the ScubaGear application. Current permissions are defined in the ScubaGearApiCatalog.json file.

    .PARAMETER M365Environment
        Used to define the environment that the application will be created in. The options are commercial, gcc, gcchigh, dod

    .EXAMPLE
        Set-AppRegistrationPermission -AppID "AppID" -ScubaGearSPPermissions $ScubaGearSPPermissions -M365Environment commercial

        This example will update the app registration with the required permissions.

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
    #>
    param (
        [Parameter(Mandatory=$true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [array]$ScubaGearSPPermissions,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        [Parameter(Mandatory = $false)]
        [switch]$SkipConnect
    )

    $M365Environment = $M365Environment.ToLower()

    # Connect to Microsoft Graph
    if (-not $SkipConnect) {
        try {
            $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("Application.ReadWrite.All", "AppRoleAssignment.ReadWrite.All")
            Write-Verbose "Successfully connected to Microsoft Graph"
        }
        catch {
            Write-Warning "Failed to connect to Microsoft Graph: $($_.Exception.Message)"
        }
    } else {
        Write-Verbose "Skipping Microsoft Graph connection in Set-AppRegistrationPermission"
    }

    try {
        # Get the app registration
        $appResponse = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
            '$filter' = "appId eq '$AppID'"
        }).Value

        if ($appResponse) {
            # GCC High/DoD list Exchange.ManageAsApp under two resource app IDs; each needs its own entry
            $ScubaGearSPPermissions = @(foreach ($permission in $ScubaGearSPPermissions) {
                foreach ($resourceId in @($permission.resourceAPIAppId)) {
                    [PSCustomObject]@{
                        resourceAPIAppId = $resourceId
                        leastPermissions = $permission.leastPermissions
                        scubaGearProduct = $permission.scubaGearProduct
                    }
                }
            })

            # Build the requiredResourceAccess array
            $requiredResourceAccess = @()
            $resourceAppIds = @{}  # Track resources we've already processed

            # Process each API permission set (grouped by resource API)
            foreach ($permission in $ScubaGearSPPermissions) {
                $resourceAppId = $permission.resourceAPIAppId

                # Skip if we've already processed this resource API to avoid duplicates
                if ($resourceAppIds.ContainsKey($resourceAppId)) {
                    Write-Verbose "Resource API $resourceAppId already processed, combining permissions"
                    continue
                }

                # Mark this resource as processed
                $resourceAppIds[$resourceAppId] = $true

                # Get the service principal for this resource API
                $resourceSP = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                    '$filter' = "appId eq '$resourceAppId'"
                }).Value

                if (!$resourceSP) {
                    Write-Warning "Resource service principal for $resourceAppId not found. Skipping."
                    continue
                }

                # Get all permissions for this resource API across all entries in ScubaGearSPPermissions
                $allPermissionsForResource = $ScubaGearSPPermissions |
                                           Where-Object { $_.resourceAPIAppId -eq $resourceAppId } |
                                           ForEach-Object { $_.leastPermissions } |
                                           Sort-Object -Unique

                $resourceAccessEntries = @()

                # Process each permission for this resource API
                foreach ($permName in $allPermissionsForResource) {
                    # Find the corresponding app role in the resource service principal
                    $appRole = $resourceSP.AppRoles | Where-Object { $_.Value -eq $permName }

                    if ($appRole) {
                        # Add this permission to the resource access entries
                        $resourceAccessEntries += @{
                            id = $appRole.id
                            type = "Role"  # This is for application permissions
                        }
                        Write-Verbose "Added permission $permName for $($resourceSP.DisplayName)"
                    }
                    else {
                        Write-Warning "Permission $permName not found in $($resourceSP.DisplayName)"
                    }
                }

                # Add this resource API and its permissions to the required resource access array
                if ($resourceAccessEntries.Count -gt 0) {
                    $requiredResourceAccess += @{
                        resourceAppId = $resourceAppId
                        resourceAccess = $resourceAccessEntries
                    }
                }
            }

            # Make sure we have at least one item in requiredResourceAccess
            if ($requiredResourceAccess.Count -gt 0) {
                # Update the app registration with the new requiredResourceAccess
                $Body = @{
                    requiredResourceAccess = $requiredResourceAccess
                }

                # Invoke-GraphDirectly will use PATCH method and update the app registration with the new permissions
                Invoke-GraphDirectly -Commandlet Update-MgApplication -Body $Body -M365Environment $M365Environment -id $($appResponse.id)

                Write-Output "Updated app registration with required permissions configuration"

                # Get the service principal for the app registration
                $servicePrincipal = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                    '$filter' = "appId eq '$AppID'"
                }).Value

                # For each resource in requiredResourceAccess, create app role assignments
                foreach ($resource in $requiredResourceAccess) {
                    # Get the resource service principal
                    $resourceSP = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                        '$filter' = "appId eq '$($resource.resourceAppId)'"
                    }).Value

                    if (!$resourceSP) {
                        Write-Warning "Resource service principal for $($resource.resourceAppId) not found. Skipping consent."
                        continue
                    }

                    # For each permission, create an app role assignment
                    foreach ($permission in $resource.resourceAccess) {
                        if ($permission.type -eq "Role") {  # Application permissions only
                            $body = @{
                                principalId = $servicePrincipal.id
                                resourceId = $resourceSP.id
                                appRoleId = $permission.id
                            }

                            # Create the app role assignment
                            try {
                                Invoke-GraphDirectly -Commandlet New-MgServicePrincipalAppRoleAssignedTo -Body $body -M365Environment $M365Environment -id $($servicePrincipal.id)

                                $permName = ($resourceSP.AppRoles | Where-Object { $_.id -eq $permission.id }).Value
                                Write-Output "Granted admin consent for: $permName"
                            }
                            catch {
                                if ($_.Exception.Message -match "Permission entry already exists") {
                                    Write-Verbose "Permission already granted"
                                }
                                else {
                                    Write-Warning "Failed to grant permission: $_"
                                }
                            }
                        }
                    }
                }
                Write-Output "Completed granting admin consent for all permissions"
            }
            else {
                Write-Warning "No valid permissions found to configure. Please check your ScubaGearSPPermissions input."
            }
        }
        else {
            Write-Warning "App registration with AppID '$AppID' not found"
        }
    }
    catch {
        Write-Warning "Failed to update app registration permissions: $_"
        throw
    }
}

function Get-ScubaGearAppPermission {
    <#
    .SYNOPSIS
        Retrieves current permissions for a service principal and compares them to the ScubaGear permissions.

    .DESCRIPTION
        This function will retrieve the current permissions for a service principal and compare them to the ScubaGear permissions based on the specified ProductNames. Uses Graph API batching for optimal performance.

    .PARAMETER AppID
        Used to define the AppID of the service principal that will be checked for permissions. This is the Application (client) ID of the app registration.

    .PARAMETER M365Environment
        Used to define the environment that the application will be created in. The options are commercial, gcc, gcchigh, dod

    .PARAMETER ProductNames
        This allows you to define which products that the Service Principal will be assessing and only compare against those needed permissions.
        Valid options are: 'aad', 'exo', 'sharepoint', 'teams', 'powerplatform', 'securitysuite', 'powerbi', '*' (which includes all products)

    .EXAMPLE
        Get-ScubaGearAppPermission -AppID "AppID" -M365Environment commercial -ProductNames 'aad'

    .EXAMPLE
        Get-ScubaGearAppPermission -AppID "AppID" -M365Environment gcchigh -ProductNames 'aad', 'exo'

    .EXAMPLE
        Get-ScubaGearAppPermission -AppID "AppID" -M365Environment dod -ProductNames '*'

    .OUTPUTS
        PSCustomObject with PSTypeName 'SCuBA.Permissions' containing:
        - AppID: The application ID
        - M365Environment: The environment
        - ProductNames: Products being assessed
        - MissingPermissions: Array of missing permissions
        - ExtraPermissions: Array of extra permissions
        - MissingRoles: Array of missing directory roles
        - ExtraRoles: Unneeded directory role assignment objects, including assignment IDs
        - DelegatedPermissions: Array of delegated permissions (if any)
        - PowerPlatformRegistered: Power Platform registration status
        - PowerBIRegistered: Power BI registration status
        - Status: Overall status message
        - FixPermissionIssues: Command to fix issues (if any exist)

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later

    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        [Parameter(Mandatory = $false)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetAllValidProductNames() })]
        [string[]]$ProductNames = '*'
    )

    $M365Environment = $M365Environment.ToLower()

    try {
        # Connect to Microsoft Graph
        $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("Application.Read.All", "RoleManagement.Read.Directory", "Group.Read.All")
    }
    catch {
        Write-Error "Failed to connect to Microsoft Graph: $($_.Exception.Message)"
        return
    }

    if($ProductNames -contains '*'){
        # Expand to implemented products only
        $ProductNames = @([ScubaConfig]::GetSupportedProducts())
    }

    # Get permissions and roles (these are local operations)
    $ScubaGearSPPermissions = Get-ServicePrincipalPermissions -Environment $M365Environment
    $ScubaGearSPRole = Get-ScubaGearServicePrincipalRole -Product $ProductNames

    # STEP 1: Get the service principal (needed to get its ID)
    $SP = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
        '$filter' = "appId eq '$AppID'"
    }).Value

    if (-not $SP) {
        Write-Error "Service principal with AppID '$AppID' not found"
        return
    }

    # Check Power Platform registration - always check to report current status
    $PowerPlatformCheck = Test-PowerPlatformAppRegistration -AppID $AppID -TenantId $SP.AppOwnerOrganizationId -M365Environment $M365Environment

    # Check Power BI registration - always check to report current status
    $PowerBIState = Get-PowerBIAppRegistrationState -AppID $AppID -ServicePrincipalID $SP.Id -TenantId $SP.AppOwnerOrganizationId -M365Environment $M365Environment
    $PowerBICheck = $PowerBIState.PowerBIRegistered
    $PowerBIGroupMembership = $PowerBIState.GroupMembership

    # STEP 2: Get the application registration
    $appReg = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
        '$filter' = "appId eq '$AppID'"
    }).Value

    if (-not $appReg) {
        Write-Error "Application registration not found for AppID '$AppID'"
        return
    }

    # STEP 3: Get app role assignments
    $SPPermsApplication = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipalAppRoleAssignment -M365Environment $M365Environment -id $SP.Id).Value

    # STEP 4: Get OAuth2 permission grants
    $SPPermsDelegatedConsented = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipalOauth2PermissionGrant -M365Environment $M365Environment -id $SP.Id).Value

    # STEP 3: Collect unique resource IDs - OPTIMIZATION: Use hashtable for O(1) lookups
    Write-Verbose "Collecting unique resource IDs from app role assignments"
    $uniqueResourceIdsHash = @{}
    $uniqueAppIdsHash = @{}

    # Collect resource IDs from app role assignments
    foreach ($assignment in $SPPermsApplication) {
        # Batch API returns lowercase property names
        $resId = $assignment.ResourceId  # if ($assignment.resourceId) { $assignment.resourceId } else { $assignment.ResourceId }
        if ($resId -and -not $uniqueResourceIdsHash.ContainsKey($resId)) {
            $uniqueResourceIdsHash[$resId] = $true
        }
    }
    Write-Verbose "Found $($uniqueResourceIdsHash.Count) unique resource IDs"

    # Collect resource IDs from actual OAuth2 permission grants (delegated permissions)
    if ($SPPermsDelegatedConsented) {
        Write-Verbose "Collecting unique resource IDs from OAuth2 permission grants"
        foreach ($grant in $SPPermsDelegatedConsented) {
            $resId = if ($grant.resourceId) { $grant.resourceId } else { $grant.ResourceId }
            if ($resId -and -not $uniqueResourceIdsHash.ContainsKey($resId)) {
                $uniqueResourceIdsHash[$resId] = $true
            }
        }
        Write-Verbose "Found $($uniqueResourceIdsHash.Count) total unique resource IDs (including OAuth2 grants)"
    }

    # Also collect App IDs from manifest for delegated permission resolution
    $requiredResourceAccess = if ($appReg.requiredResourceAccess) { $appReg.requiredResourceAccess } else { $appReg.RequiredResourceAccess }
    if ($requiredResourceAccess) {
        Write-Verbose "Collecting unique App IDs from manifest for delegated permissions"
        Write-Verbose "Found $($requiredResourceAccess.Count) resource(s) in manifest"
        foreach ($resource in $requiredResourceAccess) {
            $resAppId = if ($resource.resourceAppId) { $resource.resourceAppId } else { $resource.ResourceAppId }
            $resourceAccess = if ($resource.resourceAccess) { $resource.resourceAccess } else { $resource.ResourceAccess }

            # Count permission types for debugging
            $roleCount = @($resourceAccess | Where-Object { ($_.type -eq 'Role') -or ($_.Type -eq 'Role') }).Count
            $scopeCount = @($resourceAccess | Where-Object { ($_.type -eq 'Scope') -or ($_.Type -eq 'Scope') }).Count
            Write-Verbose "  Resource $resAppId has $roleCount Role permission(s) and $scopeCount Scope permission(s)"

            if ($resAppId -and -not $uniqueAppIdsHash.ContainsKey($resAppId)) {
                $uniqueAppIdsHash[$resAppId] = $true
            }
        }
        Write-Verbose "Found $($uniqueAppIdsHash.Count) unique App IDs from manifest"
    } else {
        Write-Verbose "No requiredResourceAccess found in app registration manifest"
    }

    # Build batch request - OPTIMIZATION: Use ArrayList for better performance
    $resourceBatchRequests = [System.Collections.ArrayList]::new()

    # Add requests for service principals by ID - OPTIMIZATION: Use $select to reduce data transfer
    foreach ($resourceId in $uniqueResourceIdsHash.Keys) {
        [void]$resourceBatchRequests.Add(@{
            id = "spById_$resourceId"
            method = "GET"
            url = "/servicePrincipals/$resourceId`?`$select=id,appId,appRoles,oauth2PermissionScopes"
        })
    }

    # Add requests for service principals by AppId
    foreach ($Id in $uniqueAppIdsHash.Keys) {
        [void]$resourceBatchRequests.Add(@{
            id = "spByAppId_$Id"
            method = "GET"
            url = "/servicePrincipals?`$filter=appId eq '$Id'&`$select=id,appId,appRoles,oauth2PermissionScopes"
        })
    }

    # Execute batch request for resource service principals (if any)
    $resourceSPCache = @{}
    $resourceSPByAppIdCache = @{}

    if ($resourceBatchRequests.Count -gt 0) {
        Write-Verbose "Executing batch request for $($resourceBatchRequests.Count) resource service principals"
        $resourceResults = Invoke-GraphBatchRequest -Requests $resourceBatchRequests -M365Environment $M365Environment

        # Parse resource results and build caches - OPTIMIZATION: Keep as hashtables, no PSCustomObject conversion
        Write-Verbose "Parsing resource service principal results"
        foreach ($key in $resourceResults.Keys) {
            $result = $resourceResults[$key]

            if ($result.status -eq 200) {
                if ($key -like "spById_*") {
                    # Direct SP lookup by ID - keep as hashtable
                    $spId = $key -replace '^spById_', ''
                    $resourceSPCache[$spId] = $result.body
                }
                elseif ($key -like "spByAppId_*") {
                    # SP lookup by AppId (returns array) - keep as hashtable
                    $Id = $key -replace '^spByAppId_', ''
                    if ($result.body.value -and $result.body.value.Count -gt 0) {
                        $resourceSP = $result.body.value[0]
                        $resourceSPByAppIdCache[$Id] = $resourceSP
                        # Also add to ID cache
                        $spIdValue = if ($resourceSP.id) { $resourceSP.id } else { $resourceSP.Id }
                        if ($spIdValue) {
                            $resourceSPCache[$spIdValue] = $resourceSP
                        }
                    }
                }
            }
            else {
                Write-Warning "Failed to retrieve resource SP for request '$key': Status $($result.status)"
            }
        }
    }

    # Build list of application permissions from manifest (requiredResourceAccess already retrieved earlier)
    $ManifestAppPermissions = @()
    if ($requiredResourceAccess) {
        foreach ($resource in $requiredResourceAccess) {
            $resourceAccess = if ($resource.resourceAccess) { $resource.resourceAccess } else { $resource.ResourceAccess }
            $appPermissions = $resourceAccess | Where-Object {
                $type = if ($_.type) { $_.type } else { $_.Type }
                $type -eq 'Role'
            }
            foreach ($perm in $appPermissions) {
                $permId = if ($perm.id) { $perm.id } else { $perm.Id }
                $ManifestAppPermissions += $permId
            }
        }
    }

    # Process delegated permissions - only use actual consented grants
    $SPPermsDelegated = $SPPermsDelegatedConsented

    # Create permissions object with SkipConnect to avoid redundant connections
    Write-Verbose "Getting ScubaGear app role IDs"
    $AppRoleIDs = Get-ScubaGearAppRoleID -ScubaGearSPPermissions $ScubaGearSPPermissions -M365Environment $M365Environment -SkipConnect

    # Compare permissions with SkipConnect and cached data
    Write-Verbose "Comparing service principal permissions"
    $SPComparePerms = Compare-ScubaGearPermission -AppRoleIDs $AppRoleIDs -M365Environment $M365Environment -SPPerms $SPPermsApplication -ProductNames $ProductNames -SkipConnect

    # All permissions missing from actual grants go in MissingPermissions
    # Add InManifest property to help Set-ScubaGearAppPermission know what to do
    $SPMissingPerms = @()

    if ($SPComparePerms.HasMissingPermissions) {
        foreach ($missingPerm in $SPComparePerms.MissingPermissions) {
            $inManifest = $ManifestAppPermissions -contains $missingPerm.AppRoleID

            # Add InManifest property to the permission object
            $missingPerm | Add-Member -MemberType NoteProperty -Name 'InManifest' -Value $inManifest -Force
            $SPMissingPerms += $missingPerm
        }
    }

    if ($SPMissingPerms.Count -eq 0) { $SPMissingPerms = $false }

    # Check for required permissions that are granted but NOT in manifest
    # These need to be added to the manifest (they're in "Other permissions granted")
    $PermissionsNotInManifest = @()
    $requiredAppRoleIds = @($AppRoleIDs | ForEach-Object { $_.AppRoleID })
    $grantedAppRoleIds = @($SPPermsApplication | ForEach-Object {
        if ($_.appRoleId) { $_.appRoleId } else { $_.AppRoleId }
    })

    foreach ($requiredRole in $AppRoleIDs) {
        $roleId = $requiredRole.AppRoleID
        # If this permission is required AND granted but NOT in manifest
        if (($grantedAppRoleIds -contains $roleId) -and ($ManifestAppPermissions -notcontains $roleId) -and ($PermissionsNotInManifest -notcontains $requiredRole.APIName)) {
            Write-Verbose "Found required permission granted but not in manifest: $($requiredRole.APIName)"
            $PermissionsNotInManifest += $requiredRole.APIName
        }
    }

    if ($PermissionsNotInManifest.Count -eq 0) { $PermissionsNotInManifest = $false }

    # Get extra permissions from actual grants
    $SPExtraPerms = if ($SPComparePerms.HasExtraPermissions) { $SPComparePerms.ExtraPermissions } else { @() }

    # Also check manifest for application permissions that aren't consented and aren't needed
    if ($requiredResourceAccess) {
        Write-Verbose "Checking manifest for unconsented application permissions"
        $grantedAppRoleIds = @($SPPermsApplication | ForEach-Object {
            if ($_.appRoleId) { $_.appRoleId } else { $_.AppRoleId }
        })
        $requiredAppRoleIds = @($AppRoleIDs | ForEach-Object { $_.AppRoleID })

        foreach ($resource in $requiredResourceAccess) {
            $resourceAccess = if ($resource.resourceAccess) { $resource.resourceAccess } else { $resource.ResourceAccess }
            $resAppId = if ($resource.resourceAppId) { $resource.resourceAppId } else { $resource.ResourceAppId }

            $appPermissions = @($resourceAccess | Where-Object {
                ($_.type -eq 'Role') -or ($_.Type -eq 'Role')
            })

            foreach ($appPerm in $appPermissions) {
                $permId = if ($appPerm.id) { $appPerm.id } else { $appPerm.Id }

                # If this permission is in manifest but NOT granted AND NOT required
                if (($grantedAppRoleIds -notcontains $permId) -and ($requiredAppRoleIds -notcontains $permId)) {
                    Write-Verbose "Found unconsented application permission in manifest: $permId"

                    # Look up the permission name
                    $resourceSP = $resourceSPByAppIdCache[$resAppId]
                    if ($resourceSP) {
                        $appRoles = if ($resourceSP.appRoles) { $resourceSP.appRoles } else { $resourceSP.AppRoles }
                        $appRole = $appRoles | Where-Object {
                            $roleId = if ($_.id) { $_.id } else { $_.Id }
                            $roleId -eq $permId
                        }
                        if ($appRole) {
                            $permName = if ($appRole.value) { $appRole.value } else { $appRole.Value }
                            if ($SPExtraPerms -isnot [array]) { $SPExtraPerms = @() }
                            if ($SPExtraPerms -notcontains $permName) {
                                Write-Verbose "Adding unconsented permission to extra list: $permName"
                                $SPExtraPerms += $permName
                            }
                        }
                    }
                }
            }
        }
    }

    if ($SPExtraPerms.Count -eq 0) { $SPExtraPerms = $false }

    # Process delegated permissions - check both consented grants AND manifest
    $DelegatedPerms = $false
    $scopeList = @()

    # First, get scopes from consented grants
    if ($SPPermsDelegated -and $SPPermsDelegated.Count -gt 0) {
        foreach ($grant in $SPPermsDelegated) {
            $scope = if ($grant.scope) { $grant.scope } else { $grant.Scope }
            if ($scope) {
                $scopeList += $scope -split ' '
            }
        }
    }

    # Also check manifest for delegated (Scope type) permissions even if not consented
    if ($requiredResourceAccess) {
        Write-Verbose "Checking manifest for delegated (Scope type) permissions"
        foreach ($resource in $requiredResourceAccess) {
            $resourceAccess = if ($resource.resourceAccess) { $resource.resourceAccess } else { $resource.ResourceAccess }
            $delegatedPermissions = @($resourceAccess | Where-Object {
                ($_.type -eq 'Scope') -or ($_.Type -eq 'Scope')
            })

            # If there are any Scope-type permissions, we need to flag them
            if ($delegatedPermissions -and $delegatedPermissions.Count -gt 0) {
                Write-Verbose "Found $($delegatedPermissions.Count) delegated permission(s) in manifest"

                # For each delegated permission, get its name from the resource SP
                $resAppId = if ($resource.resourceAppId) { $resource.resourceAppId } else { $resource.ResourceAppId }
                Write-Verbose "Looking up resource SP for AppId: $resAppId"

                $resourceSP = $resourceSPByAppIdCache[$resAppId]

                if ($resourceSP) {
                    Write-Verbose "Found resource SP in cache for $resAppId"
                    foreach ($delegatedPerm in $delegatedPermissions) {
                        $permId = if ($delegatedPerm.id) { $delegatedPerm.id } else { $delegatedPerm.Id }
                        $oauth2Scopes = if ($resourceSP.oauth2PermissionScopes) { $resourceSP.oauth2PermissionScopes } else { $resourceSP.Oauth2PermissionScopes }
                        $scopeDetail = $oauth2Scopes | Where-Object {
                            $scopeId = if ($_.id) { $_.id } else { $_.Id }
                            $scopeId -eq $permId
                        }
                        if ($scopeDetail) {
                            $scopeValue = if ($scopeDetail.value) { $scopeDetail.value } else { $scopeDetail.Value }
                            Write-Verbose "Adding delegated permission: $scopeValue"
                            $scopeList += $scopeValue
                        } else {
                            Write-Verbose "Could not find scope detail for permission ID: $permId"
                        }
                    }
                } else {
                    Write-Warning "Resource SP not found in cache for AppId: $resAppId. Delegated permissions cannot be resolved. Run with -Verbose for details."
                    Write-Verbose "Available cache keys: $($resourceSPByAppIdCache.Keys -join ', ')"
                }
            }
        }
    }

    if ($scopeList.Count -gt 0) {
        $DelegatedPerms = ($scopeList | Select-Object -Unique)
    }

    # Process Service Principal for extra permissions
    $ExtraPermsWithDetails = @()
    if ($SPExtraPerms -ne $false -and @($SPExtraPerms).Count -gt 0) {
        foreach ($extraPermName in $SPExtraPerms) {
            foreach ($assignment in $SPPermsApplication) {
                # Use cached resource SP
                $resId = if ($assignment.resourceId) { $assignment.resourceId } else { $assignment.ResourceId }
                $resourceSP = $resourceSPCache[$resId]
                if ($resourceSP) {
                    $appRoles = if ($resourceSP.appRoles) { $resourceSP.appRoles } else { $resourceSP.AppRoles }
                    $assignmentAppRoleId = if ($assignment.appRoleId) { $assignment.appRoleId } else { $assignment.AppRoleId }

                    $appRole = $appRoles | Where-Object {
                        $roleId = if ($_.id) { $_.id } else { $_.Id }
                        $roleId -eq $assignmentAppRoleId
                    }

                    if ($appRole) {
                        $roleValue = if ($appRole.value) { $appRole.value } else { $appRole.Value }
                        if ($roleValue -eq $extraPermName) {
                            $assignmentId = if ($assignment.id) { $assignment.id } else { $assignment.Id }
                            $ExtraPermsWithDetails += [PSCustomObject]@{
                                PermissionName = $extraPermName
                                AssignmentId = $assignmentId
                                ResourceId = $resId
                                AppRoleId = $assignmentAppRoleId
                            }
                            break
                        }
                    }
                }
            }
        }
    }

    # Compare the service principal to the directory roles
    Write-Verbose "Comparing service principal roles"
    $SPRoleAssignment = Compare-ScubaGearRole -ServicePrincipalID $SP.Id -Roles @($ScubaGearSPRole) -M365Environment $M365Environment -SkipConnect
    $MissingRoleNames = @(
        if ($SPRoleAssignment.PSObject.Properties['MissingRoles'] -and $SPRoleAssignment.MissingRoles -ne $false) {
            $SPRoleAssignment.MissingRoles
        } elseif ($SPRoleAssignment.Missing -eq $true) {
            $SPRoleAssignment.RoleName
        }
    )
    # Keep the result as an array so Count checks also work for one role in Windows PowerShell 5.1.
    $ExtraRoleAssignments = @(
        if ($SPRoleAssignment.PSObject.Properties['ExtraRoles'] -and $SPRoleAssignment.ExtraRoles -ne $false) {
            $SPRoleAssignment.ExtraRoles
        }
    )

    # Check if Power Platform is registered (only if it's in the product list)
    $powerPlatformOK = $true
    if ($ProductNames -contains 'powerplatform' -and $PowerPlatformCheck -eq $false) {
        $powerPlatformOK = $false
    }
    # Also check if Power Platform is registered but not needed
    if ($PowerPlatformCheck -eq $true -and $ProductNames -notcontains 'powerplatform') {
        $powerPlatformOK = $false
    }

     # Check if Power BI is configured (only if it's in the product list)
    $powerBIOK = $true
    if ($ProductNames -contains 'powerbi' -and $PowerBICheck -eq $false) {
        $powerBIOK = $false
    }
    if ($ProductNames -notcontains 'powerbi' -and $PowerBIGroupMembership -ne $false) {
        $powerBIOK = $false
    }

    # Create Status based on all conditions with detailed information
    if (($SPMissingPerms -eq $false) -and ($PermissionsNotInManifest -eq $false) -and ($SPExtraPerms -eq $false) -and ($DelegatedPerms -eq $false) -and (-not $SPRoleAssignment.Missing) -and ($ExtraRoleAssignments.Count -eq 0) -and ($powerPlatformOK -eq $true) -and ($powerBIOK -eq $true)) {
        $Status = "No action needed, service principal is setup correctly."
    } else {
        $statusParts = @()

        # Add missing permissions details - separate by InManifest property
        if ($SPMissingPerms -ne $false -and @($SPMissingPerms).Count -gt 0) {
            # Separate into not in manifest vs in manifest
            $notInManifest = @($SPMissingPerms | Where-Object { -not $_.InManifest })
            $inManifest = @($SPMissingPerms | Where-Object { $_.InManifest })

            if ($notInManifest.Count -gt 0) {
                $notInManifestList = ($notInManifest | ForEach-Object { $_.Permission } | Select-Object -Unique) -join ', '
                $statusParts += "add missing permissions [$notInManifestList] to the manifest and grant admin consent"
            }

            if ($inManifest.Count -gt 0) {
                $inManifestList = ($inManifest | ForEach-Object { $_.Permission } | Select-Object -Unique) -join ', '
                $statusParts += "grant admin consent for permissions [$inManifestList]"
            }
        }

        # Add permissions that are granted but not in manifest
        if ($PermissionsNotInManifest -ne $false -and @($PermissionsNotInManifest).Count -gt 0) {
            $permNotInManifestList = $PermissionsNotInManifest -join ', '
            $statusParts += "add granted permissions [$permNotInManifestList] to the manifest"
        }

        # Add extra permissions details
        if ($SPExtraPerms -ne $false -and @($SPExtraPerms).Count -gt 0) {
            $extraPermsList = $SPExtraPerms -join ', '
            $statusParts += "remove extra permissions [$extraPermsList]"
        }

        # Add delegated permissions warning - use friendly names for display
        if ($DelegatedPerms -ne $false -and @($DelegatedPerms).Count -gt 0) {
            $statusParts += "remove delegated permissions [$($DelegatedPerms -join ', ')]"
        }

        # Add missing roles details
        if ($MissingRoleNames.Count -gt 0) {
            $statusParts += "assign missing role(s) [$($MissingRoleNames -join ', ')]"
        }

        if ($ExtraRoleAssignments.Count -gt 0) {
            $extraRoleNames = @($ExtraRoleAssignments | ForEach-Object { $_.RoleName } | Select-Object -Unique)
            $statusParts += "remove unneeded directory role assignment(s) [$($extraRoleNames -join ', ')]"
        }

        # Add Power Platform registration status if it's registered but not in the product list
        if ($PowerPlatformCheck -eq $true -and $ProductNames -notcontains 'powerplatform') {
            $statusParts += "remove Power Platform registration (not required for selected products)"
        }
        elseif ($PowerPlatformCheck -eq $false -and $ProductNames -contains 'powerplatform') {
            $statusParts += "register the app with Power Platform"
        }

        # Add Power BI registration status
        if ($PowerBICheck -eq $false -and $ProductNames -contains 'powerbi') {
            $statusParts += "configure Power BI read-only admin API access (add service principal to allowed Entra security group)"
        }
        elseif ($PowerBIGroupMembership -eq $true -and $ProductNames -notcontains 'powerbi') {
            $statusParts += "remove service principal from Power BI read-only admin API allowed security group(s) (not required for selected products)"
        }
        elseif ($null -eq $PowerBIGroupMembership -and $ProductNames -notcontains 'powerbi') {
            $statusParts += "verify Power BI allowed-group membership (status check failed; see warnings)"
        }

        # Combine all parts
        if ($statusParts.Count -gt 0) {
            $Status = "Action needed: " + ($statusParts -join '; ') + ". See FixPermissionIssues for resolution."
        } else {
            $Status = "Action needed, see FixPermissionIssues"
        }
    }

    # Build output object for pipeline
    $InputObject = [PSCustomObject]@{
        PSTypeName               = 'SCuBA.Permissions'
        AppID                    = $AppID
        M365Environment          = $M365Environment
        ProductNames             = $ProductNames
        ServicePrincipalID       = $SP.Id
        MissingPermissions       = $SPMissingPerms
        PermissionsNotInManifest = $PermissionsNotInManifest
        ExtraPermissions         = $SPExtraPerms
        ExtraPermissionsDetails  = if ($ExtraPermsWithDetails.Count -gt 0) { $ExtraPermsWithDetails } else { $false }
        DelegatedPermissions     = $DelegatedPerms
        MissingRoles             = if ($MissingRoleNames.Count -gt 0) { $MissingRoleNames } else { $False }
        ExtraRoles               = if ($ExtraRoleAssignments.Count -gt 0) { $ExtraRoleAssignments } else { $False }
        PowerPlatformRegistered  = $PowerPlatformCheck
        PowerBIRegistered        = $PowerBICheck
        PowerBIGroupMembership   = $PowerBIGroupMembership
        ScubaGearSPPermissions   = $ScubaGearSPPermissions
        CurrentPermissions       = $SPPermsApplication
        CurrentDelegatedGrants   = $SPPermsDelegated
        AppRoleIDs               = $AppRoleIDs
        Status                   = $Status
    }

    # Output the object for pipeline use
    if($InputObject.MissingPermissions -or $InputObject.PermissionsNotInManifest -or $InputObject.ExtraPermissions -or $InputObject.MissingRoles -or $InputObject.ExtraRoles -or $InputObject.DelegatedPermissions -or ($InputObject.PowerPlatformRegistered -eq $false -and $InputObject.ProductNames -contains 'powerplatform') -or ($InputObject.PowerPlatformRegistered -eq $true -and $InputObject.ProductNames -notcontains 'powerplatform') -or ($InputObject.PowerBIRegistered -eq $false -and $InputObject.ProductNames -contains 'powerbi') -or ($InputObject.ProductNames -notcontains 'powerbi' -and $InputObject.PowerBIGroupMembership -ne $false)) {
        # Add new property to $InputObject for FixPermissionIssues
        $ProductNamesString = ($ProductNames | ForEach-Object { "'$_'" }) -join ', '
        $InputObject | Add-Member -MemberType NoteProperty -Name FixPermissionIssues -Value "Get-ScubaGearAppPermission -AppID $AppID -M365Environment $M365Environment -ProductNames $ProductNamesString | Set-ScubaGearAppPermission" -Force
    }

    return $InputObject
}

function Set-ScubaGearAppPermission {
    <#
    .SYNOPSIS
        Applies missing permissions and roles to a service principal, based on piped input from Get-ScubaGearAppPermission or direct parameters.

    .DESCRIPTION
        This function can work in two ways:
        1. Accept piped input from Get-ScubaGearAppPermission (automatic mode)
        2. Accept direct parameters for standalone operation (manual mode)

    .PARAMETER InputObject
        The object output from Get-ScubaGearAppPermission, containing AppID, M365Environment, MissingPermissions, MissingRoles, and any unneeded directory role assignments.
        Remediation removes roles not required by the selected products, regardless of who assigned them.
        Used when piping from Get-ScubaGearAppPermission.

    .PARAMETER AppID
        The Application (client) ID of the service principal. Required when not using pipeline.

    .PARAMETER M365Environment
        The Microsoft 365 environment. Required when not using pipeline.
        Valid values are: commercial, gcc, gcchigh, dod

    .PARAMETER ProductNames
        Products to configure permissions for. Required when not using pipeline.
        Valid values are: 'aad', 'exo', 'sharepoint', 'teams', 'powerplatform', 'securitysuite', 'powerbi', '*'

    .EXAMPLE
        Get-ScubaGearAppPermission -AppID "AppID" -M365Environment commercial -ProductNames "aad" | Set-ScubaGearAppPermission
        Pipeline mode - uses InputObject from Get-ScubaGearAppPermission

    .EXAMPLE
        Set-ScubaGearAppPermission -AppID "00000000-0000-0000-0000-000000000000" -M365Environment commercial -ProductNames 'aad', 'exo'
        Standalone mode - directly fix permissions for specified products

    .EXAMPLE
        Set-ScubaGearAppPermission -AppID "AppID" -M365Environment commercial -ProductNames '*' -WhatIf
        Standalone mode with WhatIf - shows what changes would be made

    .OUTPUTS
        None. Outputs status messages to the console.

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
    #>
   [CmdletBinding(
        SupportsShouldProcess = $true,
        ConfirmImpact = 'High',
        DefaultParameterSetName = 'Standalone'
    )]
    param(
        # Pipeline parameter set
        [Parameter(
            ValueFromPipeline = $true,
            Mandatory = $true,
            ParameterSetName = 'Pipeline'
        )]
        [PSCustomObject]$InputObject,

        # Standalone parameter set
        [Parameter(
            Mandatory = $true,
            ParameterSetName = 'Standalone'
        )]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(
            Mandatory = $true,
            ParameterSetName = 'Standalone'
        )]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        [Parameter(
            Mandatory = $false,
            ParameterSetName = 'Standalone'
        )]
        [ValidateScript({ $_ -in [ScubaConfig]::GetAllValidProductNames() })]
        [string[]]$ProductNames = '*'
    )

    Begin {
        Write-Verbose "Starting Set-ScubaGearAppPermission process"
        $script:changesMade = $false
        $script:lastAppID = $null
    }

    process {
        # Determine which parameter set is being used
        if ($PSCmdlet.ParameterSetName -eq 'Standalone') {
            Write-Verbose "Running in standalone mode - fetching current permissions"

            # Call Get-ScubaGearAppPermission to build the InputObject
            try {
                $InputObject = Get-ScubaGearAppPermission -AppID $AppID -M365Environment $M365Environment -ProductNames $ProductNames

                if (-not $InputObject) {
                    Write-Warning "Failed to retrieve current permissions for AppID $AppID"
                    return
                }
            }
            catch {
                Write-Error "Failed to retrieve permissions: $($_.Exception.Message)"
                return
            }
        }
        else {
            Write-Verbose "Running in pipeline mode - using provided InputObject"
        }

        # Lets set some variables
        $AppID = $InputObject.AppID
        $M365Environment = $InputObject.M365Environment
        $MissingPermissions = $InputObject.MissingPermissions
        $PermissionsNotInManifest = $InputObject.PermissionsNotInManifest
        $ExtraPermissions = $InputObject.ExtraPermissions
        $ExtraPermissionsDetails = $InputObject.ExtraPermissionsDetails
        $delegatedPermissions = $InputObject.DelegatedPermissions
        $CurrentDelegatedGrants = $InputObject.CurrentDelegatedGrants
        $MissingRoles = $InputObject.MissingRoles
        # Keep the result as an array so Count checks also work for one role in Windows PowerShell 5.1.
        $DetectedExtraRoles = @(
            if ($InputObject.PSObject.Properties['ExtraRoles'] -and $InputObject.ExtraRoles -ne $false) {
                $InputObject.ExtraRoles
            }
        )
        $ServicePrincipalID = $InputObject.ServicePrincipalID
        $ScubaGearSPPermissions = $InputObject.ScubaGearSPPermissions
        $CurrentPermissions = $InputObject.CurrentPermissions
        $AppRoleIDs = $InputObject.AppRoleIDs
        $PowerPlatformRegistered = $InputObject.PowerPlatformRegistered
        $PowerBIRegistered = $InputObject.PowerBIRegistered
        $PowerBIGroupMembership = if ($InputObject.PSObject.Properties['PowerBIGroupMembership']) {
            $InputObject.PowerBIGroupMembership
        } else {
            ($PowerBIRegistered -eq $true)
        }

        if (-not $AppID -or -not $M365Environment) {
            Write-Warning "AppID and M365Environment are required."
            return
        }

        # Check if there's anything to fix - use @() to ensure Count works with single items
        $hasDelegatedPerms = ($delegatedPermissions -ne $false -and @($delegatedPermissions).Count -gt 0)
        # Check both ExtraPermissions (includes manifest-only) and ExtraPermissionsDetails (consented only)
        $hasExtraPerms = (($ExtraPermissions -ne $false -and @($ExtraPermissions).Count -gt 0) -or ($ExtraPermissionsDetails -ne $false -and @($ExtraPermissionsDetails).Count -gt 0))
        $hasMissingPerms = ($MissingPermissions -ne $false -and @($MissingPermissions).Count -gt 0)
        $hasPermsNotInManifest = ($PermissionsNotInManifest -ne $false -and @($PermissionsNotInManifest).Count -gt 0)
        $hasMissingRoles = ($MissingRoles -ne $false -and @($MissingRoles).Count -gt 0)
        $RoleAssignmentsToRemove = @()
        if ($DetectedExtraRoles.Count -gt 0) {
            if (-not $InputObject.ProductNames -or @($InputObject.ProductNames).Count -eq 0) {
                Write-Warning "Cannot determine required directory roles without ProductNames; skipping extra-role removal."
            } else {
                # Recheck against this run's products before removing any reported extra role.
                $RequiredRoleNames = @(Get-ScubaGearServicePrincipalRole -Product $InputObject.ProductNames -Environment $M365Environment)
                $RoleAssignmentsToRemove = @(
                    $DetectedExtraRoles | Where-Object {
                        $_.RoleName -notin $RequiredRoleNames
                    }
                )
            }
        }
        $hasExtraRoles = $RoleAssignmentsToRemove.Count -gt 0
        $needsPowerPlatform = ($PowerPlatformRegistered -eq $false)
        $hasUnwantedPowerPlatform = ($PowerPlatformRegistered -eq $true -and $InputObject.ProductNames -notcontains 'powerplatform')
        $needsPowerBI = ($InputObject.PSObject.Properties['PowerBIRegistered'] -and $InputObject.PowerBIRegistered -eq $false -and $InputObject.ProductNames -contains 'powerbi')
        $hasUnwantedPowerBI = ($InputObject.ProductNames -notcontains 'powerbi' -and $PowerBIGroupMembership -ne $false)

        # Check if anything needs to be done
        $needsChanges = $hasDelegatedPerms -or $hasExtraPerms -or $hasMissingPerms -or $hasPermsNotInManifest -or $hasMissingRoles -or $hasExtraRoles -or $needsPowerPlatform -or $hasUnwantedPowerPlatform -or $needsPowerBI -or $hasUnwantedPowerBI

        if (-not $needsChanges) {
            Write-Output "No changes needed - service principal is already configured correctly."
            return
        }

        # Track that we're making changes
        $script:changesMade = $true
        $script:lastAppID = $AppID

        # Only connect if we're actually making changes (not in WhatIf mode)
        if (-not $WhatIfPreference) {
            try {
                $allScopes = @("Application.ReadWrite.All", "AppRoleAssignment.ReadWrite.All", "RoleManagement.ReadWrite.Directory", "Group.ReadWrite.All")
                $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes $allScopes
                Write-Verbose "Successfully connected to Microsoft Graph"
            } catch {
                Write-Warning "Failed to connect to Microsoft Graph: $($_.Exception.Message)"
                return
            }
        }

        $target = "Service Principal [$AppID] in $M365Environment"

        # STEP 1: Remove delegated permissions
        if ($delegatedPermissions -ne $false -and $hasDelegatedPerms) {
            if ($PSCmdlet.ShouldProcess($target, "Remove delegated permissions: $($delegatedPermissions -join ', ')")) {
                try {
                    Write-Verbose "Removing delegated permissions from service principal"

                    # Part 1: Remove OAuth2 permission grants (consented delegated permissions)
                    if ($CurrentDelegatedGrants -and $CurrentDelegatedGrants.Count -gt 0) {
                        Write-Verbose "Removing $($CurrentDelegatedGrants.Count) delegated permission grant(s)"

                        foreach ($grant in $CurrentDelegatedGrants) {
                            try {
                                Invoke-GraphDirectly -Commandlet Remove-MgOauth2PermissionGrant -M365Environment $M365Environment -id $grant.Id
                                Write-Verbose "Removed OAuth2 grant: $($grant.Id) with scopes: $($grant.Scope)"
                            } catch {
                                Write-Warning "Failed to remove OAuth2 grant $($grant.Id): $($_.Exception.Message)"
                            }
                        }
                        Write-Output "Removed consented delegated permissions"
                    }

                    # Part 2: Remove delegated (Scope) permissions from app registration manifest
                    Write-Verbose "Removing delegated (Scope type) permissions from app registration manifest"
                    $appResponse = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
                        '$filter' = "appId eq '$AppID'"
                    }).Value

                    if ($appResponse -and $appResponse.requiredResourceAccess) {
                        $updatedResourceAccess = @()

                        foreach ($resource in $appResponse.requiredResourceAccess) {
                            # Keep only Role-type permissions, filter out ALL Scope-type
                            $filteredAccess = @($resource.resourceAccess | Where-Object {
                                ($_.type -eq 'Role') -or ($_.Type -eq 'Role')
                            })

                            # Only include this resource if it still has Role permissions
                            if ($filteredAccess.Count -gt 0) {
                                $resourceAccessArray = @()
                                foreach ($access in $filteredAccess) {
                                    $resourceAccessArray += @{
                                        id = $access.id
                                        type = $access.type
                                    }
                                }

                                $updatedResourceAccess += @{
                                    resourceAppId = $resource.resourceAppId
                                    resourceAccess = $resourceAccessArray
                                }
                            }
                        }

                        $Body = @{
                            requiredResourceAccess = $updatedResourceAccess
                        }

                        $null =Invoke-GraphDirectly -Commandlet Update-MgApplication -Body $Body -M365Environment $M365Environment -id $appResponse.id
                        Write-Output "Removed delegated permissions from app registration manifest"
                    }
                } catch {
                    Write-Warning "Failed to remove delegated permissions: $($_.Exception.Message)"
                }
            } else {
                if ($delegatedPermissions -and @($delegatedPermissions).Count -gt 0) {
                    Write-Output "WhatIf: Would remove delegated permissions: $($delegatedPermissions -join ', ')"
                }
            }
        }

        # STEP 2a: Remove extra permissions (both consented and manifest-only)
        if ($hasExtraPerms) {
            if ($PSCmdlet.ShouldProcess($target, "Remove extra permissions: $($ExtraPermissions -join ', ')")) {
                try {
                    Write-Verbose "Removing extra permissions from service principal"

                    # Part 1: Remove app role assignments (admin consent) - only for consented extra permissions
                    if ($ExtraPermissionsDetails -ne $false -and @($ExtraPermissionsDetails).Count -gt 0) {
                        foreach ($extraPerm in $ExtraPermissionsDetails) {
                            $deleteUri = (Get-ScubaGearGraphEndpoint -CmdletName Remove-MgServicePrincipalAppRoleAssignment -Environment $M365Environment -Id $ServicePrincipalID) + '/' + $extraPerm.AssignmentId
                            Invoke-GraphDirectly -Uri $deleteUri -Method DELETE
                            Write-Output "Removed consented extra permission: $($extraPerm.PermissionName)"
                        }
                    }

                    # Part 2: Remove ALL extra permissions from app registration manifest
                    Write-Verbose "Removing extra permissions from app registration manifest"
                    $appResponse = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
                        '$filter' = "appId eq '$AppID'"
                    }).Value

                    if ($appResponse -and $appResponse.requiredResourceAccess) {
                        # Build list of AppRoleIds to remove
                        $extraAppRoleIds = @()

                        # First, add AppRoleIds from ExtraPermissionsDetails (consented extras)
                        if ($ExtraPermissionsDetails -ne $false -and @($ExtraPermissionsDetails).Count -gt 0) {
                            foreach ($extraPerm in $ExtraPermissionsDetails) {
                                $extraAppRoleIds += $extraPerm.AppRoleId
                                Write-Verbose "Adding consented extra AppRoleId: $($extraPerm.AppRoleId) ($($extraPerm.PermissionName))"
                            }
                        }

                        # Second, find unconsented extras in manifest by resolving permission names
                        # We need to query Microsoft Graph API for each resource to get permission names
                        $extraPermNames = if ($ExtraPermissions -is [array]) { $ExtraPermissions } else { @($ExtraPermissions) }

                        # Look through manifest to find App Role IDs for permission names
                        foreach ($resource in $appResponse.requiredResourceAccess) {
                            $resAppId = if ($resource.resourceAppId) { $resource.resourceAppId } else { $resource.ResourceAppId }
                            $resourceAccess = if ($resource.resourceAccess) { $resource.resourceAccess } else { $resource.ResourceAccess }

                            # Skip if no resource app ID
                            if (-not $resAppId) {
                                Write-Verbose "Skipping resource with null AppId"
                                continue
                            }

                            # Get the resource service principal to resolve permission names
                            Write-Verbose "Querying resource SP for AppId: $resAppId"
                            $resourceSPResult = Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{ '$filter' = "appId eq '$resAppId'" }
                            $resourceSP = if ($resourceSPResult.Value) { $resourceSPResult.Value[0] } else { $resourceSPResult }

                            if ($resourceSP -and $resourceSP.appRoles) {
                                foreach ($access in $resourceAccess) {
                                    $accessId = if ($access.id) { $access.id } else { $access.Id }
                                    $accessType = if ($access.type) { $access.type } else { $access.Type }

                                    # Only process Role-type permissions
                                    if ($accessType -eq 'Role') {
                                        # Find the permission name for this AppRoleId
                                        $appRole = $resourceSP.appRoles | Where-Object { $_.id -eq $accessId }
                                        if ($appRole -and $extraPermNames -contains $appRole.value) {
                                            if ($extraAppRoleIds -notcontains $accessId) {
                                                $extraAppRoleIds += $accessId
                                                Write-Verbose "Adding unconsented extra AppRoleId from manifest: $accessId ($($appRole.value))"
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Write-Verbose "Total extra AppRoleIds to remove: $($extraAppRoleIds.Count)"

                        $updatedResourceAccess = @()

                        foreach ($resource in $appResponse.requiredResourceAccess) {
                            $resourceAccess = if ($resource.resourceAccess) { $resource.resourceAccess } else { $resource.ResourceAccess }

                            # Filter out ONLY the extra Role-type permissions, keep everything else
                            $filteredAccess = @($resourceAccess | Where-Object {
                                $accessId = if ($_.id) { $_.id } else { $_.Id }
                                $accessType = if ($_.type) { $_.type } else { $_.Type }

                                # Keep if: it's NOT a Role type, OR it's a Role type that's NOT in extraAppRoleIds
                                ($accessType -ne 'Role') -or (($extraAppRoleIds -notcontains $accessId))
                            })

                            # Only include this resource if it still has permissions after filtering
                            if ($filteredAccess.Count -gt 0) {
                                $resourceAccessArray = @()
                                foreach ($access in $filteredAccess) {
                                    $accessId = if ($access.id) { $access.id } else { $access.Id }
                                    $accessType = if ($access.type) { $access.type } else { $access.Type }
                                    $resourceAccessArray += @{
                                        id = $accessId
                                        type = $accessType
                                    }
                                }

                                $resAppId = if ($resource.resourceAppId) { $resource.resourceAppId } else { $resource.ResourceAppId }
                                $updatedResourceAccess += @{
                                    resourceAppId = $resAppId
                                    resourceAccess = $resourceAccessArray
                                }
                            }
                        }

                        $Body = @{
                            requiredResourceAccess = $updatedResourceAccess
                        }

                        $null = Invoke-GraphDirectly -Commandlet Update-MgApplication -Body $Body -M365Environment $M365Environment -id $appResponse.id

                        foreach ($permName in $extraPermNames) {
                            Write-Output "Removed extra permission from manifest: $permName"
                        }
                    }
                } catch {
                    Write-Warning "Failed to remove extra permissions: $($_.Exception.Message)"
                }
            } else {
                if ($ExtraPermissions -and @($ExtraPermissions).Count -gt 0) {
                    Write-Output "WhatIf: Would remove extra permissions: $($ExtraPermissions -join ', ')"
                }
            }
        }

        # STEP 2b: Add permissions to manifest that are granted but not declared
        if ($PermissionsNotInManifest -ne $false -and @($PermissionsNotInManifest).Count -gt 0) {
            $permList = $PermissionsNotInManifest -join ', '
            if ($PSCmdlet.ShouldProcess($target, "Add granted permissions to manifest: $permList")) {
                try {
                    Write-Verbose "Adding granted permissions to manifest"

                    # Get the app registration
                    $appResponse = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
                        '$filter' = "appId eq '$AppID'"
                    }).Value

                    if ($appResponse) {
                        # Get existing requiredResourceAccess
                        $existingResourceAccess = $appResponse.requiredResourceAccess
                        $resourceAccessMap = @{}

                        # Build a map of existing permissions
                        foreach ($resource in $existingResourceAccess) {
                            if (-not $resourceAccessMap.ContainsKey($resource.resourceAppId)) {
                                $resourceAccessMap[$resource.resourceAppId] = @{
                                    resourceAppId = $resource.resourceAppId
                                    resourceAccess = @()
                                }
                            }
                            foreach ($access in $resource.resourceAccess) {
                                $resourceAccessMap[$resource.resourceAppId].resourceAccess += @{
                                    id = $access.id
                                    type = $access.type
                                }
                            }
                        }

                        # Look up each permission by name in AppRoleIDs to get its resourceAPIAppId and AppRoleID
                        foreach ($permName in $PermissionsNotInManifest) {
                            foreach ($appRoleInfo in @($AppRoleIDs | Where-Object { $_.APIName -eq $permName })) {
                                $resourceAPIAppId = $appRoleInfo.resourceAPIAppId

                                if (-not $resourceAccessMap.ContainsKey($resourceAPIAppId)) {
                                    $resourceAccessMap[$resourceAPIAppId] = @{
                                        resourceAppId = $resourceAPIAppId
                                        resourceAccess = @()
                                    }
                                }

                                # Add the permission if not already there
                                $alreadyExists = $false
                                foreach ($access in $resourceAccessMap[$resourceAPIAppId].resourceAccess) {
                                    if ($access.id -eq $appRoleInfo.AppRoleID) {
                                        $alreadyExists = $true
                                        break
                                    }
                                }

                                if (-not $alreadyExists) {
                                    $resourceAccessMap[$resourceAPIAppId].resourceAccess += @{
                                        id = $appRoleInfo.AppRoleID
                                        type = "Role"
                                    }
                                    Write-Verbose "Added $permName to app registration manifest"
                                }
                            }
                        }

                        # Convert map back to array
                        $updatedResourceAccess = @()
                        foreach ($key in $resourceAccessMap.Keys) {
                            $updatedResourceAccess += @{
                                resourceAppId = $resourceAccessMap[$key].resourceAppId
                                resourceAccess = $resourceAccessMap[$key].resourceAccess
                            }
                        }

                        # Update the app registration manifest
                        $Body = @{
                            requiredResourceAccess = $updatedResourceAccess
                        }

                        $null = Invoke-GraphDirectly -Commandlet Update-MgApplication -Body $Body -M365Environment $M365Environment -id $appResponse.id

                        foreach ($permName in $PermissionsNotInManifest) {
                            Write-Output "Added granted permission to manifest: $permName"
                        }
                    }
                } catch {
                    Write-Warning "Failed to add granted permissions to manifest: $($_.Exception.Message)"
                }
            } else {
                Write-Output "WhatIf: Would add granted permissions to manifest: $permList"
            }
        }

        # STEP 2c: Handle missing permissions (add to manifest if needed, then grant consent)
        if ($MissingPermissions -ne $false -and @($MissingPermissions).Count -gt 0) {
            # Separate into those already in manifest vs those that need to be added
            $permsToAdd = @($MissingPermissions | Where-Object { -not $_.InManifest })
            $permsToConsent = @($MissingPermissions | Where-Object { $_.InManifest })

            $actionDesc = @()
            if ($permsToAdd.Count -gt 0) { $actionDesc += "Add to manifest: $($permsToAdd.Permission -join ', ')" }
            if ($permsToConsent.Count -gt 0) { $actionDesc += "Grant consent: $($permsToConsent.Permission -join ', ')" }

            if ($PSCmdlet.ShouldProcess($target, $actionDesc -join ' | ')) {
                try {
                    Write-Verbose "Processing missing permissions"

                    # STEP 1: Update the app registration manifest for permissions not already in it
                    if ($permsToAdd.Count -gt 0) {
                        $appResponse = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
                            '$filter' = "appId eq '$AppID'"
                        }).Value

                        if ($appResponse) {
                            # Get existing requiredResourceAccess
                            $existingResourceAccess = $appResponse.requiredResourceAccess
                            $resourceAccessMap = @{}

                            # Build a map of existing permissions - using simple arrays
                            foreach ($resource in $existingResourceAccess) {
                                if (-not $resourceAccessMap.ContainsKey($resource.resourceAppId)) {
                                    $resourceAccessMap[$resource.resourceAppId] = @{
                                        resourceAppId = $resource.resourceAppId
                                        resourceAccess = @()
                                    }
                                }
                                foreach ($access in $resource.resourceAccess) {
                                    $resourceAccessMap[$resource.resourceAppId].resourceAccess += @{
                                        id = $access.id
                                        type = $access.type
                                    }
                                }
                            }

                            # Add only permissions that aren't in manifest
                            foreach ($missingPerm in $permsToAdd) {
                                $resourceAPIAppId = $missingPerm.ResourceAPI

                                if (-not $resourceAccessMap.ContainsKey($resourceAPIAppId)) {
                                    $resourceAccessMap[$resourceAPIAppId] = @{
                                        resourceAppId = $resourceAPIAppId
                                        resourceAccess = @()
                                    }
                                }

                                # Add the missing permission
                                $resourceAccessMap[$resourceAPIAppId].resourceAccess += @{
                                    id = $missingPerm.AppRoleID
                                    type = "Role"
                                }
                                Write-Verbose "Added $($missingPerm.Permission) to app registration manifest"
                            }

                            # Convert map back to array
                            $updatedResourceAccess = @()
                            foreach ($key in $resourceAccessMap.Keys) {
                                $updatedResourceAccess += @{
                                    resourceAppId = $resourceAccessMap[$key].resourceAppId
                                    resourceAccess = $resourceAccessMap[$key].resourceAccess
                                }
                            }

                            # Update the app registration manifest
                            $Body = @{
                                requiredResourceAccess = $updatedResourceAccess
                            }

                            $null = Invoke-GraphDirectly -Commandlet Update-MgApplication -Body $Body -M365Environment $M365Environment -id $appResponse.id
                            Write-Verbose "Updated app registration manifest with missing permissions"
                        }
                    }

                    # STEP 2: Grant admin consent for ALL missing permissions (both newly added and already in manifest)
                    $groupedByResource = $MissingPermissions | Group-Object -Property ResourceAPI

                    foreach ($resourceGroup in $groupedByResource) {
                        $resourceAPIAppId = $resourceGroup.Name

                        # Get the resource service principal
                        $resourceSP = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                            '$filter' = "appId eq '$resourceAPIAppId'"
                        }).Value

                        if (!$resourceSP) {
                            Write-Warning "Resource service principal for $resourceAPIAppId not found. Skipping."
                            continue
                        }

                        # Add each missing permission for this resource
                        foreach ($missingPerm in $resourceGroup.Group) {
                            $body = @{
                                principalId = $ServicePrincipalID
                                resourceId = $resourceSP.Id
                                appRoleId = $missingPerm.AppRoleID
                            }

                            try {
                                $null = Invoke-GraphDirectly -Commandlet New-MgServicePrincipalAppRoleAssignedTo -Body $body -M365Environment $M365Environment -id $ServicePrincipalID
                                Write-Output "Added missing permission: $($missingPerm.Permission)"
                            } catch {
                                if ($_.Exception.Message -match "Permission entry already exists") {
                                    Write-Verbose "Permission $($missingPerm.Permission) already exists"
                                } else {
                                    Write-Warning "Failed to add permission $($missingPerm.Permission): $_"
                                }
                            }
                        }
                    }
                } catch {
                    Write-Warning "Failed to add missing permissions: $($_.Exception.Message)"
                }
            } else {
                Write-Output "WhatIf: Would add missing permissions: $($MissingPermissions.Permission -join ', ')"
            }
        }

        # STEP 2d: Handle case where NO permissions exist at all (add all required)
        if ($CurrentPermissions.Count -eq 0 -and $MissingPermissions -eq $false) {
            if ($PSCmdlet.ShouldProcess($target, "Initialize permissions (no current permissions found)")) {
                Set-AppRegistrationPermission -AppID $AppID -ScubaGearSPPermissions $ScubaGearSPPermissions -M365Environment $M365Environment
            } else {
                Write-Output "WhatIf: Would initialize permissions for Application ID: $AppID"
            }
        }

        # STEP 3: Fix directory roles if missing
        if ($MissingRoles -ne $false -and @($MissingRoles).Count -gt 0) {
            foreach ($role in $MissingRoles) {
                if ($PSCmdlet.ShouldProcess($target, "Assign directory role '$role'")) {
                    $roleDef = (Invoke-GraphDirectly -Commandlet Get-MgRoleManagementDirectoryRoleDefinition -M365Environment $M365Environment -queryParams @{ '$filter' = "displayName eq '$role'" }).Value
                    if ($roleDef) {
                        Set-ScubaGearRole -ServicePrincipalID $ServicePrincipalID -roleDefinitionID $roleDef.Id -M365Environment $M365Environment
                        Write-Output "Assigned service principal to role: $role"
                    } else {
                        Write-Warning "Role definition not found for: $role"
                    }
                } else {
                    Write-Output "WhatIf: Would assign directory role '$role' to $AppID"
                }
            }
        }

        # STEP 3b: Remove directory roles not required by the selected products.
        if ($hasExtraRoles) {
            foreach ($roleAssignment in $RoleAssignmentsToRemove) {
                $roleName = $roleAssignment.RoleName
                $assignmentId = $roleAssignment.AssignmentId
                if (-not $roleName -or -not $assignmentId) {
                    Write-Warning "Cannot remove unneeded directory role assignment because its role name or role-assignment ID is missing."
                    continue
                }

                if ($PSCmdlet.ShouldProcess($target, "Remove unneeded directory role '$roleName'")) {
                    try {
                        Invoke-GraphDirectly -Commandlet Remove-MgRoleManagementDirectoryRoleAssignment `
                            -M365Environment $M365Environment -id $assignmentId
                        Write-Output "Removed unneeded directory role assignment: $roleName"
                    } catch {
                        Write-Warning "Failed to remove unneeded directory role '$roleName': $($_.Exception.Message)"
                    }
                } else {
                    Write-Output "WhatIf: Would remove unneeded directory role '$roleName' from $AppID"
                }
            }
        }

        # STEP 4a: Remove Power Platform registration if it's registered but not in ProductNames
        if ($PowerPlatformRegistered -eq $true -and $InputObject.ProductNames -notcontains 'powerplatform') {
            if ($PSCmdlet.ShouldProcess($target, "Remove Power Platform registration (not required for selected products)")) {
                try {
                    Write-Verbose "Attempting to remove Power Platform registration"

                    # This session only has application and role permissions, which cannot read the organization,
                    # so take the tenant from the service principal, the same way the registration step below does.
                    $sp = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                        '$filter' = "id eq '$ServicePrincipalID'"
                    }).Value

                    if ($sp) {
                        Set-PowerPlatformAppRegistration -AppID $AppID -TenantId $sp.AppOwnerOrganizationId -M365Environment $M365Environment -Remove
                        Write-Output "Successfully removed Power Platform registration"
                    } else {
                        Write-Warning "Could not retrieve tenant ID for Power Platform registration removal"
                    }
                } catch {
                    Write-Warning "Failed to remove Power Platform registration: $($_.Exception.Message)"
                }
            } else {
                Write-Output "WhatIf: Would remove Power Platform registration"
            }
        }

        # STEP 4b: Fix Power Platform registration if needed
        if ($InputObject.PSObject.Properties['PowerPlatformRegistered'] -and $InputObject.PowerPlatformRegistered -eq $false -and $InputObject.ProductNames -contains 'powerplatform') {

            if ($PSCmdlet.ShouldProcess($target, "Register with Power Platform")) {
                try {
                    # Get tenant ID from the service principal
                    $sp = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                        '$filter' = "id eq '$ServicePrincipalID'"
                    }).Value

                    if ($sp) {
                        $TenantId = $sp.AppOwnerOrganizationId
                        Write-Verbose "Attempting to register with Power Platform"

                        Set-PowerPlatformAppRegistration -AppID $AppID -TenantId $TenantId -M365Environment $M365Environment
                        Write-Output "Successfully registered with Power Platform"
                    } else {
                        Write-Warning "Could not retrieve tenant ID for Power Platform registration"
                    }
                } catch {
                    Write-Warning "Failed to register with Power Platform: $($_.Exception.Message)"
                }
            } else {
                Write-Output "WhatIf: Would register application with Power Platform"
            }
        }

        # STEP 4c: Fix Power BI configuration if needed
        if ($InputObject.PSObject.Properties['PowerBIRegistered'] -and $InputObject.PowerBIRegistered -eq $false -and $InputObject.ProductNames -contains 'powerbi') {
            if ($PSCmdlet.ShouldProcess($target, "Configure Power BI read-only admin API access")) {
                try {
                    $sp = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                        '$filter' = "id eq '$ServicePrincipalID'"
                    }).Value

                    if ($sp) {
                        $TenantId = $sp.AppOwnerOrganizationId
                        Write-Verbose "Attempting to configure Power BI read-only admin API access"

                        $powerBIConfigured = Add-PowerBIAppRegistration -AppID $AppID -ServicePrincipalID $ServicePrincipalID `
                            -TenantId $TenantId -M365Environment $M365Environment
                        if ($powerBIConfigured) {
                            Write-Output "Successfully configured Power BI read-only admin API access"
                        } else {
                            Write-Warning "Power BI setup was not completed because the operation was declined"
                        }
                    } else {
                        Write-Warning "Could not retrieve tenant ID for Power BI configuration"
                    }
                } catch {
                    Write-Warning "Failed to configure Power BI app registration: $($_.Exception.Message)"
                }
            } else {
                Write-Output "WhatIf: Would configure Power BI read-only admin API access"
            }
        }

        # STEP 4d: Remove Power BI access if it is not needed for the selected products
        if ($hasUnwantedPowerBI) {
            if ($PSCmdlet.ShouldProcess($target, "Remove service principal from Power BI allowed security group(s) (not required for selected products)")) {
                $sp = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                    '$filter' = "id eq '$ServicePrincipalID'"
                }).Value

                if (-not $sp) {
                    throw "Could not retrieve service principal '$ServicePrincipalID' to remove Power BI group membership."
                }

                Remove-PowerBIAppRegistration -AppID $AppID -ServicePrincipalID $ServicePrincipalID -TenantId $sp.AppOwnerOrganizationId -M365Environment $M365Environment -Confirm:$false
            } else {
                Write-Output "WhatIf: Would remove service principal from Power BI allowed security group(s)"
            }
        }
    }

    end {
        if ($script:changesMade) {
            Write-Output "Set-ScubaGearAppPermissions completed for AppID $script:lastAppID."
        }
    }
}

function Get-PowerPlatformAdminToken {
    <#
    .SYNOPSIS
        Acquires a delegated admin access token and base URL for the Power Platform BAP API.

    .NOTES
        Management app registration requires a delegated admin token; a service principal cannot register itself.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    # Azure PowerShell well-known public client ID, used for delegated admin auth (same as Connection.psm1).
    $ClientIdHash = [ScubaConfig]::ScubaDefault('AuthenticationClientIdHashtable')
    $PPClientId = $ClientIdHash.powerplatform
    $Scope      = Get-PowerPlatformScope -M365Environment $M365Environment
    $BaseUrl    = Get-PowerPlatformBaseUrl -M365Environment $M365Environment

    $AccessToken = Get-MsalAccessToken -Scope $Scope -ClientId $PPClientId -Tenant $TenantId -M365Environment $M365Environment

    return [PSCustomObject]@{
        BaseUrl     = $BaseUrl
        AccessToken = $AccessToken
    }
}

function Set-PowerPlatformAppRegistration {
    <#
    .SYNOPSIS
        Registers or removes a service principal as a Power Platform management application.

    .DESCRIPTION
        Registers (PUT) or removes (DELETE) the application as a Power Platform management app via the BAP REST API.
        Token acquisition retries are handled by Get-MsalAccessToken.

    .PARAMETER AppId
        The application ID of the service principal to configure for Power Platform.

    .PARAMETER TenantId
        The tenant ID where the service principal exists.

    .PARAMETER M365Environment
        Used to define the environment that the application will be created in. The options are commercial, gcc, gcchigh, dod
        The function will automatically set the BAP endpoint based on the provided environment.

    .PARAMETER Remove
        Removes the Power Platform registration instead of creating it. Removing an app that isn't registered still succeeds.

    .EXAMPLE
        Set-PowerPlatformAppRegistration -AppId "00000000-0000-0000-0000-000000000000" -TenantId "11111111-1111-1111-1111-111111111111" -M365Environment gcc

        Registers the service principal with the GCC environment of Power Platform.

    .EXAMPLE
        Set-PowerPlatformAppRegistration -AppId "00000000-0000-0000-0000-000000000000" -TenantId "11111111-1111-1111-1111-111111111111" -M365Environment commercial -Remove

        Removes the service principal's Power Platform registration.

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
                       The user running this command must be a Power Platform or tenant administrator; a service principal cannot register itself.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        [Parameter(Mandatory = $false)]
        [switch]$Remove
    )

    $Method = if ($Remove) { 'DELETE' } else { 'PUT' }
    Write-Verbose "Sending $Method for App ID $AppID Power Platform registration"

    $Token = Get-PowerPlatformAdminToken -TenantId $TenantId -M365Environment $M365Environment

    # BAP management-app endpoint (see: https://learn.microsoft.com/en-us/power-platform/admin/powerplatform-api-create-service-principal).
    $Endpoint = Get-ScubaGearRestEndpoint -FunctionName 'Set-PowerPlatformAppRegistration' -PathParameters @{
        AppID = $AppID
    }

    $null = Invoke-ScubaRestMethod -BaseUrl $Token.BaseUrl -AccessToken $Token.AccessToken -Method $Method -Endpoint $Endpoint
}

function Test-PowerPlatformAppRegistration {
    <#
    .SYNOPSIS
        Checks if a service principal is registered with Power Platform.

    .DESCRIPTION
        Verifies whether an application ID is registered as a management app in Power Platform.

    .PARAMETER AppId
        The application ID of the service principal to check.

    .PARAMETER TenantId
        The tenant ID where the service principal exists.

    .PARAMETER M365Environment
        The Microsoft 365 environment. The options are commercial, gcc, gcchigh, dod

    .EXAMPLE
        Test-PowerPlatformAppRegistration -AppId "00000000-0000-0000-0000-000000000000" -TenantId "11111111-1111-1111-1111-111111111111" -M365Environment commercial

    .OUTPUTS
        Returns $true if the app is registered, $false otherwise.

    .NOTES
        Author: ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
                       The user running this command must be a Power Platform or tenant administrator.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    try {
        $Token = Get-PowerPlatformAdminToken -TenantId $TenantId -M365Environment $M365Environment
        $Endpoint = Get-ScubaGearRestEndpoint -FunctionName 'Test-PowerPlatformAppRegistration'

        # List and filter rather than GET by ID, so an unregistered app isn't a noisy 404
        $Response = Invoke-ScubaRestMethod -BaseUrl $Token.BaseUrl -AccessToken $Token.AccessToken -Endpoint $Endpoint

        $ManagementApps = if ($Response.PSObject.Properties['value']) { $Response.value } else { $Response }
        $IsRegistered = [bool]($ManagementApps | Where-Object { $_.applicationId -eq $AppID })
        Write-Verbose "Application $AppID registered with Power Platform: $IsRegistered"
        return $IsRegistered
    }
    catch {
        Write-Warning "Failed to check Power Platform registration: $($_.Exception.Message)"
        return $false
    }
}

function Get-PowerBIAdminToken {
    <#
    .SYNOPSIS
        Acquires a delegated admin access token and base URL for the Power BI / Fabric Admin REST API.

    .NOTES
        Configuring tenant settings requires a delegated admin token with Fabric/Power BI Administrator role.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    $ClientIdHash = [ScubaConfig]::ScubaDefault('AuthenticationClientIdHashtable')
    $PBIClientId = $ClientIdHash.powerbi
    $Scope       = Get-PowerBIScope -M365Environment $M365Environment
    $BaseUrl     = Get-PowerBIBaseUrl -M365Environment $M365Environment

    $AccessToken = Get-MsalAccessToken -Scope $Scope -ClientId $PBIClientId -Tenant $TenantId -M365Environment $M365Environment

    return [PSCustomObject]@{
        BaseUrl     = $BaseUrl
        AccessToken = $AccessToken
    }
}

function Get-ServicePrincipalMemberGroupIds {
    <#
    .SYNOPSIS
        Checks transitive service principal group membership in batches of at most 20 groups.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ServicePrincipalID,

        [Parameter(Mandatory = $true)]
        [string[]]$GroupIds,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    if (@($GroupIds | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
        throw "Group IDs must not be empty when checking service principal membership."
    }
    $UniqueGroupIds = @($GroupIds | Select-Object -Unique)
    if ($UniqueGroupIds.Count -eq 0) {
        return @()
    }

    $Endpoint = Get-ScubaGearGraphEndpoint -CmdletName 'Confirm-MgServicePrincipalMemberGroup' `
        -Environment $M365Environment -Id $ServicePrincipalID
    if (-not [System.Uri]::IsWellFormedUriString($Endpoint, [System.UriKind]::Absolute)) {
        throw "Unable to resolve the checkMemberGroups endpoint for environment '$M365Environment'."
    }

    $MatchedGroupIds = @()
    # Graph checkMemberGroups accepts at most 20 group IDs per request.
    for ($Offset = 0; $Offset -lt $UniqueGroupIds.Count; $Offset += 20) {
        $BatchSize = [Math]::Min(20, $UniqueGroupIds.Count - $Offset)
        $GroupIdBatch = @($UniqueGroupIds[$Offset..($Offset + $BatchSize - 1)])
        $CheckBody = @{ groupIds = $GroupIdBatch } | ConvertTo-Json
        $CheckResponse = Invoke-GraphDirectly -Uri $Endpoint -Method POST -Body $CheckBody
        if ($CheckResponse -is [hashtable] -and $CheckResponse.ContainsKey('value') -and $null -ne $CheckResponse['value']) {
            $BatchMatches = @($CheckResponse['value'])
        } elseif ($null -ne $CheckResponse -and $CheckResponse.PSObject.Properties['value'] -and $null -ne $CheckResponse.value) {
            $BatchMatches = @($CheckResponse.value)
        } else {
            throw "The checkMemberGroups response did not contain a valid value."
        }
        $MatchedGroupIds += @($BatchMatches | ForEach-Object { [string]$_ })
    }

    return @($MatchedGroupIds | Select-Object -Unique)
}

function Get-PowerBIAppRegistrationState {
    <#
    .SYNOPSIS
        Gets the Power BI read-only admin API registration and allowed-group membership state.

    .DESCRIPTION
        Reports whether the Power BI tenant setting 'AllowServicePrincipalsUseReadAdminAPIs'
        is enabled and whether the service principal is a member of an allowed security group.

    .PARAMETER AppId
        The application (client) ID of the service principal.

    .PARAMETER ServicePrincipalID
        The object ID of the service principal in the tenant. If omitted, resolved via AppId.

    .PARAMETER TenantId
        The tenant ID where the service principal exists.

    .PARAMETER M365Environment
        The Microsoft 365 environment. Options are commercial, gcc, gcchigh, dod.

    .OUTPUTS
        Returns the effective registration state and allowed-group membership state.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $false)]
        [string]$ServicePrincipalID,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    try {
        if ([string]::IsNullOrEmpty($ServicePrincipalID)) {
            $sp = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                '$filter' = "appId eq '$AppID'"
            }).Value
            if (-not $sp) {
                Write-Warning "Could not find service principal with AppID '$AppID' when checking Power BI access."
                return [PSCustomObject]@{
                    PowerBIRegistered = $false
                    GroupMembership   = $false
                }
            }
            $ServicePrincipalID = $sp.Id
        }

        $Token = Get-PowerBIAdminToken -TenantId $TenantId -M365Environment $M365Environment
        $TenantSettingsRaw = Get-PowerBITenantSettingsRest -BaseUrl $Token.BaseUrl -AccessToken $Token.AccessToken

        $TenantSettings = $TenantSettingsRaw.tenantSettings
        if (-not $TenantSettings) {
            throw "Power BI returned no tenant settings."
        }

        $Setting = $TenantSettings | Where-Object { $_.settingName -eq "AllowServicePrincipalsUseReadAdminAPIs" }
        $SettingEnabled = ($Setting -and $Setting.enabled -eq $true)
        if (-not $SettingEnabled) {
            Write-Verbose "Power BI tenant setting 'AllowServicePrincipalsUseReadAdminAPIs' is not enabled."
        }

        $AllowedGroups = if ($Setting.PSObject.Properties['enabledSecurityGroups'] -and $Setting.enabledSecurityGroups) {
            @($Setting.enabledSecurityGroups)
        } else {
            @()
        }

        if ($AllowedGroups.Count -eq 0) {
            Write-Verbose "Power BI setting 'AllowServicePrincipalsUseReadAdminAPIs' is enabled but has no enabledSecurityGroups specified."
        }

        $HasGroupMembership = $false
        $MembershipCheckFailed = $false
        $AllowedGroupIds = @(foreach ($group in $AllowedGroups) {
            $gid = if ($group.graphId) { $group.graphId } else { $group.id }
            if ($gid) { [string]$gid }
        })

        # checkMemberGroups is transitive, so distinguish nested membership from direct group membership below.
        # Check membership using checkMemberGroups API
        if ($AllowedGroupIds.Count -gt 0) {
            try {
                $matchedGroupIds = @(Get-ServicePrincipalMemberGroupIds -ServicePrincipalID $ServicePrincipalID `
                    -GroupIds $AllowedGroupIds -M365Environment $M365Environment)

                if (@($matchedGroupIds).Count -gt 0) {
                    Write-Verbose "Service principal $AppID is a verified member of allowed Power BI group(s): $($matchedGroupIds -join ', ')."
                    $HasGroupMembership = $true
                }
            } catch {
                Write-Warning "checkMemberGroups check failed while checking Power BI access: $($_.Exception.Message)"
                $MembershipCheckFailed = $true
            }
        }

        # Additionally: check if the service principal is a direct member of any of the allowed security groups if configured in Power BI Admin Settings
        foreach ($group in $AllowedGroups) {
            $groupId = if ($group.graphId) { $group.graphId } else { $group.id }
            if ([string]::IsNullOrEmpty($groupId)) { continue }

            try {
                $membersResponse = Invoke-GraphDirectly -Commandlet Get-MgBetaGroupMember -M365Environment $M365Environment -ID $groupId
                $members = if ($membersResponse.PSObject.Properties['Value']) { $membersResponse.Value } else { $membersResponse }
                if ($members | Where-Object { ($_.Id -eq $ServicePrincipalID) -or ($_.id -eq $ServicePrincipalID) -or ($_.AppId -eq $AppID) -or ($_.appId -eq $AppID) }) {
                    Write-Verbose "Service principal $AppID is a member of allowed Power BI group '$($group.name)' ($groupId)."
                    $HasGroupMembership = $true
                    break
                }
            }
            catch {
                Write-Warning "Unable to check membership of Power BI allowed group '$groupId': $($_.Exception.Message)"
                $MembershipCheckFailed = $true
            }
        }

        if (-not $HasGroupMembership) {
            Write-Verbose "Service principal $AppID was not found in any of the allowed Power BI security groups."
        }

        return [PSCustomObject]@{
            PowerBIRegistered = [bool]($SettingEnabled -and $HasGroupMembership)
            # A failed check is unknown, not proof that the service principal is not a member.
            GroupMembership   = if ($HasGroupMembership) { $true } elseif ($MembershipCheckFailed) { $null } else { $false }
        }
    }
    catch {
        Write-Warning "Failed to check Power BI registration status: $($_.Exception.Message)"
        return [PSCustomObject]@{
            PowerBIRegistered = $false
            GroupMembership   = $null
        }
    }
}

function Test-PowerBIAppRegistration {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $false)]
        [string]$ServicePrincipalID,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    (Get-PowerBIAppRegistrationState @PSBoundParameters).PowerBIRegistered
}

function Get-PowerBIAppRegistrationContext {
    <#
    .SYNOPSIS
        Gets the service principal and current Power BI tenant setting.

    .DESCRIPTION
        Resolves the service principal object ID when needed and reads the tenant setting
        used by Power BI read-only admin APIs.

    .PARAMETER AppID
        The application (client) ID.

    .PARAMETER ServicePrincipalID
        The service principal object ID, if already known.

    .PARAMETER TenantId
        The tenant ID.

    .PARAMETER M365Environment
        The Microsoft 365 environment.

    .EXAMPLE
        Get-PowerBIAppRegistrationContext -AppID $AppID -TenantId $TenantId -M365Environment commercial

    .OUTPUTS
        PSCustomObject containing the service principal ID, Graph token, setting, and allowed groups.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $false)]
        [string]$ServicePrincipalID,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    if ([string]::IsNullOrEmpty($ServicePrincipalID)) {
        $servicePrincipal = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
            '$filter' = "appId eq '$AppID'"
        }).Value
        if (-not $servicePrincipal) {
            throw "Could not find service principal with AppID '$AppID'."
        }
        $ServicePrincipalID = $servicePrincipal.Id
    }

    $token = Get-PowerBIAdminToken -TenantId $TenantId -M365Environment $M365Environment
    $tenantSettings = (Get-PowerBITenantSettingsRest -BaseUrl $token.BaseUrl -AccessToken $token.AccessToken).tenantSettings
    if (-not $tenantSettings) {
        throw 'Power BI returned no tenant settings.'
    }

    $setting = $tenantSettings | Where-Object { $_.settingName -eq 'AllowServicePrincipalsUseReadAdminAPIs' }
    $groups = @(
        if ($setting -and $setting.PSObject.Properties['enabledSecurityGroups'] -and $setting.enabledSecurityGroups) {
            $setting.enabledSecurityGroups
        }
    )

    [pscustomobject]@{
        ServicePrincipalID = $ServicePrincipalID
        Token = $token
        Setting = $setting
        Groups = $groups
    }
}

function Resolve-PowerBIGroupSelection {
    <#
    .SYNOPSIS
        Selects or resolves the Entra security group for Power BI access.

    .DESCRIPTION
        Offers the default group name, a custom name, and groups already allowed in Power BI.
        Named groups are reused when unique, created by the caller when absent, and selected
        by object ID when duplicate names exist.

    .PARAMETER AllowedGroups
        Existing groups configured in the Power BI tenant setting.

    .PARAMETER DefaultGroupName
        The default group name.

    .PARAMETER M365Environment
        The Microsoft 365 environment used for Graph requests.

    .EXAMPLE
        Resolve-PowerBIGroupSelection -AllowedGroups @() -DefaultGroupName 'ScubaGear PowerBI Service Principals' -M365Environment commercial

    .OUTPUTS
        PSCustomObject with Id, Name, IsExisting, and IsAllowed properties.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$AllowedGroups,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DefaultGroupName,

        [Parameter(Mandatory = $true)]
        [string]$M365Environment
    )

    $groupName = $DefaultGroupName
    $selectedGroup = $null
    # Build menu choices from groups already allowed in Power BI.
    $groupChoices = @($AllowedGroups | ForEach-Object {
        [pscustomobject]@{
            Id = if ($_.graphId) { [string]$_.graphId } elseif ($_.id) { [string]$_.id } else { $null }
            Name = if ($_.name) { $_.name } else { 'Unnamed group' }
        }
    })

    if ([Environment]::UserInteractive) {
        Write-Information ('[1] Use the default group name: {0}' -f $DefaultGroupName) -InformationAction Continue
        Write-Information '[2] Enter a custom group name' -InformationAction Continue
        for ($i = 0; $i -lt $groupChoices.Count; $i++) {
            Write-Information ('[{0}] Select existing Power BI group: {1} (ID: {2})' -f ($i + 3), $groupChoices[$i].Name, $groupChoices[$i].Id) -InformationAction Continue
        }

        # Add the default and custom options to the number of existing groups.
        $lastChoice = $groupChoices.Count + 2
        do {
            $choice = Read-Host "Select an option [1-$lastChoice], or C to cancel"
            if ($choice -match '^[cC]$') {
                throw 'Power BI group selection was cancelled.'
            }
            $choiceIndex = 0
            $validChoice = [int]::TryParse($choice, [ref]$choiceIndex) -and $choiceIndex -ge 1 -and $choiceIndex -le $lastChoice
            if (-not $validChoice) { Write-Warning "Enter a number from 1 to $lastChoice, or C to cancel." }
        } until ($validChoice)

        if ($choiceIndex -eq 2) {
            $groupName = (Read-Host 'Enter the custom Entra security group name').Trim()
        }
        elseif ($choiceIndex -gt 2) {
            # Option 3 is the first existing group, which is at position 0 in the list.
            $selectedGroup = $groupChoices[$choiceIndex - 3]
            $sameNameGroups = @($groupChoices | Where-Object {
                $_.Name -eq $selectedGroup.Name
            })
            # Group names are not unique, so require an object ID to distinguish duplicates.
            if ($sameNameGroups.Count -gt 1) {
                Write-Information 'Groups sharing a name require selection by displayed object ID.' -InformationAction Continue
                do {
                    $selectedId = Read-Host "Enter the object ID for '$($selectedGroup.Name)', or C to cancel"
                    if ($selectedId -match '^[cC]$') { throw 'Power BI group selection was cancelled.' }
                    $selectedGroup = $sameNameGroups | Where-Object { $_.Id -eq $selectedId.Trim() } | Select-Object -First 1
                    if (-not $selectedGroup) { Write-Warning 'Enter an object ID shown in the Power BI group list, or C to cancel.' }
                } until ($selectedGroup)
            }
        }
    }

    # Validate the selected Power BI group before reusing it.
    if ($selectedGroup) {
        $selectedId = $selectedGroup.Id
        $selectedName = $selectedGroup.Name
        if ([string]::IsNullOrWhiteSpace([string]$selectedId)) {
            throw 'The selected Power BI group has no object ID.'
        }
        $groupResponse = Invoke-GraphDirectly -Commandlet Get-MgBetaGroup -M365Environment $M365Environment `
            -ID $selectedId -queryParams @{ '$select' = 'id,securityEnabled,mailEnabled,groupTypes' }
        $groupInfo = if ($groupResponse.PSObject.Properties['Value']) { $groupResponse.Value } else { $groupResponse }
        if ($groupInfo.securityEnabled -ne $true -or $groupInfo.mailEnabled -ne $false -or
            $groupInfo.groupTypes -contains 'Unified' -or $groupInfo.groupTypes -contains 'DynamicMembership') {
            throw "Selected group '$selectedName' ($selectedId) is not a static Entra security group that supports service-principal membership."
        }
        return [pscustomobject]@{ Id = [string]$selectedId; Name = [string]$selectedName; IsExisting = $true; IsAllowed = $true }
    }

    if ([string]::IsNullOrWhiteSpace($groupName) -or $groupName.Length -gt 256) {
        throw 'The group name must contain 1 to 256 characters.'
    }

    # Escape apostrophes before using the name in an OData string literal.
    $escapedName = $groupName.Replace("'", "''")
    $matchingGroups = @((Invoke-GraphDirectly -Commandlet Get-MgBetaGroup -M365Environment $M365Environment -queryParams @{
        '$filter' = "displayName eq '$escapedName'"
        '$select' = 'id,displayName,securityEnabled,mailEnabled,groupTypes'
    }).Value | Where-Object {
        # Only static, non-mail-enabled security groups support service-principal membership through Graph.
        $_.securityEnabled -eq $true -and $_.mailEnabled -eq $false -and
        $_.groupTypes -notcontains 'Unified' -and $_.groupTypes -notcontains 'DynamicMembership'
    })

    if ($matchingGroups.Count -gt 1) {
        $matchingGroupIds = @($matchingGroups | ForEach-Object { if ($_.Id) { [string]$_.Id } else { [string]$_.id } })
        if (-not [Environment]::UserInteractive) {
            throw "Multiple Entra security groups are named '$groupName' (IDs: $($matchingGroupIds -join ', ')). Rerun interactively to select by object ID."
        }

        Write-Information "Multiple Entra security groups are named '$groupName':" -InformationAction Continue
        foreach ($group in $matchingGroups) {
            $id = if ($group.Id) { $group.Id } else { $group.id }
            Write-Information "  $id" -InformationAction Continue
        }
        do {
            $selectedId = Read-Host 'Enter the object ID of the group to use, or C to cancel'
            if ($selectedId -match '^[cC]$') { throw 'Power BI group selection was cancelled.' }
            $selectedGroup = $matchingGroups | Where-Object {
                $id = if ($_.Id) { $_.Id } else { $_.id }
                [string]$id -eq $selectedId.Trim()
            } | Select-Object -First 1
            if (-not $selectedGroup) { Write-Warning 'Enter one of the displayed group object IDs, or C to cancel.' }
        } until ($selectedGroup)
        $selectedId = if ($selectedGroup.Id) { $selectedGroup.Id } else { $selectedGroup.id }
        return [pscustomobject]@{ Id = [string]$selectedId; Name = $groupName; IsExisting = $true; IsAllowed = $false }
    }

    if ($matchingGroups.Count -eq 1) {
        $selectedId = if ($matchingGroups[0].Id) { $matchingGroups[0].Id } else { $matchingGroups[0].id }
        return [pscustomobject]@{ Id = [string]$selectedId; Name = $groupName; IsExisting = $true; IsAllowed = $false }
    }

    [pscustomobject]@{ Id = $null; Name = $groupName; IsExisting = $false; IsAllowed = $false }
}

function Remove-PowerBIAppRegistration {
    <#
    .SYNOPSIS
        Removes a service principal's direct membership from Power BI allowed groups.

    .DESCRIPTION
        Reads the Power BI tenant setting to identify allowed groups, then removes the service principal's direct membership from those groups. It does not delete
        the groups or modify the Power BI tenant setting. Nested membership must be removed separately.

    .PARAMETER AppID
        The application (client) ID.

    .PARAMETER ServicePrincipalID
        The service principal object ID. If omitted, it is resolved from AppID.

    .PARAMETER TenantId
        The tenant ID.

    .PARAMETER M365Environment
        The Microsoft 365 environment.

    .EXAMPLE
        Remove-PowerBIAppRegistration -AppID $AppID -ServicePrincipalID $ServicePrincipalID -TenantId $TenantId -M365Environment commercial

        Removes direct membership from Power BI allowed groups after confirmation.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) { return $true }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $false)]
        [string]$ServicePrincipalID,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    try {
        # Identify the service principal and which Power BI allowed groups to check for membership.
        $context = Get-PowerBIAppRegistrationContext -AppID $AppID -ServicePrincipalID $ServicePrincipalID `
            -TenantId $TenantId -M365Environment $M365Environment
        $ServicePrincipalID = $context.ServicePrincipalID
        $groupIds = @($context.Groups | ForEach-Object {
            $groupId = if ($_.graphId) { $_.graphId } else { $_.id }
            if ($groupId) { [string]$groupId }
        } | Select-Object -Unique)

        if ($groupIds.Count -eq 0) {
            Write-Verbose 'No allowed Power BI security groups are configured.'
            return
        }

        # Record direct memberships and track which groups to check for nested access.
        $directMemberships = @()
        $liveGroupIds = @()
        foreach ($group in $context.Groups) {
            $groupId = if ($group.graphId) { $group.graphId } else { $group.id }
            if ([string]::IsNullOrEmpty($groupId) -or $liveGroupIds -contains [string]$groupId) { continue }
            try {
                $membersResponse = Invoke-GraphDirectly -Commandlet Get-MgBetaGroupMember `
                    -M365Environment $M365Environment -ID $groupId
            } catch {
                if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) {
                    $groupName = if ($group.name) { $group.name } elseif ($group.displayName) { $group.displayName } else { $groupId }
                    Write-Warning "Power BI allowed group '$groupName' ($groupId) was not found in Microsoft Entra ID. Skipping it; the tenant-setting entry was not changed."
                    continue
                }
                throw "Unable to inspect Power BI allowed group '$groupId' during removal: $($_.Exception.Message)"
            }

            $liveGroupIds += [string]$groupId
            $members = if ($membersResponse.PSObject.Properties['Value']) { $membersResponse.Value } else { $membersResponse }
            # Record the group if the service principal is a direct member.
            if ($members | Where-Object {
                ($_.Id -eq $ServicePrincipalID) -or ($_.id -eq $ServicePrincipalID) -or
                ($_.AppId -eq $AppID) -or ($_.appId -eq $AppID)
            } | Select-Object -First 1) {
                $directMemberships += [PSCustomObject]@{
                    GroupId = [string]$groupId
                    GroupName = if ($group.name) { [string]$group.name } elseif ($group.displayName) { [string]$group.displayName } else { [string]$groupId }
                }
            }
        }

        if ($liveGroupIds.Count -eq 0) {
            Write-Verbose 'No live allowed Power BI security groups were found.'
            return
        }

        $matchedGroupIds = @(Get-ServicePrincipalMemberGroupIds -ServicePrincipalID $ServicePrincipalID `
            -GroupIds $liveGroupIds -M365Environment $M365Environment)
        $directGroupIds = @($directMemberships | ForEach-Object { $_.GroupId })
        $indirectGroupIds = @($matchedGroupIds | Where-Object { $directGroupIds -notcontains $_ })
        if ($indirectGroupIds.Count -gt 0) {
            # Direct removal cannot clear access inherited through nested groups.
            throw "Service principal '$AppID' is transitively included in Power BI allowed group(s) '$($indirectGroupIds -join ', ')' through nested group membership. Remove its membership from the nested group(s) and retry; no direct memberships were removed."
        }

        $removalDeclined = $false
        foreach ($membership in $directMemberships) {
            $target = "ServicePrincipal $AppID / Power BI Admin APIs"
            $action = "Remove service principal from allowed group '$($membership.GroupName)' ($($membership.GroupId))"
            if ($PSCmdlet.ShouldProcess($target, $action)) {
                if (-not [guid]::TryParse($membership.GroupId, [ref][guid]::Empty) -or
                    -not [guid]::TryParse($ServicePrincipalID, [ref][guid]::Empty)) {
                    throw 'Group and service principal object IDs must be valid GUIDs.'
                }
                $deleteUri = Get-ScubaGearGraphEndpoint -CmdletName 'Remove-MgGroupMemberByRef' `
                    -Environment $M365Environment -Id $membership.GroupId
                if ([string]::IsNullOrWhiteSpace($deleteUri) -or -not $deleteUri.Contains('{memberId}')) {
                    throw "Unable to resolve the group-member removal endpoint for environment '$M365Environment'."
                }
                $deleteUri = $deleteUri.Replace('{memberId}', $ServicePrincipalID)
                # The /$ref suffix deletes only the membership, not the service principal.
                if (-not [System.Uri]::IsWellFormedUriString($deleteUri, [System.UriKind]::Absolute) -or
                    -not $deleteUri.EndsWith('/$ref')) {
                    throw 'The group-member removal endpoint must be an absolute URI ending in /$ref.'
                }
                $null = Invoke-GraphDirectly -Uri $deleteUri -Method DELETE
                Write-Output "Removed service principal $AppID from Power BI allowed group '$($membership.GroupName)'."
            } else {
                $removalDeclined = $true
                Write-Output "WhatIf: Would remove service principal $AppID from Power BI allowed group '$($membership.GroupName)' ($($membership.GroupId))."
            }
        }

        if ($WhatIfPreference) { return }
        if ($removalDeclined) {
            Write-Warning "Power BI access may remain for service principal '$AppID' because removal from one or more allowed groups was declined."
            return
        }
        $remainingGroupIds = @(Get-ServicePrincipalMemberGroupIds -ServicePrincipalID $ServicePrincipalID `
            -GroupIds $liveGroupIds -M365Environment $M365Environment)
        if ($remainingGroupIds.Count -gt 0) {
            throw "Service principal '$AppID' is still included in Power BI allowed group(s) '$($remainingGroupIds -join ', ')' after removing direct memberships. Check for nested group membership and retry."
        }
        if ($directMemberships.Count -eq 0) {
            Write-Verbose "Service principal $AppID is not a direct member of any allowed Power BI security group."
        }
    } catch {
        Write-Warning "Failed to remove Power BI allowed-group membership: $($_.Exception.Message)"
        throw
    }
}

function Add-PowerBIAppRegistration {
    <#
    .SYNOPSIS
        Adds a service principal to a group allowed to access Power BI admin APIs.

    .DESCRIPTION
        Interactive users can choose the default name, enter a custom name, or select an existing
        allowed group. A matching Entra security group is reused; otherwise one is created. The
        service principal is added and the group is appended to the Power BI setting, preserving
        existing entries. Noninteractive runs use the default name; duplicate matches or stale
        references stop setup when they require user input.

    .PARAMETER AppId
        The application (client) ID of the service principal.

    .PARAMETER ServicePrincipalID
        The object ID of the service principal. If omitted, resolved via AppId.

    .PARAMETER TenantId
        The tenant ID where the service principal exists.

    .PARAMETER M365Environment
        The Microsoft 365 environment. Options are commercial, gcc, gcchigh, dod.

    .PARAMETER GroupName
        The default Entra security group name. Defaults to the configured ScubaGear group name.

    .EXAMPLE
        Add-PowerBIAppRegistration -AppID $AppID -ServicePrincipalID $ServicePrincipalID -TenantId $TenantId -M365Environment commercial

        Interactively selects or creates the Power BI access group.

    .NOTES
        Entra group display names are limited to 256 characters. Group creation also requires a valid mail nickname.

    .OUTPUTS
        Boolean indicating whether setup completed. Returns false if ShouldProcess declines the operation.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $false)]
        [string]$ServicePrincipalID,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        [Parameter(Mandatory = $false)]
        [string]$GroupName = [ScubaConfig]::ScubaDefault('PowerBISecurityGroupName')
    )

    try {
        $context = Get-PowerBIAppRegistrationContext -AppID $AppID -ServicePrincipalID $ServicePrincipalID `
            -TenantId $TenantId -M365Environment $M365Environment
        $ServicePrincipalID = $context.ServicePrincipalID
        $Token = $context.Token
        $ReadAdminAPISetting = $context.Setting
        $ExistingGroups = @($context.Groups)

        $settingEnabled = [bool]($ReadAdminAPISetting -and $ReadAdminAPISetting.enabled -eq $true)
        # Track Power BI allowed-group references whose Entra groups no longer exist.
        $staleGroups = @()
        $selectableGroups = @()
        foreach ($grp in $ExistingGroups) {
            $grpId = if ($grp.graphId) { $grp.graphId } else { $grp.id }
            if ([string]::IsNullOrEmpty($grpId)) {
                Write-Warning "A Power BI allowed group has no object ID and cannot be selected. Check the Power BI tenant setting."
                continue
            }
            try {
                $null = Invoke-GraphDirectly -Commandlet Get-MgBetaGroupMember -M365Environment $M365Environment -ID $grpId
                $selectableGroups += $grp
            } catch {
                # Only a 404 identifies a missing group; other failures must not be treated as stale references.
                if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) {
                    $missingGroupName = if ($grp.name) { $grp.name } elseif ($grp.displayName) { $grp.displayName } else { $grpId }
                    $staleGroups += [PSCustomObject]@{ Id = [string]$grpId; Name = $missingGroupName }
                    Write-Warning "Power BI allowed group '$missingGroupName' ($grpId) was not found in Microsoft Entra ID. Its Power BI tenant-setting entry may be stale."
                } else {
                    throw "Unable to inspect members of Power BI allowed group '$grpId': $($_.Exception.Message)"
                }
            }
        }

        if ($staleGroups.Count -gt 0) {
            $staleGroupDescriptions = ($staleGroups | ForEach-Object { "'$($_.Name)' ($($_.Id))" } | Select-Object -Unique) -join ', '
            if (-not $WhatIfPreference) {
                if (-not [Environment]::UserInteractive) {
                    throw "Removing stale Power BI group references requires interactive confirmation. Remove $staleGroupDescriptions from the Power BI tenant setting manually, or rerun setup interactively."
                }
                do {
                    $cleanupChoice = Read-Host "Remove stale Power BI allowed-group reference(s) $staleGroupDescriptions? No Entra groups will be deleted [y/N]"
                    if ([string]::IsNullOrWhiteSpace($cleanupChoice) -or $cleanupChoice -match '^(n|no)$') {
                        throw "Power BI setup stopped because stale-reference cleanup was not confirmed. No group membership or tenant-setting changes were made."
                    }
                    if ($cleanupChoice -notmatch '^(y|yes)$') {
                        Write-Warning "Enter Y or N."
                    }
                } until ($cleanupChoice -match '^(y|yes)$')
            }
            $staleGroupIds = @($staleGroups | Select-Object -ExpandProperty Id -Unique)
            # Remove by object ID so a different valid group with the same display name is preserved.
            $ExistingGroups = @($ExistingGroups | Where-Object {
                $groupId = if ($_.graphId) { $_.graphId } else { $_.id }
                [string]$groupId -notin $staleGroupIds
            })
        }

        # Find an existing group to reuse or get the name for a new group.
        $selection = Resolve-PowerBIGroupSelection -AllowedGroups $selectableGroups `
            -DefaultGroupName $GroupName -M365Environment $M365Environment
        $targetGroupId = $selection.Id
        $targetGroupName = $selection.Name
        $isExistingGroupSelected = $selection.IsExisting

        $target = "ServicePrincipal $AppID / Power BI Admin APIs"
        $actionDesc = if ($selection.IsAllowed) {
            "Add service principal to existing allowed group '$targetGroupName' ($targetGroupId)"
        } elseif ($isExistingGroupSelected) {
            "Add service principal to existing group '$targetGroupName' ($targetGroupId) and allow it in the Power BI tenant setting"
        } else {
            "Create/use group '$targetGroupName', add service principal, and append to Power BI tenant setting"
        }
        if ($staleGroups.Count -gt 0) {
            $actionDesc += "; remove stale Power BI allowed-group reference(s): $staleGroupDescriptions"
        }

        if ($PSCmdlet.ShouldProcess($target, $actionDesc)) {
            $groupsToConfigure = @($ExistingGroups)
            $updateSetting = (-not $settingEnabled -or $staleGroups.Count -gt 0)

            # Create a new Entra security group if no existing group was found.
            if (-not $targetGroupId) {
                # Graph limits mailNickname to 64 ASCII characters and rejects punctuation.
                $mailNickname = [regex]::Replace($targetGroupName, '[^a-zA-Z0-9]', '')
                if (-not $mailNickname) { $mailNickname = 'ScubaGearPowerBI' }
                if ($mailNickname.Length -gt 64) { $mailNickname = $mailNickname.Substring(0, 64) }

                $groupBody = @{
                    displayName     = $targetGroupName
                    mailEnabled     = $false
                    mailNickname    = $mailNickname
                    securityEnabled = $true
                    description     = 'Security group for ScubaGear service principal Power BI read-only admin API access'
                }
                $groupUri = Get-ScubaGearGraphEndpoint -CmdletName 'New-MgGroup' -Environment $M365Environment
                if ([string]::IsNullOrWhiteSpace($groupUri)) {
                    throw "Unable to resolve the group-creation endpoint for environment '$M365Environment'."
                }
                $createdGroup = Invoke-GraphDirectly -Uri $groupUri -Method POST -Body $groupBody
                $targetGroupId = if ($createdGroup.id) { $createdGroup.id } elseif ($createdGroup.Id) { $createdGroup.Id } else { $createdGroup['id'] }
                if ([string]::IsNullOrWhiteSpace([string]$targetGroupId)) {
                    throw "Microsoft Graph created group '$targetGroupName' without returning an object ID."
                }
            }

            $membersResponse = Invoke-GraphDirectly -Commandlet Get-MgBetaGroupMember -M365Environment $M365Environment -ID $targetGroupId
            $members = if ($membersResponse.PSObject.Properties['Value']) { $membersResponse.Value } else { $membersResponse }
            if (-not ($members | Where-Object { ($_.Id -eq $ServicePrincipalID) -or ($_.id -eq $ServicePrincipalID) -or ($_.AppId -eq $AppID) -or ($_.appId -eq $AppID) })) {
                $catalog = Get-ScubaGearCatalog
                $graphBase = ($catalog | Where-Object { $_.entryType -eq 'graphConnect' -and $_.supportedEnv -contains $M365Environment }).endpointPath
                if (-not $graphBase) {
                    throw "Unable to resolve the Microsoft Graph base URL for environment '$M365Environment'."
                }
                $memberBody = @{ '@odata.id' = "$graphBase/v1.0/directoryObjects/$ServicePrincipalID" }
                $memberUri = Get-ScubaGearGraphEndpoint -CmdletName 'New-MgGroupMemberByRef' `
                    -Environment $M365Environment -Id $targetGroupId
                if ([string]::IsNullOrWhiteSpace($memberUri)) {
                    throw "Unable to resolve the group-member addition endpoint for environment '$M365Environment'."
                }
                $null = Invoke-GraphDirectly -Uri $memberUri -Method POST -Body $memberBody
            } else {
                Write-Verbose "Service principal $AppID is already a member of group '$targetGroupName'."
            }

            # Compare object IDs because display names are not unique.
            $groupAlreadyInSetting = $groupsToConfigure | Where-Object {
                $groupId = if ($_.graphId) { $_.graphId } else { $_.id }
                [string]$groupId -eq [string]$targetGroupId
            }
            if (-not $groupAlreadyInSetting) {
                $groupsToConfigure += [PSCustomObject]@{ graphId = $targetGroupId; name = $targetGroupName }
                $updateSetting = $true
            }

            if ($updateSetting) {
                $Endpoint = "/v1/admin/tenantsettings/AllowServicePrincipalsUseReadAdminAPIs/update"
                $Body = @{
                    enabled               = $true
                    enabledSecurityGroups = @($groupsToConfigure)
                }
                # Preserve existing optional fields, including explicit $false values, in the tenant-setting update.
                foreach ($propertyName in @('excludedSecurityGroups', 'properties', 'delegateToCapacity', 'delegateToDomain', 'delegateToWorkspace')) {
                    if ($ReadAdminAPISetting -and $ReadAdminAPISetting.PSObject.Properties[$propertyName] -and $null -ne $ReadAdminAPISetting.$propertyName) {
                        $Body[$propertyName] = $ReadAdminAPISetting.$propertyName
                    }
                }
                $jsonBody = $Body | ConvertTo-Json -Depth 10
                try {
                    $null = Invoke-ScubaRestMethod -BaseUrl $Token.BaseUrl -AccessToken $Token.AccessToken -Method "POST" -Endpoint $Endpoint -Body $jsonBody
                }
                catch {
                    # PS 5.1 may omit ErrorDetails; the error-code header survives response-body logging.
                    $ResponseHeaders = $_.Exception.Response.Headers
                    $ResponseErrorCode = if ($ResponseHeaders -is [System.Net.WebHeaderCollection]) {
                        $ResponseHeaders['x-ms-public-api-error-code']
                    } else {
                        $ResponseHeaders | Where-Object { $_.Key -eq 'x-ms-public-api-error-code' } | ForEach-Object { $_.Value }
                    }
                    # Some tenants return FeatureNotAvailable for this update; suggest manual configuration.
                    if ($_.ErrorDetails.Message -match '"errorCode"\s*:\s*"FeatureNotAvailable"' -or
                        @($ResponseErrorCode) -contains 'FeatureNotAvailable') {
                        $manualCleanup = if ($staleGroups.Count -gt 0) {
                            " Remove stale allowed-group reference(s) $staleGroupDescriptions from the Power BI tenant setting."
                        } else { "" }

                        Write-Warning "Power BI tenant-setting update returned 'FeatureNotAvailable' in environment '$M365Environment'. In the Power BI admin portal (Tenant settings > Admin API settings), enable 'Service principals can access read-only admin APIs' and include security group '$targetGroupName' ($targetGroupId) in the allowed security groups.$manualCleanup Then run Get-ScubaGearAppPermission to verify access."
                    }
                    throw
                }
            }
            return $true
        }
        else {
            Write-Output "WhatIf: Would configure Power BI read-only admin API access ($actionDesc)"
            return $false
        }
    }
    catch {
        Write-Warning "Failed to configure Power BI app registration: $($_.Exception.Message)"
        throw
    }
}

function New-ScubaGearServicePrincipal {
    <#
    .SYNOPSIS
        This is used to Create the Scuba Application for use with ScubaGear.

    .DESCRIPTION
        This will create the necessary Application and Service Principal permissions to run ScubaGear in non-interactive mode.

    .PARAMETER CertName
        Used to define your certificate name that will be stored on your device and used to interface with the ScubaGear application created in this script. The default is "ScubaGearCert"

    .PARAMETER M365Environment
        Used to define the environment that the application will be created in. The options are commercial, gcc, gcchigh, dod

    .PARAMETER ProductNames
        This allows you to define which products that the Service Principal will be configured for and only apply those needed permissions.
        Valid options are: 'aad', 'exo', 'sharepoint', 'teams', 'powerplatform', 'securitysuite', 'powerbi', '*' (which includes all products)

    .PARAMETER ServicePrincipalName
        Used to define the name of the Service Principal that will be created. The default is "ScubaGear Application"

    .PARAMETER CertValidityMonths
        Used to define the number of months that the certificate will be valid for. The default is 6 months. The maximum is 12 months.

    .EXAMPLE
        New-ScubaGearServicePrincipal -M365Environment commercial -ProductNames 'aad', 'exo'

        Creates a service principal with permissions for AAD and Exchange Online only.

    .EXAMPLE
        New-ScubaGearServicePrincipal -M365Environment commercial -ProductNames '*'

        Creates a service principal with permissions for all products.

    .EXAMPLE
        New-ScubaGearServicePrincipal -M365Environment gcchigh -ProductNames 'aad', 'exo', 'powerplatform' -ServicePrincipalName "MyScubaGear"

        Creates a service principal named "MyScubaGear" with permissions for AAD, Exchange Online, and Power Platform in GCC High.

    .EXAMPLE
        New-ScubaGearServicePrincipal -M365Environment dod -ProductNames '*' -CertValidityMonths 12

        Creates a service principal with all product permissions and a certificate valid for 12 months in DOD environment.

    .EXAMPLE
        New-ScubaGearServicePrincipal -M365Environment commercial -ProductNames 'aad', 'sharepoint', 'teams' -CertName "MyCustomCert"

        Creates a service principal with a custom certificate name for specific products.

    .OUTPUTS
        PSCustomObject with PSTypeName 'SCuBA.ServicePrincipal' containing:
        - ServicePrincipalName: Display name of the service principal
        - AppId: Application (client) ID
        - ProductNames: Products configured
        - M365Environment: Target environment
        - CertName: Certificate name
        - CertExpiresOn: Certificate expiration date
        - CertThumbprint: Certificate thumbprint
        - PowerPlatformRegistered: Power Platform status (if applicable)
        - PowerBIRegistered: Power BI status (if applicable)

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param (
        [Parameter(Mandatory=$false)]
        [string]$CertName = "ScubaGearCert-$((Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss'))Z",

        [Parameter(Mandatory=$true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment,

        [Parameter(Mandatory=$false)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetAllValidProductNames() })]
        [string[]]$ProductNames = '*',

        [Parameter(Mandatory=$false)]
        [ValidateLength(0, 120)]
        [string]$ServicePrincipalName = "ScubaGear Application",

        [Parameter(Mandatory=$false)]
        [ValidateRange(1, 12)]
        [int]$CertValidityMonths = 6
    )

    Try {
        # Handle wildcard for ProductNames
        if($ProductNames -contains '*'){
            # Expand to implemented products only
            $ProductNames = @([ScubaConfig]::GetSupportedProducts())
        }

        # Get permissions using the same approach as Get-ScubaGearAppPermission
        Write-Verbose "Getting permissions for products: $($ProductNames -join ', ')"

        # Get all service principal permissions (aad, exo, sharepoint)
        $allPermissions = Get-ServicePrincipalPermissions -Environment $M365Environment

        # Filter permissions based on selected products
        # scubaGearProduct is an array on each row, so use -contains instead of -in
        $filteredPermissions = $allPermissions | Where-Object {
            $prod = $_.scubaGearProduct
            ($ProductNames | Where-Object { $prod -contains $_ }).Count -gt 0
        }

        if ($(@($filteredPermissions).Count) -eq 0) {
            Write-Verbose "No API permissions needed for selected products (may require Entra role instead)"
            $filteredPermissions = @()
        } else {
            Write-Verbose "Found $(@($filteredPermissions).Count) API permissions for selected products"
        }

        # Note: There are Entra role requirements for certain products
        $PermissionFileRole = Get-ScubaGearServicePrincipalRole -Product $ProductNames

        # Create an object to store output
        $AppInfo = @()

        # Display what will be created
        $whatIfMessage = @"
Creating new ScubaGear Service Principal with the following configuration:
  - Display Name: $ServicePrincipalName
  - Products: $($ProductNames -join ', ')
  - Certificate Name: $CertName
  - Certificate Validity: $CertValidityMonths months
  - API Permissions: $(@($filteredPermissions).Count) permission(s)
  - Directory Roles: $($PermissionFileRole -join ', ')
"@

        if ($ProductNames -contains 'powerplatform') {
            $whatIfMessage += "`n  - Power Platform Registration: Yes"
        }
        if ($ProductNames -contains 'powerbi') {
            $whatIfMessage += "`n  - Power BI Read-Only Admin API Access: Yes"
        }

        if ($PSCmdlet.ShouldProcess($ServicePrincipalName, $whatIfMessage)) {
            try {
                # Connect to Microsoft Graph
                try {
                    $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("Application.ReadWrite.All", "RoleManagement.ReadWrite.Directory", "AppRoleAssignment.ReadWrite.All", "User.Read", "Group.ReadWrite.All")
                    Write-Verbose "Successfully connected to Microsoft Graph"
                }
                catch {
                    Write-Warning "Failed to connect to Microsoft Graph: $($_.Exception.Message)"
                }

                $Body = @{
                    DisplayName = $ServicePrincipalName
                }
                $app = Invoke-GraphDirectly -Commandlet New-MgApplication -Body $Body -M365Environment $M365Environment

            # Entra doesn't always update immediately, make sure app exists before we try to update its config
            $appExists = $false
            $maxRetries = 10
            $retryCount = 0
            while (!$appExists -and $retryCount -lt $maxRetries) {
                Start-Sleep -Seconds 2
                $retryCount++
                $appExists = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
                    '$filter' = "appId eq '$($app.AppId)'"
                }).Value
            }
            Write-Verbose "App Registration Application (Client) ID: $($app.Id)"

            $Body = @{
                appId = $app.AppId
            }
            $sp = Invoke-GraphDirectly -Commandlet New-MgServicePrincipal -Body $Body -M365Environment $M365Environment

            # Adding a delay to ensure the service principal is fully propagated before proceeding
            Write-Verbose "Waiting for service principal to propagate across Azure AD infrastructure..."
            $spExists = $false
            $maxRetries = 10
            $retryCount = 0
            while (!$spExists -and $retryCount -lt $maxRetries) {
                Start-Sleep -Seconds 3
                $retryCount++
                try {
                    $spCheck = (Invoke-GraphDirectly -Commandlet Get-MgServicePrincipal -M365Environment $M365Environment -queryParams @{
                        '$filter' = "id eq '$($sp.Id)'"
                    }).Value
                    if ($spCheck) {
                        $spExists = $true
                        Write-Verbose "Service principal confirmed after $retryCount attempts"
                    }
                } catch {
                    Write-Verbose "Service principal not yet available, attempt $retryCount of $maxRetries"
                }
            }

            # Only set API permissions if there are any
            if ($filteredPermissions.Count -gt 0) {
                try {
                    Write-Verbose "Setting up API permissions for the application"
                    $Null = Set-AppRegistrationPermission -AppID $app.AppId -ScubaGearSPPermissions $filteredPermissions -M365Environment $M365Environment -SkipConnect
                    Write-Verbose "Successfully assigned API permissions to the application"
                }
                catch {
                    Write-Warning "Failed to assign API permissions: $($_.Exception.Message)"
                    throw
                }
            } else {
                Write-Verbose "No API permissions to assign (Power Platform only)"
            }

            try {
                # Assign service principal to the required roles
                ForEach ($Role in $PermissionFileRole) {
                    $RoleName = $Role
                    $roleDefinition = (Invoke-GraphDirectly -Commandlet Get-MgRoleManagementDirectoryRoleDefinition -M365Environment $M365Environment -queryParams @{
                        '$filter' = "displayName eq '$($RoleName)'"
                    }).Value

                    if ($roleDefinition) {
                        # Use the existing Set-ScubaGearRole function
                        $Null = Set-ScubaGearRole -ServicePrincipalId $SP.Id -roleDefinitionID $roleDefinition.Id -M365Environment $M365Environment -SkipConnect
                    } else {
                        Write-Warning "Role definition not found for role: $RoleName"
                    }
                }
            } catch {
                Write-Warning "Failed to assign Service Principal to directory roles: $($_.Exception.Message)"
                throw
            }
        }
        catch {
            Write-Warning "Failed to create App Registration and Service Principal: $($_.Exception.Message)"
            throw
        }

        try{
            # Define Certificate settings
            $cert = New-SelfSignedCertificate -Subject "CN=$CertName" -CertStoreLocation "Cert:\CurrentUser\My" -KeyExportPolicy Exportable -KeySpec Signature -KeyLength 2048 -KeyAlgorithm RSA -HashAlgorithm SHA256 -NotAfter (Get-Date).AddMonths($CertValidityMonths)

            $base64Cert = [System.Convert]::ToBase64String($cert.RawData)

            # Define the Key Credentials Parameters
            $params = @{
                keyCredentials = @(
                    @{
                        endDateTime = $cert.NotAfter.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
                        startDateTime = $cert.NotBefore.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
                        type = "AsymmetricX509Cert"
                        usage = "Verify"
                        key = $base64Cert
                        displayName = "CN=$CertName"
                    }
                )
            }

            Write-Verbose "Successfully created certificate"
            Write-Verbose "Certficate expires on: $($cert.NotAfter)"
        } catch {
            Write-Warning "Failed to create certificate: $($_.Exception.Message)"
        }

        try {
            #Update the application above with the certificate.
            Invoke-GraphDirectly -Commandlet Update-MgApplication -Body $params -M365Environment $M365Environment -id $app.Id

            # Output the certificate information to AppInfo object
            $AppInfo = [PSCustomObject]@{
                PSTypeName = 'SCuBA.ServicePrincipal'
                ServicePrincipalName = $ServicePrincipalName
                AppId = $app.AppId
                ProductNames = $ProductNames
                M365Environment = $M365Environment
                CertName = $CertName
                CertExpiresOn = $cert.NotAfter
                CertThumbprint = $cert.Thumbprint
            }

            # Set default display properties
            Update-TypeData -TypeName 'SCuBA.ServicePrincipal' -DefaultDisplayPropertySet 'ServicePrincipalName', 'AppId', 'ProductNames', 'M365Environment', 'CertName', 'CertExpiresOn', 'CertThumbprint' -Force
        }
        catch {
            Write-Warning "Failed to update application with certificate: $($_.Exception.Message)"
        }

        # Set up Power Platform if it's in the ProductNames
        if($ProductNames -contains 'powerplatform'){
            try {
                # https://github.com/cisagov/ScubaGear/blob/main/docs/prerequisites/noninteractive.md#power-platform
                $appId = ($SP).AppID
                $TenantID = ($SP).AppOwnerOrganizationID

                Write-Verbose "Setting up Power Platform for the service principal"
                Set-PowerPlatformAppRegistration -AppID $appId -TenantId $TenantID -M365Environment $M365Environment
                Write-Verbose "Power Platform setup was successful"
                $AppInfo | Add-Member -MemberType NoteProperty -Name "PowerPlatformRegistered" -Value $true -Force
            } catch {
                Write-Warning "Failed to perform Power Platform registration: $($_.Exception.Message)"
                $AppInfo | Add-Member -MemberType NoteProperty -Name "PowerPlatformRegistered" -Value $false -Force
            }
        }

        # Set up Power BI if it's in the ProductNames
        if($ProductNames -contains 'powerbi'){
            try {
                $appId = ($SP).AppID
                $TenantID = ($SP).AppOwnerOrganizationID

                Write-Verbose "Setting up Power BI read-only admin API access for the service principal"
                $pbiSuccess = Add-PowerBIAppRegistration -AppID $appId -ServicePrincipalID ($SP).Id `
                    -TenantId $TenantID -M365Environment $M365Environment
                if ($pbiSuccess) {
                    Write-Verbose "Power BI read-only admin API setup was successful"
                    $AppInfo | Add-Member -MemberType NoteProperty -Name "PowerBIRegistered" -Value $true -Force
                } else {
                    $AppInfo | Add-Member -MemberType NoteProperty -Name "PowerBIRegistered" -Value $false -Force
                }
            } catch {
                Write-Warning "Failed to configure Power BI read-only admin API access: $($_.Exception.Message)"
                $AppInfo | Add-Member -MemberType NoteProperty -Name "PowerBIRegistered" -Value $false -Force
            }
        }
            return $AppInfo
        } else {
            Write-Output "Operation cancelled by user."
        }
    }catch{
        Write-Warning "Failed to create ScubaGear Application: $($_.Exception.Message)"
    }
}

function Get-ScubaGearAppCert {
    <#
    .SYNOPSIS
        Lists the current certificates associated with a app registration.

    .DESCRIPTION
        This function retrieves and displays all certificates associated with a app registration identified by its Application ID.

    .PARAMETER AppID
        The Application (client) ID of the app registration.

    .PARAMETER M365Environment
        The Microsoft 365 environment where the app registration exists.
        Valid values are: commercial, gcc, gcchigh, dod

    .EXAMPLE
        Get-ScubaGearAppCert -AppID "00000000-0000-0000-0000-000000000000" -M365Environment "commercial"

        Lists all certificates for the specified application in the commercial environment.

    .OUTPUTS
        PSCustomObject with PSTypeName 'SCuBA.AppCertificate' containing:
        - AppID: The application ID
        - ApplicationName: App display name
        - M365Environment: The environment
        - CertificateCount: Number of certificates
        - Certificates: Array of certificate objects
        - HasCertificates: Boolean
        - HasExpiredCerts: Boolean
        - HasExpiringSoon: Boolean
        - CertificatesSummary: Formatted summary string

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    try {
        $M365Environment = $M365Environment.ToLower()

        # Connect to Microsoft Graph with read-only permissions
        $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("Application.Read.All")
        Write-Verbose "Successfully connected to Microsoft Graph"

        # Find the application by AppID
        $app = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
            '$filter' = "appId eq '$AppID'"
        }).Value

        if (-not $app) {
            Write-Error "Application with AppID '$AppID' not found"
            return
        }

        # Check if certificates exist
        if (-not $app.keyCredentials -or $app.keyCredentials.Count -eq 0) {
            Write-Verbose "No certificates found for application: $($app.displayName)"

            $outputObject = [PSCustomObject]@{
                PSTypeName          = 'SCuBA.AppCertificate'
                AppID               = $AppID
                ApplicationName     = $app.displayName
                M365Environment     = $M365Environment
                CertificateCount    = 0
                Certificates        = @()
                CertificatesSummary = @()
                HasCertificates     = $false
                HasExpiredCerts     = $false
                HasExpiringSoon     = $false
            }

            Update-TypeData -TypeName 'SCuBA.AppCertificate' -DefaultDisplayPropertySet 'AppID', 'ApplicationName', 'CertificateCount', 'HasExpiredCerts', 'HasExpiringSoon' -Force
            return $outputObject
        }

        # Build certificate information array
        $certInfo = [System.Collections.ArrayList]::new()
        $summaryList = [System.Collections.ArrayList]::new()

        foreach ($cert in $app.keyCredentials) {
            $now = Get-Date
            $expiresOn = [DateTime]$cert.endDateTime
            $daysUntilExpiry = ($expiresOn - $now).Days

            $isExpired = $daysUntilExpiry -lt 0
            $isExpiringSoon = ($daysUntilExpiry -ge 0) -and ($daysUntilExpiry -le 30)

            # Convert byte array to hex string (PowerShell 5.1 compatible)
            $thumbprint = $cert.customKeyIdentifier

            # Add to certificate info array
            [void]$certInfo.Add([PSCustomObject]@{
                PSTypeName      = 'SCuBA.Certificate'
                DisplayName     = $cert.displayName
                Thumbprint      = $thumbprint
                ExpiresOn       = $expiresOn
                StartDate       = [DateTime]$cert.startDateTime
                DaysRemaining   = $daysUntilExpiry
                IsExpired       = $isExpired
                IsExpiringSoon  = $isExpiringSoon
            })

            # Build summary for this certificate
            $status = if ($isExpired) { "Expired" }
                     elseif ($isExpiringSoon) { "Expiring Soon" }
                     else { "Valid" }

            $expirationMessage = if ($isExpired) {
                "Expired: $($expiresOn.ToString('yyyy-MM-ddTHH:mm:ssZ')) ($([Math]::Abs($daysUntilExpiry)) days ago)"
            } elseif ($isExpiringSoon) {
                "Expires: $($expiresOn.ToString('yyyy-MM-ddTHH:mm:ssZ')) ($daysUntilExpiry days remaining)"
            } else {
                "Expires: $($expiresOn.ToString('yyyy-MM-ddTHH:mm:ssZ')) ($daysUntilExpiry days remaining)"
            }

            [void]$summaryList.Add([PSCustomObject]@{
                PSTypeName        = 'SCuBA.CertificateSummary'
                DisplayName       = $cert.displayName
                Status            = $status
                ExpirationMessage = $expirationMessage
                ExpiresOn         = $expiresOn.ToString('yyyy-MM-ddTHH:mm:ssZ')
                Thumbprint        = $thumbprint
            })
        }

        # Sort by expiration date and convert to array
        $certInfo = @($certInfo | Sort-Object -Property ExpiresOn)
        $summaryList = @($summaryList | Sort-Object -Property ExpiresOn)

        # Build output object with CertificatesSummary as a regular property
        $outputObject = [PSCustomObject]@{
            PSTypeName          = 'SCuBA.AppCertificate'
            AppID               = $AppID
            ApplicationName     = $app.displayName
            M365Environment     = $M365Environment
            CertificateCount    = $certInfo.Count
            Certificates        = $certInfo
            CertificatesSummary = $summaryList
            HasCertificates     = $true
            HasExpiredCerts     = @($certInfo | Where-Object { $_.IsExpired }).Count -gt 0
            HasExpiringSoon     = @($certInfo | Where-Object { $_.IsExpiringSoon }).Count -gt 0
        }

        # Set default display properties
        Update-TypeData -TypeName 'SCuBA.AppCertificate' -DefaultDisplayPropertySet 'AppID', 'ApplicationName', 'CertificateCount', 'HasExpiredCerts', 'HasExpiringSoon' -Force

        # Set default display for CertificateSummary type
        Update-TypeData -TypeName 'SCuBA.CertificateSummary' -DefaultDisplayPropertySet 'DisplayName', 'Status', 'ExpirationMessage', 'Thumbprint' -Force

        return $outputObject
    } catch {
        Write-Error "Failed to retrieve application certificates: $($_.Exception.Message)"
        throw
    }
}

function Remove-ScubaGearAppCert {
    <#
    .SYNOPSIS
        Removes a certificate from a ScubaGear app registration.

    .DESCRIPTION
        This function removes a certificate identified by its thumbprint from a app registration associated with a specified Application ID.

    .PARAMETER AppID
        The Application (client) ID of the app registration.

    .PARAMETER CertThumbprint
        The thumbprint of the certificate to be removed.

    .PARAMETER M365Environment
        The Microsoft 365 environment where the app registration exists.
        Valid values are: commercial, gcc, gcchigh, dod

    .EXAMPLE
        Remove-ScubaGearAppCert -AppID "00000000-0000-0000-0000-000000000000" -CertThumbprint "1234567890ABCDEF1234567890ABCDEF12345678" -M365Environment "commercial"

        Removes the certificate with the specified thumbprint from the application.

    .EXAMPLE
        Remove-ScubaGearAppCert -AppID "00000000-0000-0000-0000-000000000000" -CertThumbprint "1234567890ABCDEF1234567890ABCDEF12345678" -M365Environment "commercial" -WhatIf

        Shows what would happen if the command were to run without actually removing the certificate.

    .EXAMPLE
        Remove-ScubaGearAppCert -AppID "00000000-0000-0000-0000-000000000000" -CertThumbprint "1234567890ABCDEF1234567890ABCDEF12345678" -M365Environment "commercial" -Confirm:$false

        Removes the certificate without prompting for confirmation.

    .OUTPUTS
        None. Outputs status messages to the console. Returns $null if app not found.

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $true)]
        [ValidatePattern("^[0-9A-F]{40}$")]
        [string]$CertThumbprint,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    try {
        $M365Environment = $M365Environment.ToLower()

        # Connect to Microsoft Graph with write permissions
        $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("Application.ReadWrite.All")
        Write-Verbose "Successfully connected to Microsoft Graph"

        # Find the application by AppID
        $app = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
            '$filter' = "appId eq '$AppID'"
        }).Value

        if ($app) {
            # Get existing key credentials
            $existingKeyCredentials = $app.keyCredentials

            # Find the certificate to remove
            $certToRemove = $existingKeyCredentials | Where-Object { $_.CustomKeyIdentifier -eq $CertThumbprint }

            if ($certToRemove) {
                # Create descriptive target name for ShouldProcess
                $targetDescription = "Certificate '$($certToRemove.DisplayName)' with thumbprint '$CertThumbprint' from application '$($app.DisplayName)'"

                # Use ShouldProcess to support -WhatIf and -Confirm
                if ($PSCmdlet.ShouldProcess($targetDescription, "Remove")) {
                    # Prepare updated list of certificates (excluding the one to be removed)
                    $updatedKeyCredentials = @()

                    foreach ($existingKey in $existingKeyCredentials) {
                        if ($existingKey.CustomKeyIdentifier -ne $CertThumbprint) {
                            # Format the certificate data correctly
                            $formattedKey = @{
                                customKeyIdentifier = $existingKey.CustomKeyIdentifier
                                displayName = $existingKey.DisplayName
                                keyId = $existingKey.KeyId
                                type = $existingKey.Type
                                usage = $existingKey.Usage
                                startDateTime = ([datetime]$existingKey.StartDateTime).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
                                endDateTime = ([datetime]$existingKey.EndDateTime).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
                            }
                            $updatedKeyCredentials += $formattedKey
                        }
                    }

                    # Update the application with the remaining certificates
                    $params = @{
                        keyCredentials = $updatedKeyCredentials
                    }

                    Invoke-GraphDirectly -Commandlet Update-MgApplication -Body $params -M365Environment $M365Environment -id $app.Id

                    # Create result object
                    $result = [PSCustomObject]@{
                        Success = $true
                        RemovedCertificate = $certToRemove.DisplayName
                        Thumbprint = $CertThumbprint
                        AppName = $app.DisplayName
                        AppId = $AppID
                    }
                    Write-Output "Certificate '$($certToRemove.DisplayName)' with thumbprint '$CertThumbprint' successfully removed"
                    return $result
                }
                else {
                    # Return info about what would have been removed if -WhatIf was used
                    $whatIfResult = [PSCustomObject]@{
                        Operation = "WhatIf"
                        CertificateToRemove = $certToRemove.DisplayName
                        Thumbprint = $CertThumbprint
                        AppName = $app.DisplayName
                        AppId = $AppID
                    }
                    return $whatIfResult
                }
            } else {
                Write-Warning "Certificate with thumbprint '$CertThumbprint' not found in application"
                return $null
            }
        } else {
            Write-Warning "Application ID: $AppID not found"
            return $null
        }
    } catch {
        Write-Warning "Failed to remove certificate: $($_.Exception.Message)"
        throw
    }
}

function New-ScubaGearAppCert {
    <#
    .SYNOPSIS
        Creates and adds a new certificate to a ScubaGear app registration.

    .DESCRIPTION
        This function creates a new self-signed certificate and adds it to a app registration identified by its Application ID.

    .PARAMETER AppID
        The Application (client) ID of the app registration.

    .PARAMETER CertName
        The name for the new certificate. If not specified, a name with timestamp will be generated.

    .PARAMETER CertValidityMonths
        The number of months the certificate should be valid for. Default is 6, maximum is 12.

    .PARAMETER M365Environment
        The Microsoft 365 environment where the app registration exists.
        Valid values are: commercial, gcc, gcchigh, dod

    .EXAMPLE
        New-ScubaGearAppCert -AppID "00000000-0000-0000-0000-000000000000" -CertName "MyNewCert" -M365Environment "commercial"

        Creates a new certificate named "MyNewCert" valid for 6 months and adds it to the application.

    .EXAMPLE
        New-ScubaGearAppCert -AppID "00000000-0000-0000-0000-000000000000" -CertValidityMonths 12 -M365Environment "gcchigh"

        Creates a new certificate with an auto-generated name valid for 12 months and adds it to the application.

    .OUTPUTS
        PSCustomObject containing:
        - DisplayName: Certificate name
        - Thumbprint: Certificate thumbprint
        - ExpiresOn: Expiration date
        - CreatedOn: Creation date

    .NOTES
        Author       : ScubaGear Team
        Prerequisite : PowerShell 5.1 or later
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({
            if ([guid]::TryParse($_, [ref][guid]::Empty)) {
                return $true
            }
            throw "AppID must be a valid GUID format: $($_)"
        })]
        [string]$AppID,

        [Parameter(Mandatory = $false)]
        [string]$CertName = "ScubaGearCert-$((Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss'))Z",

        [Parameter(Mandatory = $false)]
        [ValidateRange(1, 12)]
        [int]$CertValidityMonths = 6,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -in [ScubaConfig]::GetSupportedEnvironments() })]
        [string]$M365Environment
    )

    try {
        $M365Environment = $M365Environment.ToLower()

        # Connect to Microsoft Graph with write permissions
        $Null = Connect-GraphHelper -M365Environment $M365Environment -Scopes @("Application.ReadWrite.All")
        Write-Verbose "Successfully connected to Microsoft Graph"

        # Find the application by AppID
        $app = (Invoke-GraphDirectly -Commandlet Get-MgBetaApplication -M365Environment $M365Environment -queryParams @{
            '$filter' = "appId eq '$AppID'"
        }).Value

        if ($app) {
            # Create the new certificate
            $cert = New-SelfSignedCertificate -Subject "CN=$CertName" -CertStoreLocation "Cert:\CurrentUser\My" -KeyExportPolicy Exportable -KeySpec Signature -KeyLength 2048 -KeyAlgorithm RSA -HashAlgorithm SHA256 -NotAfter (Get-Date).AddMonths($CertValidityMonths)
            $certBase64Value = [System.Convert]::ToBase64String($cert.RawData)

            # Format the new certificate
            $newKeyCredential = @{
                displayName = "CN=$CertName"
                endDateTime = $cert.NotAfter.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
                key = $certBase64Value
                type = "AsymmetricX509Cert"
                usage = "Verify"
                startDateTime = $cert.NotBefore.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
            }

            # Get existing certificates
            $existingKeyCredentials = $app.keyCredentials
            $updatedKeyCredentials = @()

            # Format existing certificates
            if ($existingKeyCredentials) {
                foreach ($existingKey in $existingKeyCredentials) {
                    $formattedExistingKey = @{
                        customKeyIdentifier = $existingKey.CustomKeyIdentifier
                        displayName = $existingKey.DisplayName
                        endDateTime = ([datetime]$existingKey.EndDateTime).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
                        keyId = $existingKey.KeyId
                        startDateTime = ([datetime]$existingKey.StartDateTime).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
                        type = $existingKey.Type
                        usage = $existingKey.Usage
                    }
                    $updatedKeyCredentials += $formattedExistingKey
                }
            }

            # Add the new certificate to the collection
            $updatedKeyCredentials += $newKeyCredential

            # Update the application with the new certificate collection
            $payload = @{
                keyCredentials = $updatedKeyCredentials
            }

            Invoke-GraphDirectly -Commandlet Update-MgApplication -Body $payload -M365Environment $M365Environment -id $app.Id

            # Create result object with certificate information
            $certInfo = [PSCustomObject]@{
                Thumbprint = $cert.Thumbprint
                DisplayName = "CN=$CertName"
                AppID = $app.AppId
                AppRegistrationName = $app.DisplayName
                ExpiresOn = $cert.NotAfter
                StartDate = $cert.NotBefore
                Organization = $app.publisherDomain
            }

            Write-Output "Successfully added new certificate '$CertName' to application"
            return $certInfo
        } else {
            Write-Warning "Application ID: $AppID not found"
            return $null
        }
    } catch {
        Write-Warning "Failed to add new certificate: $($_.Exception.Message)"
        throw
    }
}

Export-ModuleMember -Function New-ScubaGearServicePrincipal, Get-ScubaGearAppPermission, Get-ScubaGearAppCert, Remove-ScubaGearAppCert, New-ScubaGearAppCert, Set-ScubaGearAppPermission
