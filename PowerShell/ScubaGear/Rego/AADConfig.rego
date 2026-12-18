package aad
import rego.v1
import data.utils.report.NotCheckedDetails
import data.utils.report.CheckedSkippedDetails
import data.utils.report.ReportDetailsBoolean
import data.utils.report.ReportDetailsString
import data.utils.key.ContainsValue
import data.utils.key.FilterArray
import data.utils.key.ConvertToSetWithKey
import data.utils.key.ConvertToSet
import data.utils.aad.ReportFullDetailsArray
import data.utils.aad.ReportDetailsArrayLicenseWarning
import data.utils.aad.ReportDetailsArrayLicenseWarningCap
import data.utils.aad.UserExclusionsFullyExempt
import data.utils.aad.GroupExclusionsFullyExempt
import data.utils.aad.AppExclusionsFullyExempt
import data.utils.aad.AgentExclusionsFullyExempt
import data.utils.aad.GuestUserExclusionsFullyExempt
import data.utils.aad.Aad2P2Licenses
import data.utils.aad.P2LicenseCoverageNote
import data.utils.aad.ReportDetailsWithP2Coverage
import data.utils.aad.AgentLicenses
import data.utils.aad.LicenseDataAvailable
import data.utils.aad.IsPhishingResistantMFA
import data.utils.aad.IsGeneralMFA
import data.utils.aad.IsMediumAndHighSignInRisk
import data.utils.aad.IsSignInFrequencyEveryTime
import data.utils.aad.CAPLINK
import data.utils.aad.DomainReportDetails
import data.utils.aad.INT_MAX
import data.utils.key.Count
import data.utils.aad.EnsureTrimmedArray
import data.utils.aad.CapEval
import data.utils.aad.CapNearMissDetails
import data.utils.aad.NearMissAnalyzerDetails


#############
# Constants #
#############

RESTRICTEDACCESS := "2af84b1e-32c8-42b7-82bc-daa82404023b" #gitleaks:allow

LIMITEDACCESS := "10dae51f-b6af-4016-8d66-8c2a99b929b3" #gitleaks:allow

MEMBERUSER := "a0b1b346-4d3e-4e8b-98f8-753987be4970"


############
# MS.AAD.1 #
############

#
# MS.AAD.1.1v1
#--

# Check the basic and special conditions for the policy
LegacyAuthenticationBaseCheck(policy) if {
    ### Common checks for conditional access policies
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    "other" in policy.Conditions.ClientAppTypes
    "exchangeActiveSync" in policy.Conditions.ClientAppTypes
    "block" in policy.GrantControls.BuiltInControls
    ###
}

# Only match policies with user and group exclusions per the confile file
LegacyAuthenticationEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.1.1v1")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.1.1v1")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.1.1v1")},
        {"label": "guest exclusions", "ok": GuestUserExclusionsFullyExempt(policy, "MS.AAD.1.1v1")},
    ]
    result := CapEval(LegacyAuthenticationBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
LegacyAuthentication contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := LegacyAuthenticationEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
LegacyAuthenticationNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := LegacyAuthenticationEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions
tests contains {
    "PolicyId": "MS.AAD.1.1v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": LegacyAuthentication,
    "ReportDetails": ReportDetails,
    "NearMisses": LegacyAuthenticationNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        LegacyAuthentication,
        LegacyAuthenticationNeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportFullDetailsArray(LegacyAuthentication, DescriptionString),
            NearMissReportDetails,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Status := Count(LegacyAuthentication) > 0
}
#--

############
# MS.AAD.2 #
############

#
# MS.AAD.2.1v2
#--

# Rego treats everything inside an if-body as an AND, so a policy must list both
# levels in a single policy to be counted. Two separate single-level policies do not satisfy this.
TargetsHighAndMediumUserRisk(policy) if {
    "high" in policy.Conditions.UserRiskLevels
    "medium" in policy.Conditions.UserRiskLevels
}

# "Require risk remediation" is not supported for external users (see MS.AAD.2.6v1). Local guest users
# (internalGuest) are not in this set because their credentials live in the tenant and they can remediate.
ExternalGuestUserTypes := {
    "b2bCollaborationGuest",
    "b2bCollaborationMember",
    "b2bDirectConnectUser",
    "otherExternalUser",
    "serviceProvider",
}

# The policy excludes every external guest user type from all external Microsoft Entra organizations
ExcludesExternalGuestUsers(policy) if {
    Guests := object.get(policy.Conditions.Users, "ExcludeGuestsOrExternalUsers", null)
    Guests != null
    ExcludedTypes := ConvertToSet(split(Guests.GuestOrExternalUserTypes, ","))
    count(ExternalGuestUserTypes - ExcludedTypes) == 0
    # "enumerated" excludes only specific organizations, leaving guests from other organizations in scope
    lower(Guests.ExternalTenants.MembershipKind) == "all"
}

# Excluding the external guest user types is part of the policy configuration and needs no exemption.
# Excluding any other guest type (internalGuest) is a normal exclusion that must be in the config file.
default OtherGuestExclusionsFullyExempt(_, _) := false

OtherGuestExclusionsFullyExempt(Policy, _) := true if {
    object.get(Policy.Conditions.Users, "ExcludeGuestsOrExternalUsers", null) == null
}

OtherGuestExclusionsFullyExempt(Policy, PolicyID) := true if {
    Guests := object.get(Policy.Conditions.Users, "ExcludeGuestsOrExternalUsers", null)
    Guests != null
    OtherTypes := ConvertToSet(split(Guests.GuestOrExternalUserTypes, ",")) - ExternalGuestUserTypes
    Allowed := ConvertToSet(object.get(
        input, ["scuba_config", "Aad", PolicyID, "CapExclusions", "GuestUserTypes"], []))
    count(OtherTypes - Allowed) == 0
}

# If policy matches basic conditions, special conditions,
# & all exclusions are intentional, save the policy name
RemediateUserRiskBaseCheck(policy) if {
    ### Common checks for conditional access policies
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    ExcludesExternalGuestUsers(policy)
    TargetsHighAndMediumUserRisk(policy)
    "riskRemediation" in policy.GrantControls.BuiltInControls
    # riskRemediation must be paired with a phishing-resistant authentication strength using AND
    IsPhishingResistantMFA(policy) == true
    policy.GrantControls.Operator == "AND"
    # Microsoft recommends separate policies for user risk and sign-in risk
    NoSignInRiskLevels(policy)
    policy.SessionControls.SignInFrequency.IsEnabled == true
    policy.SessionControls.SignInFrequency.FrequencyInterval == "everyTime"
    ###
}

NoSignInRiskLevels(policy) if {
    policy.Conditions.SignInRiskLevels == null
}

NoSignInRiskLevels(policy) if {
    count(policy.Conditions.SignInRiskLevels) == 0
}

NoSignInRiskLevels(policy) if {
    not "SignInRiskLevels" in object.keys(policy.Conditions)
}

# Only match policies with user and group exclusions per the confile file.
# The external guest user types must be excluded (see ExcludesExternalGuestUsers) and need no config
# exemption, because "Require risk remediation" is not supported for them (see MS.AAD.2.6v1).
RemediateUserRiskEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.2.1v2")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.2.1v2")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.2.1v2")},
        {"label": "guest exclusions", "ok": OtherGuestExclusionsFullyExempt(policy, "MS.AAD.2.1v2")},
    ]
    result := CapEval(RemediateUserRiskBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
RemediateUserRisk contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := RemediateUserRiskEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
RemediateUserRiskNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := RemediateUserRiskEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions & has correct
# licence.
tests contains {
    "PolicyId": "MS.AAD.2.1v2",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": RemediateUserRisk,
    "ReportDetails": ReportDetails,
    "NearMisses": RemediateUserRiskNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        RemediateUserRisk,
        RemediateUserRiskNeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportDetailsArrayLicenseWarning(RemediateUserRisk, DescriptionString),
            NearMissReportDetails,
            P2LicenseCoverageNote,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(RemediateUserRisk) > 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.2.2v1
#--

# At this time we are unable to test for X because of Y
tests contains {
    "PolicyId": "MS.AAD.2.2v1",
    "Criticality": "Should/Not-Implemented",
    "Commandlet": [],
    "ActualValue": [],
    "ReportDetails": NotCheckedDetails("MS.AAD.2.2v1"),
    "RequirementMet": false
}
#--

#
# MS.AAD.2.3v2
#--

# If policy matches basic conditions & special conditions, the exclusions
# are checked separately
PasswordlessSignInRiskBaseCheck(policy) if {
    ### Common checks for conditional access policies
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    IsMediumAndHighSignInRisk(policy) == true
    IsPhishingResistantMFA(policy) == true
    IsSignInFrequencyEveryTime(policy) == true
    ###
}

# Exclusions are not checked against the config file when selecting candidate
# policies so the users excluded from a policy that would otherwise meet this
# control can still be evaluated by MS.AAD.2.4v1. Users that authenticate with
# a password may be excluded from this policy, those users are checked in
# MS.AAD.2.4v1.
PasswordlessCandidatePolicies contains CAPolicy if {
    some CAPolicy in input.conditional_access_policies
    PasswordlessSignInRiskBaseCheck(CAPolicy)
}

# Only match policies with user and group exclusions per the confile file
PasswordlessSignInRiskEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.2.3v2")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.2.3v2")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.2.3v2")},
        {"label": "guest exclusions", "ok": GuestUserExclusionsFullyExempt(policy, "MS.AAD.2.3v2")},
    ]
    result := CapEval(PasswordlessSignInRiskBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
PasswordlessSignInRiskPolicies contains CAPolicy if {
    some CAPolicy in input.conditional_access_policies
    eval := PasswordlessSignInRiskEval(CAPolicy)
    eval.status == "pass"
}

PasswordlessSignInRiskNames contains CAPolicy.DisplayName if {
    some CAPolicy in PasswordlessSignInRiskPolicies
}

# Check if any conditional access policies meet the conditions but have missing exclusions
PasswordlessSignInRiskNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := PasswordlessSignInRiskEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions & has correct
# licence.
tests contains {
    "PolicyId": "MS.AAD.2.3v2",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": PasswordlessSignInRiskNames,
    "ReportDetails": ReportDetails,
    "NearMisses": PasswordlessSignInRiskNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    NearMissReportDetails := CapNearMissDetails(
        PasswordlessSignInRiskNames,
        PasswordlessSignInRiskNeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportDetailsArrayLicenseWarning(PasswordlessSignInRiskNames, SignInRiskDescriptionStr),
            NearMissReportDetails,
            P2LicenseCoverageNote,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(PasswordlessSignInRiskNames) > 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.2.4v1
#--

# If policy matches basic conditions, special conditions,
# & all exclusions are intentional, save the policy
PasswordSignInRiskPolicies contains CAPolicy if {
    some CAPolicy in input.conditional_access_policies

    ### Common checks for conditional access policies
    ContainsValue(CAPolicy.Conditions.Applications.IncludeApplications, "All") == true
    Count(CAPolicy.Conditions.Users.ExcludeRoles) == 0
    CAPolicy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    # Must target at least one user or group
    HasIncludedUsersOrGroups(CAPolicy) == true
    IsMediumAndHighSignInRisk(CAPolicy) == true
    IsGeneralMFA(CAPolicy) == true
    IsSignInFrequencyEveryTime(CAPolicy) == true
    ###

    # Only match policies with user and group exclusions per the confile file
    UserExclusionsFullyExempt(CAPolicy, "MS.AAD.2.4v1") == true
    GroupExclusionsFullyExempt(CAPolicy, "MS.AAD.2.4v1") == true
    AppExclusionsFullyExempt(CAPolicy, "MS.AAD.2.4v1") == true
    GuestUserExclusionsFullyExempt(CAPolicy, "MS.AAD.2.4v1") == true
}

HasIncludedUsersOrGroups(CAPolicy) := true if {
    Count(CAPolicy.Conditions.Users.IncludeUsers) > 0
    CAPolicy.Conditions.Users.IncludeUsers != ["None"]
} else := true if {
    Count(CAPolicy.Conditions.Users.IncludeGroups) > 0
} else := false

PasswordSignInRiskNames contains CAPolicy.DisplayName if {
    some CAPolicy in PasswordSignInRiskPolicies
}

# When a policy meets MS.AAD.2.3v2 those policies are used, otherwise the candidate
# policies are used so users excluded from a policy that fails only because the
# exclusions are not in the config file are still evaluated
PasswordlessScopePolicies := PasswordlessSignInRiskPolicies if {
    Count(PasswordlessSignInRiskPolicies) > 0
} else := PasswordlessCandidatePolicies

# Users and groups excluded by a policy
ExcludedUserAndGroupIds(CAPolicy) := {Id |
    some Id in CAPolicy.Conditions.Users.ExcludeUsers
} | {Id |
    some Id in CAPolicy.Conditions.Users.ExcludeGroups
}

# Users and groups excluded from the MS.AAD.2.3v2 policy. These are
# the users that authenticate with a password. When more than one policy is
# in scope, an ID is only excluded if every one of those policies excludes it,
# otherwise another policy still covers that user or group.
PasswordlessExcludedIds contains Id if {
    some CAPolicy in PasswordlessScopePolicies
    some Id in ExcludedUserAndGroupIds(CAPolicy)
    every OtherPolicy in PasswordlessScopePolicies {
        Id in ExcludedUserAndGroupIds(OtherPolicy)
    }
}

# Users and groups excluded from a policy that meets this control
# (i.e., emergency access accounts)
PasswordExcludedIds contains Id if {
    some CAPolicy in PasswordSignInRiskPolicies
    some Id in CAPolicy.Conditions.Users.ExcludeUsers
}

PasswordExcludedIds contains Id if {
    some CAPolicy in PasswordSignInRiskPolicies
    some Id in CAPolicy.Conditions.Users.ExcludeGroups
}

# Users and groups targeted by a policy that meets this control
PasswordIncludedIds contains Id if {
    some CAPolicy in PasswordSignInRiskPolicies
    some Id in CAPolicy.Conditions.Users.IncludeUsers
}

PasswordIncludedIds contains Id if {
    some CAPolicy in PasswordSignInRiskPolicies
    some Id in CAPolicy.Conditions.Users.IncludeGroups
}

# True if any policy that meets this control targets all users
default PasswordSignInRiskTargetsAll := false
PasswordSignInRiskTargetsAll := true if {
    some CAPolicy in PasswordSignInRiskPolicies
    ContainsValue(CAPolicy.Conditions.Users.IncludeUsers, "All") == true
}

# Users that belong to a group referenced by the sign-in risk policies. The provider
# resolves the members, including members of nested groups, and only lists groups whose
# membership was read. This is undefined for users and for groups that could not be read.
GroupMembers(GroupId) := Members if {
    GroupMembersRead(GroupId)
    Members := {Id | some Id in input.group_members[GroupId]}
}

# True if the provider read the members of the group. Groups that could not be read are
# missing from group_members, as is the whole field when the data comes from an older export.
GroupMembersRead(GroupId) if {
    is_array(object.get(object.get(input, "group_members", {}), GroupId, null))
}

# Groups excluded from the MS.AAD.2.3v2 policy
PasswordlessExcludedGroupIds contains Id if {
    some CAPolicy in PasswordlessScopePolicies
    some Id in CAPolicy.Conditions.Users.ExcludeGroups
    Id in PasswordlessExcludedIds
}

# Groups included in or excluded from a policy that meets this control
PasswordGroupIds contains Id if {
    some CAPolicy in PasswordSignInRiskPolicies
    some Id in CAPolicy.Conditions.Users.IncludeGroups
}

PasswordGroupIds contains Id if {
    some CAPolicy in PasswordSignInRiskPolicies
    some Id in CAPolicy.Conditions.Users.ExcludeGroups
}

# Coverage of the users and groups that one control sets aside by the policies of another control.
# A scope is an object with:
#   required       the users and groups that must be covered
#   requiredGroups the groups within required
#   included       the users and groups targeted by the policies that meet the covering control
#   excluded       the users and groups excluded from those policies. Exclusions are always listed in the
#                  config file, otherwise the policy is not matched, so they are intentional.
#   targetsAll     true if one of those policies targets all users
#   policyGroups   the groups included in or excluded from those policies
# The IDs are compared first and the group membership is only looked at for the IDs that do not match.

# Users and groups that do not appear by ID in the policies of the covering control
UnmatchedIds(Scope) := {Id |
    some Id in Scope.required
    not Id in Scope.excluded
    not Id in Scope.included
    not Scope.targetsAll
}

# Users that are targeted by or intentionally excluded from the policies of the covering control,
# either directly or as a member of a group
CoveredUserIds(Scope) := {Id |
    some Id in Scope.included
} | {Id |
    some Id in Scope.excluded
} | {Member |
    some Id in Scope.included
    some Member in GroupMembers(Id)
} | {Member |
    some Id in Scope.excluded
    some Member in GroupMembers(Id)
}

# A user is uncovered unless they are targeted directly or through a group. A group is uncovered when its
# membership could not be read or any of its members are not targeted. A group with no members affects
# nobody so it is covered.
UncoveredSubjectIds(Scope) := {Id |
    some Id in UnmatchedIds(Scope)
    not Id in Scope.requiredGroups
    not Id in CoveredUserIds(Scope)
} | {Id |
    some Id in UnmatchedIds(Scope)
    Id in Scope.requiredGroups
    not GroupMembersRead(Id)
} | {Id |
    some Id in UnmatchedIds(Scope)
    Id in Scope.requiredGroups
    count(GroupMembers(Id) - CoveredUserIds(Scope)) > 0
}

# A group that is only partly covered is listed with the members that are not targeted
UncoveredEntry(Id, Scope) := $"{Id} (members not targeted: {MissingIds})" if {
    Missing := GroupMembers(Id) - CoveredUserIds(Scope)
    count(Missing) > 0
    MissingIds := concat(", ", Missing)
} else := Id

UncoveredEntries(Scope) := {Entry |
    some Id in UncoveredSubjectIds(Scope)
    Entry := UncoveredEntry(Id, Scope)
}

# Users and groups that are covered through group membership, instead of matching by ID, are
# reported so the policies can be made to match.
CoveredByMembershipIds(Scope) := {Id |
    some Id in UnmatchedIds(Scope)
    not Id in UncoveredSubjectIds(Scope)
    not Id in Scope.requiredGroups
} | {Id |
    some Id in UnmatchedIds(Scope)
    not Id in UncoveredSubjectIds(Scope)
    count(GroupMembers(Id)) > 0
}

MembershipCoverageNotes(Scope, Source) := [Note] if {
    Covered := CoveredByMembershipIds(Scope)
    count(Covered) > 0
    Ids := concat(", ", Covered)
    Note := concat(" ", [
        $"The following user(s) or group(s) {Source} are covered through group membership",
        $"rather than matching object IDs: {Ids}.",
        "For ease of governance, exclude and target the same users and groups in both policies"
    ])
} else := []

# Groups whose membership could not be read are only matched by ID
UnresolvedGroupIds(Scope) := {Id |
    count(UnmatchedIds(Scope)) > 0
    some Id in Scope.policyGroups
    not GroupMembersRead(Id)
} | {Id |
    some Id in UnmatchedIds(Scope)
    Id in Scope.requiredGroups
    not GroupMembersRead(Id)
}

UnresolvedGroupNotes(Scope) := [Note] if {
    Unresolved := UnresolvedGroupIds(Scope)
    count(Unresolved) > 0
    GroupIds := concat(", ", Unresolved)
    Note := $"Group membership could not be read for {GroupIds}, so those groups are only matched by object ID"
} else := []

# The users and groups excluded from the MS.AAD.2.3v2 policy that MS.AAD.2.4v1 must cover
PasswordCoverageScope := {
    "required": PasswordlessExcludedIds,
    "requiredGroups": PasswordlessExcludedGroupIds,
    "included": PasswordIncludedIds,
    "excluded": PasswordExcludedIds,
    "targetsAll": PasswordSignInRiskTargetsAll,
    "policyGroups": PasswordGroupIds,
}

UncoveredPasswordIds := UncoveredEntries(PasswordCoverageScope)

PasswordMembershipNotes := MembershipCoverageNotes(PasswordCoverageScope, "excluded from the MS.AAD.2.3v2 policy")

PasswordUnresolvedNotes := UnresolvedGroupNotes(PasswordCoverageScope)

PasswordSignInRiskDetails(Policies, Uncovered) := ReportDetailsArrayLicenseWarningCap(Policies, SignInRiskDescriptionStr) if {
    Count(Aad2P2Licenses) == 0
} else := Details if {
    Count(Uncovered) > 0
    UncoveredMessage := concat(": ", [
        "The following user(s) or group(s) are excluded from the MS.AAD.2.3v2 policy but not targeted by a policy that meets this requirement",
        concat(", ", Uncovered)
    ])
    Details := concat(". ", array.flatten([
        ReportFullDetailsArray(Policies, SignInRiskDescriptionStr),
        UncoveredMessage,
        PasswordUnresolvedNotes,
        PasswordMembershipNotes,
        CAPLINK
    ]))
} else := Details if {
    Count(Policies) > 0
    Count(PasswordlessScopePolicies) == 0
    Details := concat(". ", [
        ReportFullDetailsArray(Policies, SignInRiskDescriptionStr),
        "No enabled policy that meets the MS.AAD.2.3v2 requirements was found, so the users and groups that must be targeted by this policy cannot be determined",
        CAPLINK
    ])
} else := Details if {
    Count(Policies) == 0
    PasswordlessCoversAllUsers
    Details := $"{SignInRiskNotRequiredStr}. {CAPLINK}"
} else := Details if {
    Count(Policies) > 0
    count(PasswordMembershipNotes) > 0
    Details := concat(". ", array.flatten([
        ReportFullDetailsArray(Policies, SignInRiskDescriptionStr),
        PasswordMembershipNotes,
        CAPLINK
    ]))
} else := ReportDetailsArrayLicenseWarningCap(Policies, SignInRiskDescriptionStr)

SignInRiskNotRequiredStr := "No users or groups are excluded from the MS.AAD.2.3v2 policy, so a separate policy for password users is not required"

SignInRiskDescriptionStr := "conditional access policy(s) found that meet(s) all requirements"

# True if a policy meets MS.AAD.2.3v2 and does not exclude any users or groups,
# so every user is covered by the passwordless policy
default PasswordlessCoversAllUsers := false
PasswordlessCoversAllUsers := true if {
    Count(PasswordlessSignInRiskPolicies) > 0
    Count(PasswordlessExcludedIds) == 0
}

# A policy for password users is required unless every user is covered by the
# MS.AAD.2.3v2 policy. Without an enabled MS.AAD.2.3v2 policy there is no way to
# know which users are excluded from it, so this control cannot be met.
default PasswordSignInRiskRequirementMet := false
PasswordSignInRiskRequirementMet := true if {
    Count(PasswordlessScopePolicies) > 0
    Count(PasswordSignInRiskNames) > 0
}

PasswordSignInRiskRequirementMet := true if {
    PasswordlessCoversAllUsers
}

# Pass if all users are covered by the MS.AAD.2.3v2 policy with no exclusions,
# otherwise pass if at least 1 policy meets all conditions & all users excluded
# from the MS.AAD.2.3v2 policy are targeted. Fails if no enabled MS.AAD.2.3v2
# policy exists. Requires correct licence.
tests contains {
    "PolicyId": "MS.AAD.2.4v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": PasswordSignInRiskNames,
    "ReportDetails": ReportDetailsWithP2Coverage(PasswordSignInRiskDetails(PasswordSignInRiskNames, UncoveredPasswordIds)),
    "RequirementMet": Status
} if {
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        PasswordSignInRiskRequirementMet == true,
        Count(UncoveredPasswordIds) == 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.2.5v1
#--

# Users and groups exempted from MS.AAD.2.1v2 in the config file.
# They are not covered by the phishing-resistant policy, so they must be
# targeted by a risk remediation policy that requires MFA. Guest and external user types are
# not included because "Require risk remediation" is not supported for them; see MS.AAD.2.6v1.
PrimaryExemptUsers := ConvertToSet(object.get(
    input, ["scuba_config", "Aad", "MS.AAD.2.1v2", "CapExclusions", "Users"], []))

PrimaryExemptGroups := ConvertToSet(object.get(
    input, ["scuba_config", "Aad", "MS.AAD.2.1v2", "CapExclusions", "Groups"], []))

# Principals that are also exempted from MS.AAD.2.5v1 in the config file are an approved gap:
# they are intentionally excluded from both the phishing-resistant and the MFA policy (for
# example emergency access accounts), so no MFA coverage is required for them.
SecondaryExemptUsers := ConvertToSet(object.get(
    input, ["scuba_config", "Aad", "MS.AAD.2.5v1", "CapExclusions", "Users"], []))

SecondaryExemptGroups := ConvertToSet(object.get(
    input, ["scuba_config", "Aad", "MS.AAD.2.5v1", "CapExclusions", "Groups"], []))

# The principals exempted from MS.AAD.2.1v2 that must be targeted by an MFA policy
CoverageRequiredUsers := PrimaryExemptUsers - SecondaryExemptUsers

CoverageRequiredGroups := PrimaryExemptGroups - SecondaryExemptGroups

default RequiresMFACoverage := false

RequiresMFACoverage if {
    count(CoverageRequiredUsers) + count(CoverageRequiredGroups) > 0
}

# The policy must target at least one user or group. Whether the targeted users and groups cover the
# principals that require MFA is checked across all of the policies that meet this control.
# The external guest user types can only be excluded when "All users" is included. A policy that
# includes only specific users and groups does not target them, so no exclusion is needed.
ExternalGuestsExcludedWhenAllUsersIncluded(policy) if {
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == false
}

ExternalGuestsExcludedWhenAllUsersIncluded(policy) if {
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
    ExcludesExternalGuestUsers(policy)
}

# If policy matches basic conditions, special conditions,
# & all exclusions are intentional, save the policy name
RemediateUserRiskMFABaseCheck(policy) if {
    ### Common checks for conditional access policies
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    # Must target at least one user or group. Whether the targeted users and groups cover the
    # principals that require MFA is checked across all of the policies that meet this control.
    HasIncludedUsersOrGroups(policy) == true
    ExternalGuestsExcludedWhenAllUsersIncluded(policy)
    TargetsHighAndMediumUserRisk(policy)
    "riskRemediation" in policy.GrantControls.BuiltInControls
    # riskRemediation must be paired with an MFA authentication strength using AND
    policy.GrantControls.AuthenticationStrength != null
    IsGeneralMFA(policy) == true
    policy.GrantControls.Operator == "AND"
    NoSignInRiskLevels(policy)
    policy.SessionControls.SignInFrequency.IsEnabled == true
    policy.SessionControls.SignInFrequency.FrequencyInterval == "everyTime"
    ###
}

# Only match policies with user and group exclusions per the confile file.
# The external guest user types must be excluded when All users is included, and need no config exemption.
RemediateUserRiskMFAEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.2.5v1")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.2.5v1")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.2.5v1")},
        {"label": "guest exclusions", "ok": OtherGuestExclusionsFullyExempt(policy, "MS.AAD.2.5v1")},
    ]
    result := CapEval(RemediateUserRiskMFABaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
RemediateUserRiskMFAPolicies contains CAPolicy if {
    some CAPolicy in input.conditional_access_policies
    eval := RemediateUserRiskMFAEval(CAPolicy)
    eval.status == "pass"
}

RemediateUserRiskMFA contains CAPolicy.DisplayName if {
    some CAPolicy in RemediateUserRiskMFAPolicies
}

# Users and groups targeted by, and excluded from, the policies that meet this control
MFAIncludedIds contains Id if {
    some CAPolicy in RemediateUserRiskMFAPolicies
    some Id in CAPolicy.Conditions.Users.IncludeUsers
}

MFAIncludedIds contains Id if {
    some CAPolicy in RemediateUserRiskMFAPolicies
    some Id in CAPolicy.Conditions.Users.IncludeGroups
}

MFAExcludedIds contains Id if {
    some CAPolicy in RemediateUserRiskMFAPolicies
    some Id in CAPolicy.Conditions.Users.ExcludeUsers
}

MFAExcludedIds contains Id if {
    some CAPolicy in RemediateUserRiskMFAPolicies
    some Id in CAPolicy.Conditions.Users.ExcludeGroups
}

MFAGroupIds contains Id if {
    some CAPolicy in RemediateUserRiskMFAPolicies
    some Id in CAPolicy.Conditions.Users.IncludeGroups
}

MFAGroupIds contains Id if {
    some CAPolicy in RemediateUserRiskMFAPolicies
    some Id in CAPolicy.Conditions.Users.ExcludeGroups
}

default MFATargetsAll := false
MFATargetsAll := true if {
    some CAPolicy in RemediateUserRiskMFAPolicies
    ContainsValue(CAPolicy.Conditions.Users.IncludeUsers, "All") == true
}

# The principals exempted from MS.AAD.2.1v2 must be targeted by these policies, either by
# object ID or as members of a targeted group
MFACoverageScope := {
    "required": CoverageRequiredUsers | CoverageRequiredGroups,
    "requiredGroups": CoverageRequiredGroups,
    "included": MFAIncludedIds,
    "excluded": MFAExcludedIds,
    "targetsAll": MFATargetsAll,
    "policyGroups": MFAGroupIds,
}

UncoveredMFAIds := UncoveredEntries(MFACoverageScope)

# Notes appended to the report when the exempted principals are matched by group membership
MFACoverageNotes := array.concat(
    UnresolvedGroupNotes(MFACoverageScope),
    MembershipCoverageNotes(MFACoverageScope, "exempted from MS.AAD.2.1v2"),
)

default MFAUncoveredDetails := ""

MFAUncoveredDetails := concat(": ", [
    "The following user(s) or group(s) are exempted from MS.AAD.2.1v2 but not targeted by a policy that meets this requirement",
    concat(", ", UncoveredMFAIds)
]) if {
    Count(Aad2P2Licenses) > 0
    Count(RemediateUserRiskMFA) > 0
    count(UncoveredMFAIds) > 0
}

# Check if any conditional access policies meet the conditions but have missing exclusions
RemediateUserRiskMFANeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := RemediateUserRiskMFAEval(CAPolicy)
    eval.status == "near_miss"
}

# First test is for the N/A case: no principal exempted from MS.AAD.2.1v2 requires MFA coverage
tests contains {
    "PolicyId": PolicyId,
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": [],
    "ReportDetails": CheckedSkippedDetails(PolicyId, Reason),
    "RequirementMet": true
} if {
    PolicyId := "MS.AAD.2.5v1"
    # regal ignore:line-length
    Reason := "This policy is only applicable if users or groups are exempted from MS.AAD.2.1v2 in the configuration file without also being exempted from MS.AAD.2.5v1. See %v for more info"
    RequiresMFACoverage == false
}

# Pass if at least 1 policy meets all conditions & has correct licence.
tests contains {
    "PolicyId": "MS.AAD.2.5v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": RemediateUserRiskMFA,
    "ReportDetails": ReportDetails,
    "NearMisses": RemediateUserRiskMFANeedsConfigUpdate,
    "RequirementMet": Status
} if {
    RequiresMFACoverage == true
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        RemediateUserRiskMFA,
        RemediateUserRiskMFANeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportDetailsArrayLicenseWarning(RemediateUserRiskMFA, DescriptionString),
            NearMissReportDetails,
            MFAUncoveredDetails,
            concat(". ", MFACoverageNotes),
            P2LicenseCoverageNote,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(RemediateUserRiskMFA) > 0,
        Count(UncoveredMFAIds) == 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.2.6v1
#--

# "Require risk remediation" is not supported for external users, so they are blocked
# instead when detected as high or medium user risk. Local guest users (internalGuest) can remediate and
# are covered by MS.AAD.2.1v2 and MS.AAD.2.5v1, so they are not required here.

# The policy targets all users, which includes every external guest user type
TargetsAllGuestsAndExternalUsers(policy) if {
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
}

# The policy includes every external guest user type from all external Microsoft Entra organizations
TargetsAllGuestsAndExternalUsers(policy) if {
    Guests := object.get(policy.Conditions.Users, "IncludeGuestsOrExternalUsers", null)
    Guests != null
    IncludedTypes := ConvertToSet(split(Guests.GuestOrExternalUserTypes, ","))
    count(ExternalGuestUserTypes - IncludedTypes) == 0
    # "enumerated" targets only specific organizations, leaving guests from other organizations uncovered
    lower(Guests.ExternalTenants.MembershipKind) == "all"
}

# If policy matches basic conditions, special conditions,
# & all exclusions are intentional, save the policy name
BlockGuestUserRiskBaseCheck(policy) if {
    ### Common checks for conditional access policies
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    TargetsAllGuestsAndExternalUsers(policy)
    TargetsHighAndMediumUserRisk(policy)
    "block" in policy.GrantControls.BuiltInControls
    NoSignInRiskLevels(policy)
    ###
}

# Only match policies with user and group exclusions per the confile file
BlockGuestUserRiskEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.2.6v1")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.2.6v1")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.2.6v1")},
        {"label": "guest exclusions", "ok": GuestUserExclusionsFullyExempt(policy, "MS.AAD.2.6v1")},
    ]
    result := CapEval(BlockGuestUserRiskBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
BlockGuestUserRisk contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := BlockGuestUserRiskEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
BlockGuestUserRiskNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := BlockGuestUserRiskEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions & has correct licence.
tests contains {
    "PolicyId": "MS.AAD.2.6v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": BlockGuestUserRisk,
    "ReportDetails": ReportDetails,
    "NearMisses": BlockGuestUserRiskNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        BlockGuestUserRisk,
        BlockGuestUserRiskNeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportDetailsArrayLicenseWarning(BlockGuestUserRisk, DescriptionString),
            NearMissReportDetails,
            P2LicenseCoverageNote,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(BlockGuestUserRisk) > 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

############
# MS.AAD.3 #
############

#
# MS.AAD.3.1v1
#--

# If policy matches basic conditions, special conditions,
# all exclusions are intentional, & none but acceptable MFA
# are allowed, save the policy name
PhishingResistantMFAPoliciesBaseCheck(policy) if {
    ### Common checks for conditional access policies
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    IsPhishingResistantMFA(policy) == true
    ###
}

# Only match policies with user and group exclusions per the confile file
PhishingResistantMFAPoliciesEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.3.1v1")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.3.1v1")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.3.1v1")},
        {"label": "guest exclusions", "ok": GuestUserExclusionsFullyExempt(policy, "MS.AAD.3.1v1")},
    ]
    result := CapEval(PhishingResistantMFAPoliciesBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
PhishingResistantMFAPolicies contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := PhishingResistantMFAPoliciesEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
PhishingResistantMFAPoliciesNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := PhishingResistantMFAPoliciesEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions
tests contains {
    "PolicyId": "MS.AAD.3.1v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": PhishingResistantMFAPolicies,
    "ReportDetails": ReportDetails,
    "NearMisses": PhishingResistantMFAPoliciesNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        PhishingResistantMFAPolicies,
        PhishingResistantMFAPoliciesNeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportFullDetailsArray(PhishingResistantMFAPolicies, DescriptionString),
            NearMissReportDetails,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Status := Count(PhishingResistantMFAPolicies) > 0
}
#--

#
# MS.AAD.3.2v2
#--

# If policy matches basic conditions, special conditions,
# & all exclusions are intentional, save the policy name
NonSpecificMFAPoliciesBaseCheck(policy) if {
    ### Common checks for conditional access policies
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    IsGeneralMFA(policy) == true
    ###
}

# Only match policies with user and group exclusions per the confile file
NonSpecificMFAPoliciesEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.3.2v2")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.3.2v2")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.3.2v2")},
        {"label": "guest exclusions", "ok": GuestUserExclusionsFullyExempt(policy, "MS.AAD.3.2v2")},
    ]
    result := CapEval(NonSpecificMFAPoliciesBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
NonSpecificMFAPolicies contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := NonSpecificMFAPoliciesEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
NonSpecificMFAPoliciesNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := NonSpecificMFAPoliciesEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions
tests contains {
    "PolicyId": "MS.AAD.3.2v2",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": NonSpecificMFAPolicies,
    "ReportDetails": ReportDetails,
    "NearMisses": NonSpecificMFAPoliciesNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        NonSpecificMFAPolicies,
        NonSpecificMFAPoliciesNeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportFullDetailsArray(NonSpecificMFAPolicies, DescriptionString),
            NearMissReportDetails,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Status := Count(NonSpecificMFAPolicies) > 0
}
#--

#
# MS.AAD.3.3v2
#--

# Returns the MS Authenticator configuration settings
MSAuth := auth_setting if {
    some auth_method in input.authentication_method
    some auth_setting in auth_method.authentication_method_feature_settings

    auth_setting.Id == "MicrosoftAuthenticator"
}

# Returns true if MS Authenticator is enabled, false if it is not
default MSAuthEnabled := false
MSAuthEnabled := true if {
    MSAuth.State == "enabled"
}

# Returns true if MS Authenticator is configured per the baseline, false if it is not
default MSAuthProperlyConfigured := false
MSAuthProperlyConfigured := true if {
    MSAuthEnabled == true
    MSAuth.IsSoftwareOathEnabled == false
    # Make sure that MS Auth shows the app name and geographic location
    Settings := MSAuth.FeatureSettings
    Settings.DisplayAppInformationRequiredState.State == "enabled"
    Settings.DisplayLocationInformationRequiredState.State == "enabled"

    # Make sure that the configuration applies to all users
    # if the following settings are not set to "all_users",
    # they will be set to the group id of the selected groups
    Settings.DisplayAppInformationRequiredState.IncludeTarget.Id == "all_users"
    Settings.DisplayLocationInformationRequiredState.IncludeTarget.Id == "all_users"
}

default AAD_3_3_Not_Applicable := false
# Returns true no matter what if phishing-resistant MFA is being enforced
AAD_3_3_Not_Applicable := true if {
    Count(PhishingResistantMFAPolicies) > 0
}

# Returns true if phishing-resistant MFA is not being enforced but MS Auth is disabled
AAD_3_3_Not_Applicable := true if {
    Count(PhishingResistantMFAPolicies) == 0
    MSAuthEnabled == false
}

# First test is for N/A case
tests contains {
    "PolicyId": PolicyId,
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaPolicyAuthenticationMethodPolicy"],
    "ActualValue": [],
    "ReportDetails": CheckedSkippedDetails(PolicyId, Reason),
    "RequirementMet": true
} if {
    PolicyId := "MS.AAD.3.3v2"
    # regal ignore:line-length
    Reason := "This policy is only applicable if MS Authenticator is enabled. See %v for more info"
    AAD_3_3_Not_Applicable == true
}

# If policy is not N/A then we check that the configuration matches the baseline
tests contains {
    "PolicyId": "MS.AAD.3.3v2",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaPolicyAuthenticationMethodPolicy"],
    "ActualValue": MSAuth,
    "ReportDetails": ReportDetailsBoolean(Status),
    "RequirementMet": Status
} if {
    AAD_3_3_Not_Applicable == false
    Status := MSAuthProperlyConfigured == true
}

#
# MS.AAD.3.4v1
#--

# Returns the auth policy migration state object
default AuthenticationPolicyMigrationState := null
AuthenticationPolicyMigrationState := PolicyMigrationState if {
    some Setting in input.authentication_method
    PolicyMigrationState := Setting.authentication_method_policy.PolicyMigrationState
}

# Returns true if the tenant has completed their authpolicy migration
default AuthenticationPolicyMigrationIsComplete := false
AuthenticationPolicyMigrationIsComplete if AuthenticationPolicyMigrationState == "migrationComplete"
AuthenticationPolicyMigrationIsComplete if is_null(AuthenticationPolicyMigrationState)

tests contains {
    "PolicyId": "MS.AAD.3.4v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaPolicyAuthenticationMethodPolicy"],
    "ActualValue": [AuthenticationPolicyMigrationState],
    "ReportDetails": ReportDetailsBoolean(AuthenticationPolicyMigrationIsComplete),
    "RequirementMet": AuthenticationPolicyMigrationIsComplete
}
#--

#
# MS.AAD.3.5v2
#--

# Returns all the config states for the methods Sms, Voice, Email
LowSecurityAuthMethods contains {
    "Id": Configuration.Id,
    "State": Configuration.State
} if {
    some Setting in input.authentication_method
    some Configuration in Setting.authentication_method_feature_settings
    Configuration.Id in ["Sms", "Voice", "Email"]
}

# Returns true only when all the low security auth methods are disabled per the policy
default LowSecurityAuthMethodsDisabled := false
LowSecurityAuthMethodsDisabled := true if {
    every Config in LowSecurityAuthMethods { Config.State == "disabled" }
}

# We check that the configuration matches the baseline
tests contains {
    "PolicyId": "MS.AAD.3.5v2",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaPolicyAuthenticationMethodPolicy"],
    "ActualValue": [LowSecurityAuthMethods],
    "ReportDetails": ReportDetailsString(LowSecurityAuthMethodsDisabled, "Sms, Voice, and Email authentication must be disabled."),
    "RequirementMet": LowSecurityAuthMethodsDisabled
}
#--

#
# MS.AAD.3.6v1
#--

# Hoisted outside of the iteration in PhishingResistantMFAPrivilegedRoles to
# avoid recomputing on every CAPolicy iteration (non-loop-expression).
PrivRolesSet := ConvertToSetWithKey(input.privileged_roles, "RoleTemplateId")

# First check if policy is enabled, then confirm that all
# privliged roles are included in policy & not excluded.
# If policy matches basic conditions, special conditions,
# & all exclusions are intentional, save the policy name
PhishingResistantMFAPrivilegedRolesBaseCheck(policy) if {
    ### Common checks for conditional access policies
    ### We don't check IncludeUsers All because this is a role based policy
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    # Make sure all the necessary roles are included
    Count(PrivRolesSet - ConvertToSet(policy.Conditions.Users.IncludeRoles)) == 0
    IsPhishingResistantMFA(policy) == true
    ###
}

# Only match policies with user and group exclusions per the confile file
PhishingResistantMFAPrivilegedRolesEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.3.6v1")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.3.6v1")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.3.6v1")},
        {"label": "guest exclusions", "ok": GuestUserExclusionsFullyExempt(policy, "MS.AAD.3.6v1")},
    ]
    result := CapEval(PhishingResistantMFAPrivilegedRolesBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
PhishingResistantMFAPrivilegedRoles contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := PhishingResistantMFAPrivilegedRolesEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
PhishingResistantMFAPrivilegedRolesNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := PhishingResistantMFAPrivilegedRolesEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions
tests contains {
    "PolicyId": "MS.AAD.3.6v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": PhishingResistantMFAPrivilegedRoles,
    "ReportDetails": ReportDetails,
    "NearMisses": PhishingResistantMFAPrivilegedRolesNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        PhishingResistantMFAPrivilegedRoles,
        PhishingResistantMFAPrivilegedRolesNeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportFullDetailsArray(PhishingResistantMFAPrivilegedRoles, DescriptionString),
            NearMissReportDetails,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Status := Count(PhishingResistantMFAPrivilegedRoles) > 0
}
#--

#
# MS.AAD.3.7v1
#--

# If policy matches basic conditions, & needed strings
# are in bult in controls, save the policy name
ManagedDeviceAuthBaseCheck(policy) if {
    ### Common checks for conditional access policies
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    "compliantDevice" in policy.GrantControls.BuiltInControls
    "domainJoinedDevice" in policy.GrantControls.BuiltInControls
    Count(policy.GrantControls.BuiltInControls) == 2
    policy.GrantControls.Operator == "OR"

    ### not a policy scoped to a specific user action
    Count(policy.Conditions.Applications.IncludeUserActions) == 0
    ###
}

# Only match policies with user and group exclusions per the confile file
ManagedDeviceAuthEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.3.7v1")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.3.7v1")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.3.7v1")},
        {"label": "guest exclusions", "ok": GuestUserExclusionsFullyExempt(policy, "MS.AAD.3.7v1")},
    ]
    result := CapEval(ManagedDeviceAuthBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
ManagedDeviceAuth contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := ManagedDeviceAuthEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
ManagedDeviceAuthNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := ManagedDeviceAuthEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions
tests contains {
    "PolicyId": "MS.AAD.3.7v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": ManagedDeviceAuth,
    "ReportDetails": ReportDetails,
    "NearMisses": ManagedDeviceAuthNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        ManagedDeviceAuth,
        ManagedDeviceAuthNeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportFullDetailsArray(ManagedDeviceAuth, DescriptionString),
            NearMissReportDetails,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Status := Count(ManagedDeviceAuth) > 0
}
#--

#
# MS.AAD.3.8v1
#--

# Checks to ensure a managed device is required to perform MFA registration
RequireManagedDeviceMFABaseCheck(policy) if {
    ### Common checks for conditional access policies
    ### We don't check IncludeApplications and ExcludeApplications because they are not relevant when you have an IncludeUserActions node
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    ContainsValue(policy.Conditions.Applications.IncludeUserActions, "urn:user:registersecurityinfo") == true

    Conditions := [
        "compliantDevice" in policy.GrantControls.BuiltInControls,
        "domainJoinedDevice" in policy.GrantControls.BuiltInControls,
    ]
    Count(FilterArray(Conditions, true)) > 0
    ###
}

# Only match policies with user and group exclusions per the confile file
RequireManagedDeviceMFAEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.3.8v1")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.3.8v1")},
        {"label": "guest exclusions", "ok": GuestUserExclusionsFullyExempt(policy, "MS.AAD.3.8v1")},
    ]
    result := CapEval(RequireManagedDeviceMFABaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
RequireManagedDeviceMFA contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := RequireManagedDeviceMFAEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
RequireManagedDeviceMFANeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := RequireManagedDeviceMFAEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions
tests contains {
    "PolicyId": "MS.AAD.3.8v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": RequireManagedDeviceMFA,
    "ReportDetails": ReportDetails,
    "NearMisses": RequireManagedDeviceMFANeedsConfigUpdate,
    "RequirementMet": Status
} if {
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        RequireManagedDeviceMFA,
        RequireManagedDeviceMFANeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportFullDetailsArray(RequireManagedDeviceMFA, DescriptionString),
            NearMissReportDetails,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Status := Count(RequireManagedDeviceMFA) > 0
}
#--

#--
# MS.AAD.3.9v1
#--

# Checks to ensure a managed device is required to perform MFA registration
RequireDeviceCodeBlockBaseCheck(policy) if {
    ### Common checks for conditional access policies
    ContainsValue(policy.Conditions.Users.IncludeUsers, "All") == true
    ContainsValue(policy.Conditions.Applications.IncludeApplications, "All") == true
    Count(policy.Conditions.Users.ExcludeRoles) == 0
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    policy.Conditions.AuthenticationFlows.TransferMethods == "deviceCodeFlow"
    "block" in policy.GrantControls.BuiltInControls
    ###
}

# Only match policies with user and group exclusions per the confile file
RequireDeviceCodeBlockEval(policy) := result if {
    checks := [
        {"label": "user exclusions",  "ok": UserExclusionsFullyExempt(policy, "MS.AAD.3.9v1")},
        {"label": "group exclusions", "ok": GroupExclusionsFullyExempt(policy, "MS.AAD.3.9v1")},
        {"label": "app exclusions",   "ok": AppExclusionsFullyExempt(policy, "MS.AAD.3.9v1")},
        {"label": "guest exclusions", "ok": GuestUserExclusionsFullyExempt(policy, "MS.AAD.3.9v1")},
    ]
    result := CapEval(RequireDeviceCodeBlockBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
RequireDeviceCodeBlock contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := RequireDeviceCodeBlockEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
RequireDeviceCodeBlockNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := RequireDeviceCodeBlockEval(CAPolicy)
    eval.status == "near_miss"
}

# Pass if at least 1 policy meets all conditions
tests contains {
    "PolicyId": "MS.AAD.3.9v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": RequireDeviceCodeBlock,
    "ReportDetails": ReportDetails,
    "NearMisses": RequireDeviceCodeBlockNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"
    NearMissReportDetails := CapNearMissDetails(
        RequireDeviceCodeBlock,
        RequireDeviceCodeBlockNeedsConfigUpdate,
    )
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in [
            ReportFullDetailsArray(RequireDeviceCodeBlock, DescriptionString),
            NearMissReportDetails,
            CAPLINK,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ]
        ReportDetail != ""
    ])
    Status := Count(RequireDeviceCodeBlock) > 0
}
#--

############
# MS.AAD.4 #
############

#
# MS.AAD.4.1v1
#--

# At this time we are unable to test for log collection until we integrate Azure Powershell capabilities
tests contains {
    "PolicyId": "MS.AAD.4.1v1",
    "Criticality": "Shall/Not-Implemented",
    "Commandlet": [],
    "ActualValue": [],
    "ReportDetails": NotCheckedDetails("MS.AAD.4.1v1"),
    "RequirementMet": false
}
#--

############
# MS.AAD.5 #
############

#
# MS.AAD.5.1v1
#--

# If allowed to create apps, save the policy id
AuthPoliciesAppBad contains Policy.Id if {
    some Policy in input.authorization_policies
    Policy.DefaultUserRolePermissions.AllowedToCreateApps == true
}

# Get all policy ids
AllAuthPoliciesAllowedCreate contains {
    "DefaultUser_AllowedToCreateApps": Policy.DefaultUserRolePermissions.AllowedToCreateApps,
    "PolicyId": Policy.Id
} if {
    some Policy in input.authorization_policies
}

# If there is a policy that allows user to create apps, fail
tests contains {
    "PolicyId": "MS.AAD.5.1v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaPolicyAuthorizationPolicy"],
    "ActualValue": {"all_allowed_create_values": AllAuthPoliciesAllowedCreate},
    "ReportDetails": ReportFullDetailsArray(
        AuthPoliciesAppBad,
        "authorization policies found that allow non-admin users to register third-party applications"
    ),
    "RequirementMet": Count(AuthPoliciesAppBad) == 0
}
#--

#
# MS.AAD.5.2v1
#--

# Return the Id if non-compliant user consent policies if there are risky delegated permission classifications
# Option 2: Allow user consent for apps from verified publishers, for selected permissions
RiskyDelegatedPermissionClassifications contains Policy.Id if {
    some Policy in input.authorization_policies
    "ManagePermissionGrantsForSelf.microsoft-user-default-low" in Policy.PermissionGrantPolicyIdsAssignedToDefaultUserRole
    # Checks if any delegated permissions have a classification of low and are found in the RiskyAppPermissions.json file
    some x in input.risky_delegated_permission_classifications
    x != null
}

# Return the Id if non-compliant user consent policies
# Option 3: Let Microsoft manage your consent settings (Recommended)
BadDefaultGrantPolicies contains Policy.Id if {
    some Policy in input.authorization_policies
    "ManagePermissionGrantsForSelf.microsoft-user-default-recommended" in Policy.PermissionGrantPolicyIdsAssignedToDefaultUserRole
}

# Return all policy Ids
AllDefaultGrantPolicies contains {
    "DefaultUser_DefaultGrantPolicy": Policy.PermissionGrantPolicyIdsAssignedToDefaultUserRole,
    "PolicyId": Policy.Id
} if {
    some Policy in input.authorization_policies
}

default BadPolicies := []
BadPolicies := BadDefaultGrantPolicies if {
    count([x | some x in BadDefaultGrantPolicies; x != null]) > 0
} else := RiskyDelegatedPermissionClassifications if {
    count([x | some x in RiskyDelegatedPermissionClassifications; x != null]) > 0
}

default DescriptionStr := "authorization policies found that allow non-admin users to consent to third-party applications"
DescriptionStr := "authorization policies found that allow Microsoft to manage consent settings" if {
    count([x | some x in BadDefaultGrantPolicies; x != null]) > 0
} else := concat(" ", [
    "authorization policies found that allow non-admin users to consent to",
    "third-party applications with risky delegated permission classifications"
 ]) if {
    count([x | some x in RiskyDelegatedPermissionClassifications; x != null]) > 0
}

# If there is a policy that allows user to consent to risky third party apps, fail
tests contains {
    "PolicyId": "MS.AAD.5.2v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaPolicyAuthorizationPolicy"],
    "ActualValue": {"all_grant_policy_values": AllDefaultGrantPolicies},
    "ReportDetails": ReportFullDetailsArray(BadPolicies, DescriptionStr),
    "RequirementMet": Status
} if {
    Status := Count(BadPolicies) == 0
}

#
# MS.AAD.5.3v1
#--

# For specific setting, save the value & group.
AllAdminConsentSettings contains {
    "SettingsGroup": SettingGroup.DisplayName,
    "Name": Setting.Name,
    "Value": Setting.Value
} if {
    some SettingGroup in input.directory_settings
    some Setting in SettingGroup.Values
    Setting.Name == "EnableAdminConsentRequests"
}

# Save all settings that have a value of false
GoodAdminConsentSettings contains {
    "SettingsGroup": Setting.SettingsGroup,
    "Name": Setting.Name,
    "Value": Setting.Value
} if {
    some Setting in AllAdminConsentSettings
    lower(Setting.Value) == "true"
}

# Save all settings that have a value of true
BadAdminConsentSettings contains {
    "SettingsGroup": Setting.SettingsGroup,
    "Name": Setting.Name,
    "Value": Setting.Value
} if {
    some Setting in AllAdminConsentSettings
    lower(Setting.Value) == "false"
}

# If there is a policy that is not enabled, fail
tests contains {
    "PolicyId": "MS.AAD.5.3v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaDirectorySetting"],
    "ActualValue": {"all_admin_consent_policies": AllAdminConsentSettings},
    "ReportDetails": ReportDetailsBoolean(Status),
    "RequirementMet": Status
} if {
    Conditions := [
        Count(BadAdminConsentSettings) == 0,
        Count(GoodAdminConsentSettings) > 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.5.5v1 - Block Password Addition
#--
#
# Background:
#   The default app management policy contains two parallel restriction sets:
#     - ApplicationRestrictions.PasswordCredentials       (App registrations)
#     - ServicePrincipalRestrictions.PasswordCredentials  (Service principals / Enterprise apps)
#   Each set has a "passwordAddition" entry. To pass, BOTH must be:
#     1. State == "enabled"
#     2. RestrictForAppsCreatedAfterDateTime == "/Date(-62135596800000)/"
#        (.NET DateTime.MinValue, meaning "applies to ALL apps - no date restriction")
#
#   Custom app management policies in input.app_management_policies can disable
#   the restriction for specific apps via Restrictions.PasswordCredentials. Those
#   apps are exempt from the global block and must be reported.
#
#   ALL_APPS_DATES holds both representations of .NET DateTime.MinValue
#   that have been observed in provider output:
#     - "/Date(-62135596800000)/" (legacy .NET serialization)
#     - "0001-01-01T00:00:00Z"   (ISO 8601)
#--

ALL_APPS_DATES := {"/Date(-62135596800000)/", "0001-01-01T00:00:00Z"}

# True when the given date string represents "all apps" (no date restriction).
IsAllAppsDate(DateStr) if DateStr in ALL_APPS_DATES

# Convert a RestrictForAppsCreatedAfterDateTime string to YYYY-MM-DD.
# Handles both "/Date(<ms>)/" and ISO 8601 ("YYYY-MM-DDThh:mm:ssZ") formats.
FormatRestrictionDate(DateStr) := substring(DateStr, 0, 10) if {
    not startswith(DateStr, "/Date(")
}

FormatRestrictionDate(DateStr) := substring(time.format(to_number(MsStr) * 1000000), 0, 10) if {
    startswith(DateStr, "/Date(")
    MsStr := trim_prefix(trim_suffix(DateStr, ")/"), "/Date(")
}

# Collect every passwordAddition restriction from both Application and Service Principal scopes.
# Treating them uniformly removes Apps/SPs duplication in the issue rules below.
PasswordAdditionRestrictions contains Restriction if {
    Policy := input.default_app_management_policy[0]
    some Restriction in Policy.ApplicationRestrictions.PasswordCredentials
    Restriction.RestrictionType == "passwordAddition"
}

PasswordAdditionRestrictions contains Restriction if {
    Policy := input.default_app_management_policy[0]
    some Restriction in Policy.ServicePrincipalRestrictions.PasswordCredentials
    Restriction.RestrictionType == "passwordAddition"
}

# True only when EVERY passwordAddition restriction (Apps + SPs) is fully blocking.
# Used by MS.AAD.5.6v1 to mark itself N/A (lifetime is moot if addition is blocked).
default PasswordAdditionFullyBlocked := false
PasswordAdditionFullyBlocked := true if {
    Count(PasswordAdditionIssues) == 0
    Count(PasswordAdditionRestrictions) > 0
    every Restriction in PasswordAdditionRestrictions {
        Restriction.State == "enabled"
        IsAllAppsDate(Restriction.RestrictForAppsCreatedAfterDateTime)
    }
}

# True when the specified scope contains a passwordAddition restriction, not an empty array.
PasswordAdditionInScope(ScopeName) if {
    Policy := input.default_app_management_policy[0]
    some Restriction in Policy[ScopeName].PasswordCredentials
    Restriction.RestrictionType == "passwordAddition"
}

# Issue: either scope (Application or Service Principal) has no passwordAddition restriction.
PasswordAdditionIssues contains "Application policy \"Block password addition\" is not enabled" if {
    some ScopeName in ["ApplicationRestrictions", "ServicePrincipalRestrictions"]
    not PasswordAdditionInScope(ScopeName)
}

# Issue: a passwordAddition restriction is not enabled at all.
PasswordAdditionIssues contains "Application policy \"Block password addition\" is not enabled" if {
    some Restriction in PasswordAdditionRestrictions
    Restriction.State != "enabled"
}

# Issue: a passwordAddition restriction is enabled, but only applies to apps
# created after a specific date - existing apps are exempt.
PasswordAdditionIssues contains Issue if {
    some Restriction in PasswordAdditionRestrictions
    Restriction.State == "enabled"
    not IsAllAppsDate(Restriction.RestrictForAppsCreatedAfterDateTime)
    DateOnly := FormatRestrictionDate(Restriction.RestrictForAppsCreatedAfterDateTime)
    Issue := $"Only applies to apps created after {DateOnly}"
}

# Issue: a custom app management policy disables passwordAddition for specific apps,
# exempting them from the global restriction.
PasswordAdditionIssues contains Issue if {
    some Policy in input.app_management_policies
    Policy.IsEnabled == true
    some Restriction in Policy.Restrictions.PasswordCredentials
    Restriction.RestrictionType == "passwordAddition"
    Restriction.State != "enabled"
    count(Restriction.AppliesTo) > 0
    AppNames := concat(", ", [App.DisplayName | some App in Restriction.AppliesTo])
    Issue := $"Exempted apps: {AppNames}"
}

# Pass when no issues were collected.
tests contains {
    "PolicyId": "MS.AAD.5.5v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaPolicyDefaultAppManagementPolicy"],
    "ActualValue": PasswordAdditionIssues,
    "ReportDetails": ReportDetailsString(
        Status,
        ReportFullDetailsArray(PasswordAdditionIssues, DescriptionString)
    ),
    "RequirementMet": Status
} if {
    DescriptionString := "Password addition restriction(s) not meeting requirements"
    Status := Count(PasswordAdditionIssues) == 0
}
#--

#
# MS.AAD.5.6v1 - Restrict Password Lifetime
#--
#
# Background:
#   Same data shape as 5.5, but the relevant restriction is "passwordLifetime".
#   Each restriction also has a MaxLifetime field in ISO 8601 duration format
#   (e.g. "P181D" = 181 days). To pass, every passwordLifetime restriction must:
#     1. State == "enabled"
#     2. RestrictForAppsCreatedAfterDateTime == ALL_APPS_DATE
#     3. MaxLifetime <= 181 days (181 enforces "180 or less" due to MS's
#        "less than" evaluation in the portal)
#
#   This policy is N/A when 5.5 passes - if password addition is fully blocked,
#   lifetime is moot.
#--

PASSWORD_MAX_DAYS := 181

# Collect every passwordLifetime restriction from both scopes.
PasswordLifetimeRestrictions contains Restriction if {
    Policy := input.default_app_management_policy[0]
    some Restriction in Policy.ApplicationRestrictions.PasswordCredentials
    Restriction.RestrictionType == "passwordLifetime"
}

PasswordLifetimeRestrictions contains Restriction if {
    Policy := input.default_app_management_policy[0]
    some Restriction in Policy.ServicePrincipalRestrictions.PasswordCredentials
    Restriction.RestrictionType == "passwordLifetime"
}

# Issue: a passwordLifetime restriction is not enabled.
PasswordLifetimeIssues contains "Application policy \"Restrict max password lifetime\" is not enabled" if {
    some Restriction in PasswordLifetimeRestrictions
    Restriction.State != "enabled"
}

# Issue: enabled but only applies to apps created after a specific date.
PasswordLifetimeIssues contains Issue if {
    some Restriction in PasswordLifetimeRestrictions
    Restriction.State == "enabled"
    not IsAllAppsDate(Restriction.RestrictForAppsCreatedAfterDateTime)
    DateOnly := FormatRestrictionDate(Restriction.RestrictForAppsCreatedAfterDateTime)
    Issue := $"Password lifetime: only applies to apps created after {DateOnly}"
}

# Issue: passwordLifetime restriction is missing entirely from one or both scopes.
# When the portal toggle is OFF, the entry is omitted rather than present-but-disabled.
PasswordLifetimeIssues contains "Application policy \"Restrict max password lifetime\" is not enabled" if {
    Policy := input.default_app_management_policy[0]
    not PasswordLifetimeInScope(Policy.ApplicationRestrictions.PasswordCredentials)
}

PasswordLifetimeIssues contains "Application policy \"Restrict max password lifetime\" is not enabled" if {
    Policy := input.default_app_management_policy[0]
    not PasswordLifetimeInScope(Policy.ServicePrincipalRestrictions.PasswordCredentials)
}

PasswordLifetimeInScope(Restrictions) if {
    some R in Restrictions
    R.RestrictionType == "passwordLifetime"
}

# Issue: enabled but MaxLifetime exceeds the threshold.
# MaxLifetime is "PnD" (ISO 8601 duration); strip 'P' prefix and 'D' suffix to get days.
PasswordLifetimeIssues contains Issue if {
    some Restriction in PasswordLifetimeRestrictions
    Restriction.State == "enabled"
    Days := to_number(trim_prefix(trim_suffix(Restriction.MaxLifetime, "D"), "P"))
    Days > PASSWORD_MAX_DAYS
    Issue := $"Password lifetime too long: {Days} days, must be {PASSWORD_MAX_DAYS} or less"
}

# Issue: a custom app management policy disables passwordLifetime for specific apps.
PasswordLifetimeIssues contains Issue if {
    some Policy in input.app_management_policies
    Policy.IsEnabled == true
    some Restriction in Policy.Restrictions.PasswordCredentials
    Restriction.RestrictionType == "passwordLifetime"
    Restriction.State != "enabled"
    count(Restriction.AppliesTo) > 0
    AppNames := concat(", ", [App.DisplayName | some App in Restriction.AppliesTo])
    Issue := $"Password lifetime: exempted apps: {AppNames}"
}

# N/A path: password addition is fully blocked (5.5 passes), so lifetime doesn't matter.
tests contains {
    "PolicyId": "MS.AAD.5.6v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaPolicyDefaultAppManagementPolicy"],
    "ActualValue": PasswordLifetimeRestrictions,
    "ReportDetails": "Requirement met",
    "RequirementMet": true
} if {
    PasswordAdditionFullyBlocked == true
}

# Standard path: pass when no issues collected.
tests contains {
    "PolicyId": "MS.AAD.5.6v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaPolicyDefaultAppManagementPolicy"],
    "ActualValue": PasswordLifetimeIssues,
    "ReportDetails": ReportFullDetailsArray(PasswordLifetimeIssues, DescriptionString),
    "RequirementMet": Status
} if {
    PasswordAdditionFullyBlocked == false
    DescriptionString := "password lifetime restriction(s) not meeting requirements"
    Status := Count(PasswordLifetimeIssues) == 0
}
#--

#
# MS.AAD.5.7v1 - Restrict Certificate Lifetime
#--
#
# Background:
#   Same shape as 5.6, but operates on KeyCredentials instead of PasswordCredentials,
#   with RestrictionType "asymmetricKeyLifetime". Threshold is 366 days
#   (enforces "365 or less" due to MS's "less than" evaluation).
#--

CERTIFICATE_MAX_DAYS := 366

# Collect every asymmetricKeyLifetime restriction from both scopes.
CertificateLifetimeRestrictions contains Restriction if {
    Policy := input.default_app_management_policy[0]
    some Restriction in Policy.ApplicationRestrictions.KeyCredentials
    Restriction.RestrictionType == "asymmetricKeyLifetime"
}

CertificateLifetimeRestrictions contains Restriction if {
    Policy := input.default_app_management_policy[0]
    some Restriction in Policy.ServicePrincipalRestrictions.KeyCredentials
    Restriction.RestrictionType == "asymmetricKeyLifetime"
}

# Issue: an asymmetricKeyLifetime restriction is not enabled.
CertificateLifetimeIssues contains "Application policy \"Restrict max certificate lifetime\" is not enabled" if {
    some Restriction in CertificateLifetimeRestrictions
    Restriction.State != "enabled"
}

# Issue: enabled but only applies to apps created after a specific date.
CertificateLifetimeIssues contains Issue if {
    some Restriction in CertificateLifetimeRestrictions
    Restriction.State == "enabled"
    not IsAllAppsDate(Restriction.RestrictForAppsCreatedAfterDateTime)
    DateOnly := FormatRestrictionDate(Restriction.RestrictForAppsCreatedAfterDateTime)
    Issue := $"Certificate lifetime: only applies to apps created after {DateOnly}"
}

# Issue: asymmetricKeyLifetime restriction is missing entirely from one or both scopes.
CertificateLifetimeIssues contains "Application policy \"Restrict max certificate lifetime\" is not enabled" if {
    Policy := input.default_app_management_policy[0]
    not CertificateLifetimeInScope(Policy.ApplicationRestrictions.KeyCredentials)
}

CertificateLifetimeIssues contains "Application policy \"Restrict max certificate lifetime\" is not enabled" if {
    Policy := input.default_app_management_policy[0]
    not CertificateLifetimeInScope(Policy.ServicePrincipalRestrictions.KeyCredentials)
}

CertificateLifetimeInScope(Restrictions) if {
    some R in Restrictions
    R.RestrictionType == "asymmetricKeyLifetime"
}

# Issue: enabled but MaxLifetime exceeds the threshold.
CertificateLifetimeIssues contains Issue if {
    some Restriction in CertificateLifetimeRestrictions
    Restriction.State == "enabled"
    Days := to_number(trim_prefix(trim_suffix(Restriction.MaxLifetime, "D"), "P"))
    Days > CERTIFICATE_MAX_DAYS
    Issue := $"Certificate lifetime too long: {Days} days, must be {CERTIFICATE_MAX_DAYS} or less"
}

# Issue: a custom app management policy disables asymmetricKeyLifetime for specific apps.
CertificateLifetimeIssues contains Issue if {
    some Policy in input.app_management_policies
    Policy.IsEnabled == true
    some Restriction in Policy.Restrictions.KeyCredentials
    Restriction.RestrictionType == "asymmetricKeyLifetime"
    Restriction.State != "enabled"
    count(Restriction.AppliesTo) > 0
    AppNames := concat(", ", [App.DisplayName | some App in Restriction.AppliesTo])
    Issue := $"Exempted apps: {AppNames}"
}

# Pass when no issues collected.
tests contains {
    "PolicyId": "MS.AAD.5.7v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaPolicyDefaultAppManagementPolicy"],
    "ActualValue": CertificateLifetimeIssues,
    "ReportDetails": ReportDetailsString(
        Status,
        ReportFullDetailsArray(CertificateLifetimeIssues, DescriptionString)
    ),
    "RequirementMet": Status
} if {
    DescriptionString := "certificate lifetime restriction(s) not meeting requirements"
    Status := Count(CertificateLifetimeIssues) == 0
}
#--

############
# MS.AAD.6 #
############

#
# MS.AAD.6.1v1
#--

RootDomains contains Domain if {
    some Domain in input.domain_settings
    Domain.IsRoot == true
    Domain.IsVerified == true
    Domain.AuthenticationType == "Managed"
}

# Longest matching root domain Id length for a domain (used to pick the most specific root).
MaxMatchingRootIdLength(Domain) := max({count(R.Id) | some R in RootDomains; endswith(Domain.Id, R.Id)})

RootDomainFor(Domain) := Root.Id if {
    MaxLength := MaxMatchingRootIdLength(Domain)
    some Root in RootDomains
    endswith(Domain.Id, Root.Id)

    # When multiple root domains match (e.g., "sub.example.com" and "example.com" both match
    # "sub.sub.example.com"), select the most specific one (longest Id).
    # Otherwise, an eval_conflict_error error will occur due to multiple matching root domains.
    count(Root.Id) == MaxLength
}

# For tenants created before Oct 2021, passwordValidityPeriodInDays is set to INT_MAX (2147483647), indicating passwords never expire.
# For tenants created after Oct 2021, passwordValidityPeriodInDays is set to null by default, which also indicates passwords never expire.
PasswordNeverExpires(Domain) if Domain.PasswordValidityPeriodInDays == INT_MAX
PasswordNeverExpires(Domain) if is_null(Domain.PasswordValidityPeriodInDays)

IsValid(Domain) := true if {
    Domain.IsRoot == true
    PasswordNeverExpires(Domain)
} else := true if {
    Domain.IsRoot == false
    RootDomainFor(Domain) != null
    some Root in RootDomains
    Root.Id == RootDomainFor(Domain)
    PasswordNeverExpires(Root)
} else := false

ValidDomains contains Domain.Id if {
    some Domain in input.domain_settings
    Domain.IsVerified == true
    Domain.AuthenticationType == "Managed"
    IsValid(Domain)
}

InvalidDomains contains Domain.Id if {
    some Domain in input.domain_settings
    Domain.IsVerified == true
    Domain.AuthenticationType == "Managed"
    not IsValid(Domain)
}

FederatedDomains contains Domain.Id if {
    some Domain in input.domain_settings
    Domain.IsVerified == true
    Domain.AuthenticationType == "Federated"
}

tests contains {
    "PolicyId": "MS.AAD.6.1v1",
    "Criticality": "Shall",
    "Commandlet": [ "Get-MgBetaDomain" ],
    "ActualValue": {
        "ValidDomains": ValidDomains,
        "InvalidDomains": InvalidDomains,
        "FederatedDomains": FederatedDomains
    },
    "ReportDetails": DomainReportDetails(Status, Metadata),
    "RequirementMet": Status
} if {
    Conditions := [
        Count(ValidDomains) > 0,
        Count(InvalidDomains) == 0
    ]
    Status := Count(FilterArray(Conditions, true)) == 2
    Metadata := {
        "InvalidDomains": InvalidDomains,
        "FederatedDomains": FederatedDomains
    }
}
#--


############
# MS.AAD.7 #
############

#
# MS.AAD.7.1v1
#--

# Save all users that have the Global Admin role
GlobalAdmins contains User.DisplayName if {
    some User in input.privileged_users
    "Global Administrator" in User.roles
}

# Set conditions under which this policy will pass
default IsGlobalAdminCountGood := false
IsGlobalAdminCountGood := true if {
    Count(GlobalAdmins) <= 8
    Count(GlobalAdmins) >= 2
}

# Pass if there are at least 2, but no more than 8
# users with Global Admin role.
tests contains {
    "PolicyId": "MS.AAD.7.1v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaSubscribedSku", "Get-PrivilegedUser"],
    "ActualValue": GlobalAdmins,
    "ReportDetails": ReportFullDetailsArray(GlobalAdmins, "global admin(s) found"),
    "RequirementMet": IsGlobalAdminCountGood
}
#--

# MS.AAD.7.2v1
#--

# Save all users that don't have Global Admin role
NotGlobalAdmins contains User.DisplayName if {
    some User in input.privileged_users
    not "Global Administrator" in User.roles
}
# Default case is where all privileged users are Global Admins, and avoids a divide-by-zero error
default GetScoreDescription := "All privileged users are Global Admin"
GetScoreDescription := concat("", [
    "Least Privilege Score = ", Score, " (should be 1 or less)",
    sprintf("\nCalculated by %d global admins / %d privileged users without global admin role",
        [Count(GlobalAdmins), Count(NotGlobalAdmins)])
]) if {
    Count(NotGlobalAdmins) > 0
    RawRatio := sprintf("%v", [Count(GlobalAdmins)/Count(NotGlobalAdmins)])
    CutOff := min([4, Count(RawRatio)])
    Score := substring(RawRatio, 0, CutOff)
}

# calculate least privilege score as ratio of priv users with global admin role to priv users without global admin role
LeastPrivilegeScore := "Policy MS.AAD.7.1 failed so score not computed" if {
    IsGlobalAdminCountGood == false
} else := GetScoreDescription

# Pass if 7.1 passed and Global Admin count <= non-Global Admin privileged user count; otherwise fail.
tests contains {
    "PolicyId": "MS.AAD.7.2v1",
    "Criticality" : "Shall",
    "Commandlet" : ["Get-MgBetaSubscribedSku", "Get-PrivilegedUser"],
    "ActualValue" : GlobalAdmins,
    "ReportDetails" : concat(": ", [ReportDetailsBoolean(Status), LeastPrivilegeScore]),
    "RequirementMet" : Status
} if {
    Conditions := [
        IsGlobalAdminCountGood,
        Count(GlobalAdmins) <= Count(NotGlobalAdmins)
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.7.3v1
#--

# Save privileged users that do not have cloud
# only accounts
FederatedAdmins contains User.DisplayName if {
    some User in input.privileged_users
    not is_null(User.OnPremisesImmutableId)
}

# Pass if all privileged users have cloud only accounts
tests contains {
    "PolicyId": "MS.AAD.7.3v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaSubscribedSku", "Get-PrivilegedUser"],
    "ActualValue": AdminNames,
    "ReportDetails": ReportFullDetailsArray(FederatedAdmins, DescriptionString),
    "RequirementMet": Status
} if {
    DescriptionString := "admin(s) that are not cloud-only found"
    Status := Count(FederatedAdmins) == 0
    AdminNames := concat(", ", FederatedAdmins)
}
#--

#
# MS.AAD.7.4v1
#--
default PrivilegedRoleExclusions(_, _) := false

# Member (not owner) eligibility assignments of a PIM group. Eligibility may be permanent or time-bound.
PimGroupEligibleMembers(Group) := [Assignment |
    some Assignment in Group.EligibleAssignments
    Assignment.GroupId == Group.Id
    Assignment.AccessId == "member"
]

# A group nested as an eligible member is trusted only when it is role-assignable or a dynamic
# membership group, has only user members, and has no eligible groups of its own. Dynamic groups can
# never be role-assignable, but PIM allows them as eligible members. Deeper nesting is not evaluated
# and fails closed.
PimNestedGroupTrustedKind(Nested) if Nested.IsAssignableToRole == true

PimNestedGroupTrustedKind(Nested) if Nested.IsDynamic == true

PimGroupNestedVetted(Group, NestedId) if {
    some Nested in object.get(Group, "NestedGroups", [])
    Nested.Id == NestedId
    PimNestedGroupTrustedKind(Nested)
    every Member in Nested.Members {
        Member["@odata.type"] == "#microsoft.graph.user"
    }
    every Assignment in Nested.EligibleAssignments {
        Assignment.PrincipalType == "user"
    }
}

PimGroupEligibleMemberAllowed(_, Assignment) if {
    Assignment.PrincipalType == "user"
}

PimGroupEligibleMemberAllowed(Group, Assignment) if {
    Assignment.PrincipalType == "group"
    PimGroupNestedVetted(Group, Assignment.PrincipalId)
}

# Users that can activate membership: direct eligible users plus the users of eligible nested groups.
PimGroupReachableUsers(Group) := Direct | Nested if {
    Direct := {Assignment.PrincipalId |
        some Assignment in PimGroupEligibleMembers(Group)
        Assignment.PrincipalType == "user"
        is_string(Assignment.PrincipalId)
    }
    Nested := {Member.Id |
        some Assignment in PimGroupEligibleMembers(Group)
        Assignment.PrincipalType == "group"
        some NestedGroup in object.get(Group, "NestedGroups", [])
        NestedGroup.Id == Assignment.PrincipalId
        some Member in NestedGroup.Members
    }
}

# Permanent role assignment is allowed only when group membership controls activation.
PimGroupControlsActivation(Role, PrincipalId) if {
    some Group in object.get(Role, "PimGroups", [])
    Group.Id == PrincipalId
    Group.IsAssignableToRole == true

    some Rule in Group.Rules
    Rule.Id == "Expiration_Admin_Assignment"
    Rule.IsExpirationRequired == true

    # Every eligible member must be a user or a vetted nested group.
    every Assignment in PimGroupEligibleMembers(Group) {
        lower(Assignment.MemberType) in {"direct", "group"}
        PimGroupEligibleMemberAllowed(Group, Assignment)
    }

    ReachableUsers := PimGroupReachableUsers(Group)
    Count(ReachableUsers) > 0

    ActiveMembers := [Assignment |
        some Assignment in Group.ActiveAssignments
        Assignment.AccessId == "member"
    ]
    every Assignment in ActiveMembers {
        Assignment.GroupId == Group.Id
        lower(Assignment.MemberType) in {"direct", "group"}
        lower(Assignment.AssignmentType) == "activated"
        time.parse_rfc3339_ns(Assignment.EndDateTime) > time.parse_rfc3339_ns(Assignment.StartDateTime)
        Assignment.PrincipalId in ReachableUsers
    }

    ActiveMemberIds := {Assignment.PrincipalId | some Assignment in ActiveMembers}
    every Member in Group.Members {
        Member["@odata.type"] == "#microsoft.graph.user"
        Member.Id in ReachableUsers
        Member.Id in ActiveMemberIds
    }
}

PrivilegedRoleExclusions(PrivilegedRole, PolicyID) := true if {
    PrivilegedRoleAssignedPrincipals := {x.PrincipalId |
        some x in PrivilegedRole.Assignments
        x.EndDateTime == null
        not PimGroupControlsActivation(PrivilegedRole, x.PrincipalId)
    }

    AllowedPrivilegedRoleUsers := {y | some y in input.scuba_config.Aad[PolicyID].RoleExclusions.Users; y != null}
    AllowedPrivilegedRoleGroups := {y | some y in input.scuba_config.Aad[PolicyID].RoleExclusions.Groups; y != null}
    Count(PrivilegedRoleAssignedPrincipals - (AllowedPrivilegedRoleUsers | AllowedPrivilegedRoleGroups)) != 0
}

# Display name of a group object, falling back to its ID.
PimName(Object) := Object.DisplayName if {
    is_string(Object.DisplayName)
    Object.DisplayName != ""
} else := object.get(Object, "Id", "unknown")

PimActivationOk(Assignment) if {
    lower(Assignment.AssignmentType) == "activated"
    time.parse_rfc3339_ns(Assignment.EndDateTime) > time.parse_rfc3339_ns(Assignment.StartDateTime)
}

PimNestedGroupReasons(Group, NestedId) := Missing | NotAssignable | NonUsers | OwnGroups if {
    Missing := {Reason |
        not PimNestedGroupEvidence(Group, NestedId)
        Reason := $"nested group {NestedId} could not be evaluated"
    }
    NotAssignable := {Reason |
        some Nested in object.get(Group, "NestedGroups", [])
        Nested.Id == NestedId
        not PimNestedGroupTrustedKind(Nested)
        Reason := $"nested group {PimName(Nested)} is neither role-assignable nor a dynamic membership group"
    }
    NonUsers := {Reason |
        some Nested in object.get(Group, "NestedGroups", [])
        Nested.Id == NestedId
        some Member in Nested.Members
        Member["@odata.type"] != "#microsoft.graph.user"
        Reason := sprintf("nested group %v contains members that are not users", [PimName(Nested)])
    }
    OwnGroups := {Reason |
        some Nested in object.get(Group, "NestedGroups", [])
        Nested.Id == NestedId
        some Eligible in Nested.EligibleAssignments
        Eligible.PrincipalType != "user"
        Reason := sprintf("nested group %v has its own eligible groups or unresolved members, and deeper nesting is not evaluated", [PimName(Nested)])
    }
}

PimNestedGroupEvidence(Group, NestedId) if {
    some Nested in object.get(Group, "NestedGroups", [])
    Nested.Id == NestedId
}

# Why a PIM group's permanent role assignment is not exempted.
PimGroupDenialReasons(Group) := Reasons if {
    NotAssignable := {Reason |
        not Group.IsAssignableToRole == true
        Reason := "the group is not role-assignable"
    }
    NoExpiration := {Reason |
        not PimGroupRequiresExpiration(Group)
        Reason := "the group policy does not require expiration of active assignments"
    }
    EligibleMembers := {Reason |
        some Assignment in PimGroupEligibleMembers(Group)
        some Reason in PimEligibleMemberReasons(Group, Assignment)
    }
    NoUsers := {Reason |
        not count(PimGroupReachableUsers(Group)) > 0
        Reason := "no eligible user can activate membership"
    }
    Active := {Reason |
        some Assignment in Group.ActiveAssignments
        Assignment.AccessId == "member"
        Assignment.EndDateTime == null
        Reason := sprintf("%v is permanently active in the group", [PimPrincipalName(Group, Assignment.PrincipalId)])
    }
    Standing := {Reason |
        some Assignment in Group.ActiveAssignments
        Assignment.AccessId == "member"
        Assignment.EndDateTime != null
        lower(Assignment.AssignmentType) != "activated"
        Reason := sprintf("%v has a standing active assignment that is not a PIM activation", [PimPrincipalName(Group, Assignment.PrincipalId)])
    }
    BadActivation := {Reason |
        some Assignment in Group.ActiveAssignments
        Assignment.AccessId == "member"
        Assignment.EndDateTime != null
        lower(Assignment.AssignmentType) == "activated"
        not PimActivationOk(Assignment)
        Reason := sprintf("%v has an activation with an invalid period", [PimPrincipalName(Group, Assignment.PrincipalId)])
    }
    ActiveNotEligible := {Reason |
        some Assignment in Group.ActiveAssignments
        Assignment.AccessId == "member"
        not Assignment.PrincipalId in PimGroupReachableUsers(Group)
        Reason := sprintf("%v is active in the group without an eligible assignment", [PimPrincipalName(Group, Assignment.PrincipalId)])
    }
    ActiveIds := {Assignment.PrincipalId | some Assignment in Group.ActiveAssignments}
    NotEligible := {Reason |
        some Member in Group.Members
        not Member.Id in ActiveIds
        not Member.Id in PimGroupReachableUsers(Group)
        Reason := sprintf("%v is a member without an eligible assignment", [PimPrincipalName(Group, Member.Id)])
    }
    NonUserMembers := {Reason |
        some Member in Group.Members
        Member["@odata.type"] != "#microsoft.graph.user"
        Reason := sprintf("%v is a member that is not a user", [PimPrincipalName(Group, Member.Id)])
    }
    ConfigReasons := NotAssignable | NoExpiration | EligibleMembers | NoUsers
    ActiveReasons := Active | Standing | BadActivation | ActiveNotEligible
    MemberReasons := NotEligible | NonUserMembers
    Reasons := ConfigReasons | ActiveReasons | MemberReasons
}

# Name and ID of a group member so the report says where to look.
PimPrincipalName(Group, Id) := sprintf("%v (%v)", [Member.DisplayName, Id]) if {
    some Member in object.get(Group, "Members", [])
    Member.Id == Id
    is_string(Member.DisplayName)
    Member.DisplayName != ""
} else := Id

PimGroupRequiresExpiration(Group) if {
    some Rule in Group.Rules
    Rule.Id == "Expiration_Admin_Assignment"
    Rule.IsExpirationRequired == true
}

PimEligibleMemberReasons(Group, Assignment) := PimNestedGroupReasons(Group, Assignment.PrincipalId) if {
    Assignment.PrincipalType == "group"
}

PimEligibleMemberReasons(_, Assignment) := {Reason} if {
    not Assignment.PrincipalType in {"group", "user"}
    Reason := sprintf("eligible member %v is not a user or group", [Assignment.PrincipalId])
}

PimEligibleMemberReasons(_, Assignment) := {Reason} if {
    Assignment.PrincipalType == "user"
    not lower(Assignment.MemberType) in {"direct", "group"}
    Reason := sprintf("eligible member %v has an unsupported membership type", [Assignment.PrincipalId])
}

# One note per PIM group assignment that could not be exempted, shown in the report.
PimGroupDenialNotes := sort([Note |
    some Role in input.privileged_roles
    some Group in object.get(Role, "PimGroups", [])
    some Assignment in Role.Assignments
    Assignment.PrincipalId == Group.Id
    Assignment.EndDateTime == null
    not PimGroupControlsActivation(Role, Group.Id)
    not Group.Id in {y | some y in input.scuba_config.Aad["MS.AAD.7.4v1"].RoleExclusions.Groups; y != null}
    Reasons := PimGroupDenialReasons(Group)
    count(Reasons) > 0
    Note := sprintf("%v (%v): %v", [PimName(Group), Role.DisplayName, concat("; ", sort(Reasons))])
])

PimReviewPath := "Identity governance > Privileged Identity Management > Groups"

PermanentActiveDetails(Roles, Description) := Details if {
    count(Roles) > 0
    count(Aad2P2Licenses) > 0
    count(PimGroupDenialNotes) > 0
    Details := concat("", [
        ReportDetailsArrayLicenseWarning(Roles, Description),
        "<br/><br/><b>PIM for Groups exemption not applied</b> ",
        $"(review in the Entra admin center under {PimReviewPath}):<br/>",
        concat("<br/>", PimGroupDenialNotes)
    ])
} else := ReportDetailsArrayLicenseWarning(Roles, Description)

# Save role name if there are rouge privileged roles
PrivilegedRolesWithoutExpirationPeriod contains Role.DisplayName if {
    some Role in input.privileged_roles
    PrivilegedRoleExclusions(Role, "MS.AAD.7.4v1") == true
}

# If you have the correct license & no rouge roles with permenant assignment, pass
tests contains {
    "PolicyId": "MS.AAD.7.4v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaSubscribedSku", "Get-PrivilegedRole"],
    "ActualValue": PrivilegedRolesWithoutExpirationPeriod,
    "ReportDetails": PermanentActiveDetails(PrivilegedRolesWithoutExpirationPeriod, DescriptionString),
    "RequirementMet": Status
} if {
    DescriptionString := "role(s) that contain users with permanent active assignment"
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(PrivilegedRolesWithoutExpirationPeriod) == 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}

#
# MS.AAD.7.5v1
#--

# Get all privileged roles that do not have a start date
RolesAssignedOutsidePim contains Role.DisplayName if {
    some Role in input.privileged_roles
    NoStartAssignments := {is_null(X.StartDateTime) | some X in Role.Assignments}

    Count(FilterArray(NoStartAssignments, true)) > 0
}

# If you have the correct license & no roles without start date, pass
tests contains {
    "PolicyId": "MS.AAD.7.5v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaSubscribedSku", "Get-PrivilegedRole"],
    "ActualValue": RolesAssignedOutsidePim,
    "ReportDetails": ReportDetailsArrayLicenseWarning(RolesAssignedOutsidePim, DescriptionString),
    "RequirementMet": Status
} if {
    DescriptionString := "role(s) assigned to users outside of PIM"
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(RolesAssignedOutsidePim) == 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.7.6v1
#--

# Save role name if id is a specific string and approval is
# not required.
RolesWithoutApprovalRequired contains Offender if {
    some Role in input.privileged_roles
    some Rule in Role.Rules

    Offender := sprintf("%v(%v)", [Rule.RuleSource, Rule.RuleSourceType])
    Role.DisplayName == "Global Administrator"
    Rule.Id == "Approval_EndUser_Assignment"
    Rule.Setting.IsApprovalRequired == false
}

# If you have the correct license & Global Administor
# is not in RolesWithoutApprovalRequired, pass
tests contains {
    "PolicyId": "MS.AAD.7.6v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaSubscribedSku", "Get-PrivilegedRole"],
    "ActualValue": RolesWithoutApprovalRequired,
    "ReportDetails": ReportDetailsArrayLicenseWarning(RolesWithoutApprovalRequired, DescriptionString),
    "RequirementMet": Status
} if {
    DescriptionString := "role(s) or group(s) allowing activation without approval found"
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(RolesWithoutApprovalRequired) == 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.7.7v1
#--

# Save role name if id is a specific string and no
# notification recipients.
RolesWithoutActiveAssignmentAlerts contains Offender if {
    some Role in input.privileged_roles
    some Rule in Role.Rules

    Offender := sprintf("%v(%v)", [Rule.RuleSource, Rule.RuleSourceType])
    Rule.Id == "Notification_Admin_Admin_Assignment"
    Count(Rule.NotificationRecipients) == 0
}

# Save role name if id is a specific string and no
# notification recipients.
RolesWithoutEligibleAssignmentAlerts contains Offender if {
    some Role in input.privileged_roles
    some Rule in Role.Rules

    Offender := sprintf("%v(%v)", [Rule.RuleSource, Rule.RuleSourceType])
    Rule.Id == "Notification_Admin_Admin_Eligibility"
    Count(Rule.NotificationRecipients) == 0
}

# If you have the correct license & all roles have assignment
# alerts, pass
tests contains {
    "PolicyId": "MS.AAD.7.7v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaSubscribedSku", "Get-PrivilegedRole"],
    "ActualValue": RolesWithoutAssignmentAlerts,
    "ReportDetails": ReportDetailsArrayLicenseWarning(RolesWithoutAssignmentAlerts, DescriptionString),
    "RequirementMet": Status
} if {
    DescriptionString := "role(s) or group(s) without notification e-mail configured for role assignments found"
    RolesWithoutAssignmentAlerts := RolesWithoutActiveAssignmentAlerts | RolesWithoutEligibleAssignmentAlerts
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(RolesWithoutAssignmentAlerts) == 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.7.8v1
#--

# Save role name if id is a specific string, notification
# type is a specific string, & no notification recipients.
GlobalAdminsWithoutActivationAlert contains Offender if {
    some Role in input.privileged_roles
    some Rule in Role.Rules

    Offender := sprintf("%v(%v)", [Rule.RuleSource, Rule.RuleSourceType])
    Role.DisplayName == "Global Administrator"
    Rule.Id == "Notification_Admin_EndUser_Assignment"
    Rule.NotificationType == "Email"
    Count(Rule.NotificationRecipients) == 0
}

# If you have the correct license & Global Admin
# has activation alert, pass
tests contains {
    "PolicyId": "MS.AAD.7.8v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaSubscribedSku", "Get-PrivilegedRole"],
    "ActualValue": GlobalAdminsWithoutActivationAlert,
    "ReportDetails": ReportDetailsArrayLicenseWarning(GlobalAdminsWithoutActivationAlert, DescriptionString),
    "RequirementMet": Status
} if {
    DescriptionString := "role(s) or group(s) without notification e-mail configured for Global Administrator activations found"
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(GlobalAdminsWithoutActivationAlert) == 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

#
# MS.AAD.7.9v1
#--

OtherAdminsWithoutActivationAlert contains Offender if {
    some Role in input.privileged_roles
    some Rule in Role.Rules

    Offender := sprintf("%v(%v)", [Rule.RuleSource, Rule.RuleSourceType])
    not Role.DisplayName == "Global Administrator"
    Rule.Id == "Notification_Admin_EndUser_Assignment"
    Rule.NotificationType == "Email"
    Count(Rule.NotificationRecipients) == 0
}

# If there are no roles without activation alert &
# correct license, pass
tests contains {
    "PolicyId": "MS.AAD.7.9v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaSubscribedSku", "Get-PrivilegedRole"],
    "ActualValue": OtherAdminsWithoutActivationAlert,
    "ReportDetails": ReportDetailsArrayLicenseWarning(OtherAdminsWithoutActivationAlert, DescriptionString),
    "RequirementMet": Status
} if {
    DescriptionString := "role(s) or group(s) without notification e-mail configured for role activations found"
    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(OtherAdminsWithoutActivationAlert) == 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--

############
# MS.AAD.8 #
############

#
# MS.AAD.8.1v1
#--

# must hardcode the ID. See
# https://docs.microsoft.com/en-us/azure/active-directory/enterprise-users/users-restrict-guest-permissions
# pattern matching on function args: https://docs.styra.com/regal/rules/idiomatic/equals-pattern-matching
# return specified string based on id passed to method.
LevelAsString("2af84b1e-32c8-42b7-82bc-daa82404023b") := "Restricted access"

LevelAsString("10dae51f-b6af-4016-8d66-8c2a99b929b3") := "Limited access"

LevelAsString("a0b1b346-4d3e-4e8b-98f8-753987be4970") := "Same as member users"

LevelAsString(Id) := "Unknown" if not Id in [
    RESTRICTEDACCESS,
    LIMITEDACCESS,
    MEMBERUSER
]

# save the policy ids that do not have the specified
# guest role ids
AuthPoliciesBadRoleId contains Policy.Id if {
    some Policy in input.authorization_policies
    not Policy.GuestUserRoleId in [
        LIMITEDACCESS,
        RESTRICTEDACCESS
    ]
}

# Get role ids & associated levels for all policies
AllAuthPoliciesRoleIds contains {
    "GuestUserRoleIdString": Level,
    "GuestUserRoleId": Policy.GuestUserRoleId,
    "Id": Policy.Id
} if {
    some Policy in input.authorization_policies
    Level := LevelAsString(Policy.GuestUserRoleId)
}

# Create string for all policies with role level
RoleIdByPolicy contains concat("", ["\"", Level, "\"", " (", Policy.Id, ")"]) if {
    some Policy in input.authorization_policies
    Level := LevelAsString(Policy.GuestUserRoleId)
}

# If no roles with bad roles, pass
tests contains {
    "PolicyId": "MS.AAD.8.1v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaPolicyAuthorizationPolicy"],
    "ActualValue": {"all_roleid_values": AllAuthPoliciesRoleIds},
    "ReportDetails": ReportDetail,
    "RequirementMet": Status
} if {
    Status := Count(AuthPoliciesBadRoleId) == 0
    ReportDetail := concat("", ["Permission level set to ", concat(", ", RoleIdByPolicy)])
}
#--

#
# MS.AAD.8.2v1
#--

# Get all policies that allow invites from guests & admins
AuthPoliciesBadAllowInvites contains Policy.Id if {
    some Policy in input.authorization_policies
    Policy.AllowInvitesFrom != "adminsAndGuestInviters"
}

# Get invite setting for all policies
AllAuthPoliciesAllowInvites contains {
    "AllowInvitesFromValue": Policy.AllowInvitesFrom,
    "PolicyId": Policy.Id
} if {
    some Policy in input.authorization_policies
}

# Create string for all policies with invite setting
AllowInvitesByPolicy contains concat("", ["\"", Policy.AllowInvitesFrom, "\"", " (", Policy.Id, ")"]) if {
    some Policy in input.authorization_policies
}

# If no roles with bad invite setting, pass
tests contains {
    "PolicyId": "MS.AAD.8.2v1",
    "Criticality": "Should",
    "Commandlet": ["Get-MgBetaPolicyAuthorizationPolicy"],
    "ActualValue": {"all_allow_invite_values": AllAuthPoliciesAllowInvites},
    "ReportDetails": ReportDetail,
    "RequirementMet": Status
} if {
    Status := Count(AuthPoliciesBadAllowInvites) == 0
    ReportDetail := concat("", ["Permission level set to ", concat(", ", AllowInvitesByPolicy)])
}
#--

#
# MS.AAD.8.3v1
#--

# At this time we are unable to test for X because of Y
tests contains {
    "PolicyId": "MS.AAD.8.3v1",
    "Criticality": "Should/Not-Implemented",
    "Commandlet": [],
    "ActualValue": [],
    "ReportDetails": NotCheckedDetails("MS.AAD.8.3v1"),
    "RequirementMet": false
}
#--

############
# MS.AAD.9 #
############

#
# MS.AAD.9.1v1
#--

# Agent policies target "All" or "AllAgentIdResources" resources. The preview Graph API
# returns this field as a string, so EnsureTrimmedArray normalizes it to an array.
AIAgentsResourceScope(policy) if {
    some resource in EnsureTrimmedArray(policy.Conditions.Applications.IncludeApplications)
    resource in {"All", "AllAgentIdResources"}
}

# If policy matches basic conditions, special conditions,
# & all exclusions are intentional, save the policy name
AIAgentsBaseCheck(policy) if {
    ### Common checks for conditional access policies
    AIAgentsResourceScope(policy)
    policy.State == "enabled"
    ###

    ### Conditional access checks specific to this policy
    "all" in policy.Conditions.ClientAppTypes
    # policy.Conditions.AgentIdRiskLevels is a string, which can contain multiple values
    # The helper function EnsureTrimmedArray turns the string into a comma delimited list
    # with leading and trailing spaces removed
    "high" in EnsureTrimmedArray(policy.Conditions.AgentIdRiskLevels)
    "block" in policy.GrantControls.BuiltInControls
    "All" in EnsureTrimmedArray(policy.Conditions.ClientApplications.IncludeAgentIdServicePrincipals)
    ###
}

# Only match policies whose agent exclusions are approved in the config file.
AIAgentsEval(policy) := result if {
    checks := [
        {"label": "agent exclusions", "ok": AgentExclusionsFullyExempt(policy, "MS.AAD.9.1v1")},
    ]
    result := CapEval(AIAgentsBaseCheck(policy), checks)
}

# Evaluate each conditional access policy to see if any meet the conditions
AIAgents contains CAPolicy.DisplayName if {
    some CAPolicy in input.conditional_access_policies
    eval := AIAgentsEval(CAPolicy)
    eval.status == "pass"
}

# Check if any conditional access policies meet the conditions but have missing exclusions
AIAgentsNeedsConfigUpdate contains {
    "PolicyName": CAPolicy.DisplayName,
    "MissingExclusionTypes": eval.MissingExclusionTypes,
} if {
    some CAPolicy in input.conditional_access_policies
    eval := AIAgentsEval(CAPolicy)
    eval.status == "near_miss"
}

default AAD_9_1_Not_Applicable_Due_To_Environment := false

# Returns true if the M365 Environment used by the tenant does not support AI Agents
AAD_9_1_Not_Applicable_Due_To_Environment  := true if {
    # Check for an environment the feature is not available in
    input.scuba_config.M365Environment in {"gcchigh", "dod"}
    # Only N/A if no valid policies are found, future proofing in case the feature becomes available
    Count(AIAgents) == 0
    # Only N/A if the tenant does have the required license, otherwise results in a license error
    Count(Aad2P2Licenses) > 0
}

# First test is for N/A case
tests contains {
    "PolicyId": PolicyId,
    "Criticality": "Shall/Not-Implemented",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": [],
    "ReportDetails": CheckedSkippedDetails(PolicyId, Reason),
    "RequirementMet": false
} if {
    PolicyId := "MS.AAD.9.1v1"
    Reason := concat(" ", [
    "This policy is not applicable to GCC High or DOD environments because the feature",
    "is not yet available. See %v for more info"
    ])
    AAD_9_1_Not_Applicable_Due_To_Environment == true
}

default AAD_9_1_Not_Applicable_Due_To_License := false

# Returns true if the tenant has no license that provides AI agent conditional access
# (Microsoft Agent 365 or Microsoft 365 E7), so the policy cannot be implemented.
AAD_9_1_Not_Applicable_Due_To_License := true if {
    # GCC High and DoD are reported by the environment check above
    not input.scuba_config.M365Environment in {"gcchigh", "dod"}
    # Only N/A if no valid policies are found, future proofing in case a policy exists anyway
    Count(AIAgents) == 0
    # Only N/A if the license data was collected and shows no agent license
    LicenseDataAvailable
    Count(AgentLicenses) == 0
    # Only N/A if the tenant does have Entra ID P2, otherwise the P2 license error is reported
    Count(Aad2P2Licenses) > 0
}

# N/A case for a tenant without the required agent license
tests contains {
    "PolicyId": PolicyId,
    "Criticality": "Shall/Not-Implemented",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy", "Get-MgBetaSubscribedSku"],
    "ActualValue": [],
    "ReportDetails": CheckedSkippedDetails(PolicyId, Reason),
    "RequirementMet": false
} if {
    PolicyId := "MS.AAD.9.1v1"
    Reason := concat(" ", [
    "This policy requires a Microsoft Agent 365 or Microsoft 365 E7 license, which was not found",
    "in this tenant. See %v for more info"
    ])
    AAD_9_1_Not_Applicable_Due_To_License == true
}

# Pass if at least 1 policy meets all conditions & has correct
# license.
tests contains {
    "PolicyId": "MS.AAD.9.1v1",
    "Criticality": "Shall",
    "Commandlet": ["Get-MgBetaIdentityConditionalAccessPolicy"],
    "ActualValue": AIAgents,
    "ReportDetails": ReportDetails,
    "NearMisses": AIAgentsNeedsConfigUpdate,
    "RequirementMet": Status
} if {
    AAD_9_1_Not_Applicable_Due_To_Environment == false
    AAD_9_1_Not_Applicable_Due_To_License == false
    NearMissReportDetails := CapNearMissDetails(
        AIAgents,
        AIAgentsNeedsConfigUpdate,
    )

    DescriptionString := "conditional access policy(s) found that meet(s) all requirements"

    # Only include the CAP link if there are is a valid P2 license
    CapLinkArray := [
        CAPLINK |
        Count(Aad2P2Licenses) > 0
    ]
    # Concatenate the report details into one string and remove any empty strings
    ReportDetails := concat(". ", [
        ReportDetail |
        some ReportDetail in array.flatten([
            ReportDetailsArrayLicenseWarning(AIAgents, DescriptionString),
            NearMissReportDetails,
            CapLinkArray,
            NearMissAnalyzerDetails(NearMissReportDetails)
        ])
        ReportDetail != ""
    ])

    Conditions := [
        Count(Aad2P2Licenses) > 0,
        Count(AIAgents) > 0
    ]
    Status := Count(FilterArray(Conditions, false)) == 0
}
#--