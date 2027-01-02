package aad_test
import rego.v1
import data.aad
import data.utils.report.NotCheckedDetails
import data.utils.report.CheckedSkippedDetails
import data.utils.key.TestResult


NearMissHeading := "<br/><br/><strong>Near miss: </strong> "

AnalyzerLink := concat("", [
    "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
    "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
    "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
])

# The analyzer link is only added when exclusions are missing from the config file
AnalyzerSuffix(message) := $". {AnalyzerLink}" if contains(message, "config file")

AnalyzerSuffix(message) := "" if not contains(message, "config file")

# Expected details with a near miss after the policy count
NearMiss(details, message) := concat("", [
    replace(details, "meet(s) all requirements.", $"meet(s) all requirements. {NearMissHeading}{message}."),
    AnalyzerSuffix(message),
])

# MS.AAD.2.4v1 lists near misses after the rest of its details
AppendedNearMiss(details, message) := $"{details}{NearMissHeading}{message}{AnalyzerSuffix(message)}"

# Adds the near miss for a second policy in front of an existing exclusion near miss
WithEarlierNearMiss(details, message) := replace(details, NearMissHeading, $"{NearMissHeading}{message}; ")

#
# Policy MS.AAD.2.1v2
#--
MeetsRequirementsDetails := concat("", [
    "1 conditional access policy(s) found that meet(s) all requirements:",
    "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
])

NoPolicyDetails := concat("", [
    "0 conditional access policy(s) found that meet(s) all requirements.",
    " <a href='#caps'>View all CA policies</a>"
])

NearMissDetails(exclusions) := concat("", [
    "0 conditional access policy(s) found that meet(s) all requirements.",
    " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
    "the config file is updated to include:",
    $" {exclusions}. <a href='#caps'>View all CA policies</a>. ",
    "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
    "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
    "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
])

# The external guest user types, which risk remediation does not support and policies must exclude
ExternalGuestTypes := "b2bCollaborationGuest,b2bCollaborationMember,b2bDirectConnectUser,otherExternalUser,serviceProvider"

# Local guest users (internalGuest) can remediate risk, so they are not an external guest type
ExternalAndLocalGuestTypes := $"{ExternalGuestTypes},internalGuest"

ExternalGuestsExcluded := {
    "GuestOrExternalUserTypes": ExternalGuestTypes,
    "ExternalTenants": {"MembershipKind": "all"}
}

# Policy that requires risk remediation for high and medium user risk with sign-in frequency set to every time
UserRiskPolicy := json.patch(ConditionalAccessPolicies, [
    {"op": "add", "path": "Conditions/UserRiskLevels", "value": ["high", "medium"]},
    {"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers", "value": ExternalGuestsExcluded},
    {"op": "add", "path": "GrantControls/BuiltInControls", "value": ["riskRemediation"]},
    {"op": "add", "path": "GrantControls/Operator", "value": "AND"},
    {"op": "add", "path": "Conditions/SignInRiskLevels", "value": []},
    {"op": "add", "path": "SessionControls", "value": {
        "SignInFrequency": {
            "IsEnabled": true,
            "FrequencyInterval": "everyTime",
            "AuthenticationType": "primaryAndSecondaryAuthentication",
            "Type": null,
            "Value": null
        }
    }}
])

test_NoExclusionsConditions_Correct_V1 if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_NoExclusionsExemptUsers_Correct_V1 if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_NoExclusionsExemptGroups_Correct_V1 if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_ApplicationExclusions_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Applications/ExcludeApplications", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("app exclusions"), false) == true
}

# User exclusions test
test_UserExclusionNoExempt_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("user exclusions"), false) == true
}

test_UserExclusionConditions_Correct_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_UserExclusionsNoExempt_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("user exclusions"), false) == true
}

test_UserExclusionsSingleExempt_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("user exclusions"), false) == true
}

test_MultiUserExclusionsConditions_Correct_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [
                            "49b4dcdf-1f90-41a7c3609b425-9dd7-5e3",
                            "65fea286-22d3-42f9-b4ca-93a6f75817d4"
                        ]

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

# Group Exclusion tests #
test_GroupExclusionNoExempt_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("group exclusions"), false) == true
}

test_GroupExclusionsConditions_Correct_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_GroupExclusionsNoExempt_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("group exclusions"), false) == true
}

test_GroupExclusionsSingleExempt_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("group exclusions"), false) == true
}

test_MultiGroupExclusionsConditions_Correct_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups",
                "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as [
                            "49b4dcdf-1f90-41a5-9dd7-5e7c3609b423",
                            "65fea286-22d3-42f9-b4ca-93a6f75817d4"
                        ]

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

# User and group exclusions tests
test_UserGroupExclusionConditions_Correct_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_UserGroupExclusionNoExempt_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("user exclusions, group exclusions"), false) == true
}

test_UserGroupExclusionUserExemptOnly_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("group exclusions"), false) == true
}

test_UserGroupExclusionGroupExemptOnly_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("user exclusions"), false) == true
}

test_UserGroupExclusionTooFewUserExempts_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers",
                "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as ["65fea286-22d3-42f9-b4ca-93a6f75817d4"]
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("user exclusions"), false) == true
}

# Other Conditions tests
test_IncludeApplications_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Applications/IncludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: all cloud apps included",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_IncludeUsers_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/IncludeUsers", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: all users included",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_ExcludeUsers_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["8bc7c6ee-39a2-42a5-a31b-f77fb51db652"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("user exclusions"), false) == true
}

test_ExcludeGroups_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["8bc7c6ee-39a2-42a5-a31b-f77fb51db652"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("group exclusions"), false) == true
}

test_ExcludeRoles_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeRoles", "value": ["8bc7c6ee-39a2-42a5-a31b-f77fb51db652"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: no excluded directory roles",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_BuiltInControls_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/BuiltInControls", "value": [""]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: require risk remediation grant",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

# The previous block-based policy no longer satisfies the baseline
test_BlockBuiltInControl_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/BuiltInControls", "value": ["block"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: require risk remediation grant",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_NoAuthenticationStrength_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/AuthenticationStrength", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: phishing-resistant MFA authentication strength",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

# The primary policy requires phishing-resistant MFA, general MFA strengths do not satisfy it
test_MFAAuthenticationStrength_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/AuthenticationStrength",
                "value": BuiltinMultifactorAuthenticationAuthStrength}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: phishing-resistant MFA authentication strength",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_MixedAuthenticationStrength_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/AuthenticationStrength/AllowedCombinations",
                "value": ["fido2", "password,microsoftAuthenticatorPush"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: phishing-resistant MFA authentication strength",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_OperatorOr_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/Operator", "value": "OR"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: AND between grant controls",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_NoOperator_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "remove", "path": "GrantControls/Operator"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: AND between grant controls",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_SignInRiskLevelsSet_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: no sign-in risk levels",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_SignInRiskLevelsNull_Correct_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/SignInRiskLevels", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_SignInRiskLevelsMissing_Correct_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "remove", "path": "Conditions/SignInRiskLevels"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_NoSessionControls_Incorrect_V1 if {
    Output := aad.tests with input.conditional_access_policies as [ConditionalAccessPolicies]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        concat("", [
            "Test Policy is missing: external guest users excluded, medium user risk level, require risk ",
            "remediation grant, AND between grant controls, no sign-in risk levels, sign-in frequency set to ",
            "every time",
        ]),
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_SignInFrequencyNotEnabled_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "SessionControls/SignInFrequency/IsEnabled", "value": false}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: sign-in frequency set to every time",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_SignInFrequencyTimeBased_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "SessionControls/SignInFrequency/FrequencyInterval", "value": "timeBased"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: sign-in frequency set to every time",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_State_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: policy state set to On",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_UserRiskLevels_Incorrect if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/UserRiskLevels", "value": [""]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

# Both high and medium user risk must be targeted by the same policy
test_UserRiskLevelsHighOnly_Incorrect if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: medium user risk level",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_UserRiskLevelsMediumOnly_Incorrect if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["medium"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: high user risk level",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_UserRiskLevelsSeparatePolicies_Incorrect if {
    HighCAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["high"]}])
    MediumCAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["medium"]}])

    Output := aad.tests with input.conditional_access_policies as [HighCAP, MediumCAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: high user risk level; Test Policy is missing: medium user risk level",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_UserRiskLevelsExtra_Correct if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["high", "medium", "low"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_ServicePlans_Incorrect if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as [ServicePlans[0]]

    ReportDetailStr := concat("", [
        "**NOTE: Your tenant does not have a Microsoft Entra ID P2 license, which is required for this feature**.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.1v2", Output, ReportDetailStr, false) == true
}

# tests for Application exclusions
test_AppExclusionConditions_Correct_V2 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Applications/ExcludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Applications as ["Office365"]

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

# tests for guest user type exclusions
# The external guest user types must be excluded and never need a config exemption
test_ExternalGuestsNotExcluded_Incorrect_V2 if {
    CAP := json.patch(UserRiskPolicy, [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: external guest users excluded",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_ExternalGuestsPartiallyExcluded_Incorrect if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers",
                "value": {
                    "GuestOrExternalUserTypes": "b2bCollaborationGuest,b2bCollaborationMember",
                    "ExternalTenants": {"MembershipKind": "all"}
                }}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: external guest users excluded",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

# Excluding guests from only selected external organizations leaves other organizations in scope
test_ExternalGuestsExcludedEnumeratedTenants_Incorrect if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers",
                "value": {
                    "GuestOrExternalUserTypes": ExternalGuestTypes,
                    "ExternalTenants": {
                        "MembershipKind": "enumerated",
                        "Members": ["11111111-1111-1111-1111-111111111111"]
                    }
                }}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: external guest users excluded",
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_ExternalGuestsExcludedNoExempt_Correct_V2 if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

# Local guest users can remediate risk, so excluding them is a normal exclusion that needs a config exemption
test_LocalGuestExclusionNoExempt_Incorrect if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers",
                "value": {
                    "GuestOrExternalUserTypes": ExternalAndLocalGuestTypes,
                    "ExternalTenants": {"MembershipKind": "all"}
                }}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NearMissDetails("guest exclusions"), false) == true
}

test_LocalGuestExclusionExempt_Correct if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers",
                "value": {
                    "GuestOrExternalUserTypes": ExternalAndLocalGuestTypes,
                    "ExternalTenants": {"MembershipKind": "all"}
                }}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.GuestUserTypes as ["internalGuest"]

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}
#--

#
# Policy MS.AAD.2.2v1
#--
test_NotImplemented_Correct if {
    PolicyId := "MS.AAD.2.2v1"

    Output := aad.tests with input as { }

    ReportDetailStr := NotCheckedDetails(PolicyId)
    TestResult(PolicyId, Output, ReportDetailStr, false) == true
}
#--

#
# Policy MS.AAD.2.3v2
#--
SignInRiskGroupA := "49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"

SignInRiskGroupB := "65fea286-22d3-42f9-b4ca-93a6f75817d4"

SignInRiskUserA := "49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"

SignInRiskBreakGlass := "8bc7c6ee-39a2-42a5-a31b-f77fb51db652"

SignInRiskEveryTime := {
    "AuthenticationType": "primaryAndSecondaryAuthentication",
    "FrequencyInterval": "everyTime",
    "IsEnabled": true,
    "Type": null,
    "Value": null
}

# Policy that meets MS.AAD.2.3v2: medium and high risk, phishing-resistant MFA, every time
SignInRiskPasswordless := json.patch(ConditionalAccessPolicies, [
    {"op": "replace", "path": "Conditions/SignInRiskLevels", "value": ["high", "medium"]},
    {"op": "replace", "path": "GrantControls/BuiltInControls", "value": []},
    {"op": "add", "path": "SessionControls", "value": {"SignInFrequency": SignInRiskEveryTime}}
])

# Policy that meets MS.AAD.2.4v1: medium and high risk, MFA, every time, targets a group
SignInRiskPassword := json.patch(SignInRiskPasswordless, [
    {"op": "replace", "path": "DisplayName", "value": "Password Policy"},
    {"op": "replace", "path": "Conditions/Users/IncludeUsers", "value": []},
    {"op": "add", "path": "Conditions/Users/IncludeGroups", "value": [SignInRiskGroupA]},
    {"op": "replace", "path": "GrantControls/AuthenticationStrength/AllowedCombinations",
    "value": ["password,microsoftAuthenticatorPush", "windowsHelloForBusiness", "fido2"]}
])

SignInRiskPassedStr(Name) := concat("", [
    "1 conditional access policy(s) found that meet(s) all requirements:",
    $"<br/>{Name}. <a href='#caps'>View all CA policies</a>"
])

SignInRiskFailedStr :=
    "0 conditional access policy(s) found that meet(s) all requirements. <a href='#caps'>View all CA policies</a>"

SignInRiskNotTargetedStr(Prefix, Ids) := $"{Prefix}. {SignInRiskNotTargetedMsg}: {Ids}. <a href='#caps'>View all CA policies</a>"

# The same message when the membership of some groups could not be read
SignInRiskNotTargetedUnreadStr(Prefix, Ids, Unread) := concat("", [
    $"{Prefix}. {SignInRiskNotTargetedMsg}: {Ids}. ",
    $"Group membership could not be read for {Unread}, so those groups are only matched by object ID. ",
    "<a href='#caps'>View all CA policies</a>"
])

SignInRiskNotTargetedMsg := concat("", [
    "The following user(s) or group(s) are excluded from the MS.AAD.2.3v2 policy ",
    "but not targeted by a policy that meets this requirement"
])

SignInRiskNoLicenseStr :=
    "**NOTE: Your tenant does not have a Microsoft Entra ID P2 license, which is required for this feature**"

SignInRiskNoLicenseCapStr := $"{SignInRiskNoLicenseStr}. <a href='#caps'>View all CA policies</a>"

test_PasswordlessSignInRisk_Correct if {
    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.3v2", Output, SignInRiskPassedStr("Test Policy"), true) == true
}

test_PasswordlessSignInRisk_ExemptUsers_Correct if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Users as [SignInRiskUserA]

    TestResult("MS.AAD.2.3v2", Output, SignInRiskPassedStr("Test Policy"), true) == true
}

test_PasswordlessSignInRisk_ExemptGroups_Correct if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Groups as [SignInRiskGroupA]

    TestResult("MS.AAD.2.3v2", Output, SignInRiskPassedStr("Test Policy"), true) == true
}

test_PasswordlessSignInRisk_ExemptApplications_Correct if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Applications/ExcludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Applications as ["Office365"]

    TestResult("MS.AAD.2.3v2", Output, SignInRiskPassedStr("Test Policy"), true) == true
}

test_PasswordlessSignInRisk_ExemptGuestUserTypes_Correct if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers",
                "value": {
                    "GuestOrExternalUserTypes": "b2bCollaborationGuest,internalGuest",
                    "ExternalTenants": {"MembershipKind": "all"}
                }}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.GuestUserTypes as [
                            "b2bCollaborationGuest",
                            "internalGuest"
                        ]

    TestResult("MS.AAD.2.3v2", Output, SignInRiskPassedStr("Test Policy"), true) == true
}

SignInRiskNearMissStr(Types) := $"{SignInRiskNearMissHead}{Types}{SignInRiskNearMissTail}"

SignInRiskNearMissHead := concat("", [
    "0 conditional access policy(s) found that meet(s) all requirements.",
    " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
    "the config file is updated to include: "
])

SignInRiskNearMissTail := concat("", [
    ". <a href='#caps'>View all CA policies</a>. ",
    "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
    "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
    "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
])

test_PasswordlessSignInRisk_UserNoExempt_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.3v2", Output, SignInRiskNearMissStr("user exclusions"), false) == true
}

test_PasswordlessSignInRisk_UserPartialExempt_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA, SignInRiskBreakGlass]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Users as [SignInRiskUserA]

    TestResult("MS.AAD.2.3v2", Output, SignInRiskNearMissStr("user exclusions"), false) == true
}

test_PasswordlessSignInRisk_GroupNoExempt_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.3v2", Output, SignInRiskNearMissStr("group exclusions"), false) == true
}

test_PasswordlessSignInRisk_GroupPartialExempt_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA, SignInRiskGroupB]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Groups as [SignInRiskGroupA]

    TestResult("MS.AAD.2.3v2", Output, SignInRiskNearMissStr("group exclusions"), false) == true
}

# All missing exclusion types are listed
test_PasswordlessSignInRisk_UserAndGroupNoExempt_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.3v2", Output, SignInRiskNearMissStr("user exclusions, group exclusions"), false) == true
}

# The near miss only appears when the policy is otherwise correct
test_PasswordlessSignInRisk_UnexemptedWithOtherFailure_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA]},
                {"op": "replace", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: medium sign-in risk level (user exclusions also not in the config file)",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_ApplicationNoExempt_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Applications/ExcludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.3v2", Output, SignInRiskNearMissStr("app exclusions"), false) == true
}

test_PasswordlessSignInRisk_GuestUserTypeNoExempt_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers",
                "value": {
                    "GuestOrExternalUserTypes": "b2bCollaborationGuest",
                    "ExternalTenants": {"MembershipKind": "all"}
                }}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.3v2", Output, SignInRiskNearMissStr("guest exclusions"), false) == true
}

test_PasswordlessSignInRisk_IncludeApplications_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Applications/IncludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: all cloud apps included",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_IncludeUsers_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/IncludeUsers", "value": [SignInRiskBreakGlass]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: all users included",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_ExcludeRoles_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeRoles", "value": [SignInRiskBreakGlass]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: no excluded directory roles",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_OnlyHighRisk_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: medium sign-in risk level",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_OnlyMediumRisk_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "Conditions/SignInRiskLevels", "value": ["medium"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: high sign-in risk level",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_NoSignInFrequency_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless, [{"op": "remove", "path": "SessionControls"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: sign-in frequency set to every time",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_TimeBasedSignInFrequency_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "SessionControls/SignInFrequency/FrequencyInterval", "value": "timeBased"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: sign-in frequency set to every time",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_SignInFrequencyDisabled_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "SessionControls/SignInFrequency/IsEnabled", "value": false}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: sign-in frequency set to every time",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_GeneralMFAStrength_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "GrantControls/AuthenticationStrength/AllowedCombinations",
                "value": ["password,microsoftAuthenticatorPush", "windowsHelloForBusiness"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: phishing-resistant MFA authentication strength",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_BlockOnly_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "GrantControls/BuiltInControls", "value": ["block"]},
                {"op": "replace", "path": "GrantControls/AuthenticationStrength", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: phishing-resistant MFA authentication strength",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_State_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless, [{"op": "replace", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: policy state set to On",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
}

test_PasswordlessSignInRisk_NoLicense_Incorrect if {
    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless]
                        with input.service_plans as [ServicePlans[0]]

    TestResult("MS.AAD.2.3v2", Output, SignInRiskNoLicenseCapStr, false) == true
}
#--

#
# Policy MS.AAD.2.4v1
#--
test_PasswordSignInRisk_GroupTargeted_Correct if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, SignInRiskPassword]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Groups as [SignInRiskGroupA]

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

test_PasswordSignInRisk_UserTargeted_Correct if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA]}])
    PasswordCAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/Users/IncludeUsers", "value": [SignInRiskUserA]},
                {"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": []}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Users as [SignInRiskUserA]

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

test_PasswordSignInRisk_AllUsersTargeted_Correct if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA]}])
    PasswordCAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/Users/IncludeUsers", "value": ["All"]},
                {"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": []}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Groups as [SignInRiskGroupA]

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

# Exclusions are split across multiple policies for this control
test_PasswordSignInRisk_MultiplePoliciesTargeted_Correct if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA, SignInRiskGroupB]}])
    PasswordCAPB := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "DisplayName", "value": "Password Policy B"},
                {"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": [SignInRiskGroupB]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, SignInRiskPassword, PasswordCAPB]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Groups as [SignInRiskGroupA, SignInRiskGroupB]

    ReportDetailStr := concat("", [
        "2 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Password Policy, Password Policy B. <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.4v1", Output, ReportDetailStr, true) == true
}

test_PasswordSignInRisk_NoPasswordlessExclusions_Correct if {
    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless, SignInRiskPassword]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

# Emergency access accounts excluded from both policies are not required to be targeted
test_PasswordSignInRisk_ExcludedFromBoth_Correct if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA]},
                {"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskBreakGlass]}])
    PasswordCAP := json.patch(SignInRiskPassword,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskBreakGlass]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Groups as [SignInRiskGroupA]
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Users as [SignInRiskBreakGlass]
                        with input.scuba_config.Aad["MS.AAD.2.4v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.4v1"].CapExclusions.Users as [SignInRiskBreakGlass]

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

test_PasswordSignInRisk_BuiltInMFA_Correct if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "GrantControls/BuiltInControls", "value": ["mfa"]},
                {"op": "replace", "path": "GrantControls/AuthenticationStrength", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless, CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

test_PasswordSignInRisk_ExemptExclusions_Correct if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupB]}])

    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless, CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.4v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.4v1"].CapExclusions.Groups as [SignInRiskGroupB]

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

test_PasswordSignInRisk_ExclusionNoExempt_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupB]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy would pass if the config file is updated to include: group exclusions",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_ExcludedUserNotTargeted_Incorrect if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA, SignInRiskGroupB]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, SignInRiskPassword]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Groups as [SignInRiskGroupA, SignInRiskGroupB]

    ReportDetailStr := SignInRiskNotTargetedUnreadStr(
        "1 conditional access policy(s) found that meet(s) all requirements:<br/>Password Policy",
        SignInRiskGroupB,
        $"{SignInRiskGroupA}, {SignInRiskGroupB}"
    )
    TestResult("MS.AAD.2.4v1", Output, ReportDetailStr, false) == true
}

# The MS.AAD.2.3v2 policy fails because an exclusion is not in the config file, the excluded users
# must still be targeted by this control
test_PasswordSignInRisk_PasswordlessExclusionNotInConfigNotTargeted_Incorrect if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA, SignInRiskBreakGlass]}])
    PasswordCAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/Users/IncludeUsers", "value": [SignInRiskUserA]},
                {"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": []}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Users as [SignInRiskUserA]

    Expected := WithEarlierNearMiss(
        SignInRiskNearMissStr("user exclusions"),
        "Password Policy is missing: all users included, phishing-resistant MFA authentication strength",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true

    ReportDetailStr := SignInRiskNotTargetedStr(
        "1 conditional access policy(s) found that meet(s) all requirements:<br/>Password Policy",
        SignInRiskBreakGlass
    )
    TestResult("MS.AAD.2.4v1", Output, ReportDetailStr, false) == true
}

test_PasswordSignInRisk_PasswordlessExclusionNotInConfigTargeted_Correct if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupB]}])
    PasswordCAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/Users/IncludeUsers", "value": [SignInRiskUserA]},
                {"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": [SignInRiskGroupB]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans

    Expected := WithEarlierNearMiss(
        SignInRiskNearMissStr("user exclusions, group exclusions"),
        "Password Policy is missing: all users included, phishing-resistant MFA authentication strength",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

test_PasswordSignInRisk_NoPolicy_Incorrect if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Groups as [SignInRiskGroupA]

    ReportDetailStr := SignInRiskNotTargetedUnreadStr(
        "0 conditional access policy(s) found that meet(s) all requirements",
        SignInRiskGroupA,
        SignInRiskGroupA
    )
    Expected := AppendedNearMiss(
        ReportDetailStr,
        "Test Policy is missing: MFA grant control (group exclusions also not in the config file)",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

SignInRiskNotRequiredStr := concat("", [
    "No users or groups are excluded from the MS.AAD.2.3v2 policy, ",
    "so a separate policy for password users is not required. <a href='#caps'>View all CA policies</a>"
])

# All users are covered by the MS.AAD.2.3v2 policy with no exclusions, no policy for password users is needed
test_PasswordSignInRisk_NoPolicyNoExclusions_Correct if {
    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.4v1", Output, SignInRiskNotRequiredStr, true) == true
}

test_PasswordSignInRisk_NoPolicyNoExclusionsInvalidPolicy_Correct if {
    CAP := json.patch(SignInRiskPassword, [{"op": "replace", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless, CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.4v1", Output, SignInRiskNotRequiredStr, true) == true
}

# The exclusions are only unnecessary when the MS.AAD.2.3v2 policy meets its requirements
test_PasswordSignInRisk_PasswordlessPolicyInvalid_Incorrect if {
    CAP := json.patch(SignInRiskPasswordless, [{"op": "replace", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Test Policy is missing: policy state set to On, MFA grant control",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

SignInRiskNoPasswordlessStr := concat("", [
    "1 conditional access policy(s) found that meet(s) all requirements:<br/>Password Policy. ",
    "No enabled policy that meets the MS.AAD.2.3v2 requirements was found, so the users and groups ",
    "that must be targeted by this policy cannot be determined. <a href='#caps'>View all CA policies</a>"
])

# Without an MS.AAD.2.3v2 policy there are no exclusions to check, a password policy alone is not enough
test_PasswordSignInRisk_NoPasswordlessPolicy_Incorrect if {
    PasswordCAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": [SignInRiskGroupB]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordCAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: all users included, phishing-resistant MFA authentication strength",
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
    TestResult("MS.AAD.2.4v1", Output, SignInRiskNoPasswordlessStr, false) == true
}

# A report-only MS.AAD.2.3v2 policy does not enforce anything, so it can not cover any user
test_PasswordSignInRisk_PasswordlessReportOnly_Incorrect if {
    PasswordlessCAP := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "State", "value": "enabledForReportingButNotEnforced"},
                {"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA]}])
    PasswordCAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": [SignInRiskGroupB]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Users as [SignInRiskUserA]

    Expected := NearMiss(
        SignInRiskFailedStr,
        concat("", [
            "Password Policy is missing: all users included, phishing-resistant MFA authentication strength; Test",
            " Policy is missing: policy state set to On",
        ]),
    )
    TestResult("MS.AAD.2.3v2", Output, Expected, false) == true
    TestResult("MS.AAD.2.4v1", Output, SignInRiskNoPasswordlessStr, false) == true
}

# Two policies meet MS.AAD.2.3v2 and only one excludes the user, the other still covers them
test_PasswordSignInRisk_ExcludedFromOnlyOnePasswordlessPolicy_Correct if {
    PasswordlessCAPA := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "DisplayName", "value": "Passwordless Policy A"},
                {"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserA]}])
    PasswordlessCAPB := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "DisplayName", "value": "Passwordless Policy B"}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAPA, PasswordlessCAPB]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Users as [SignInRiskUserA]

    TestResult("MS.AAD.2.4v1", Output, SignInRiskNotRequiredStr, true) == true
}

# Only IDs excluded by every MS.AAD.2.3v2 policy need to be targeted by this control
test_PasswordSignInRisk_ExcludedFromAllPasswordlessPolicies_Incorrect if {
    PasswordlessCAPA := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "DisplayName", "value": "Passwordless Policy A"},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA, SignInRiskGroupB]}])
    PasswordlessCAPB := json.patch(SignInRiskPasswordless,
                [{"op": "replace", "path": "DisplayName", "value": "Passwordless Policy B"},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": [SignInRiskGroupA]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAPA, PasswordlessCAPB]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v2"].CapExclusions.Groups as [SignInRiskGroupA, SignInRiskGroupB]

    ReportDetailStr := SignInRiskNotTargetedUnreadStr(
        "0 conditional access policy(s) found that meet(s) all requirements",
        SignInRiskGroupA,
        SignInRiskGroupA
    )
    Expected := AppendedNearMiss(
        ReportDetailStr,
        concat("", [
            "Passwordless Policy A is missing: MFA grant control (group exclusions also not in the config file); ",
            "Passwordless Policy B is missing: MFA grant control (group exclusions also not in the config file)",
        ]),
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_NoPolicies_Incorrect if {
    Output := aad.tests with input.conditional_access_policies as []
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.4v1", Output, SignInRiskFailedStr, false) == true
}

test_PasswordSignInRisk_NoExclusionsNoLicense_Incorrect if {
    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless]
                        with input.service_plans as [ServicePlans[0]]

    TestResult("MS.AAD.2.4v1", Output, SignInRiskNoLicenseStr, false) == true
}

test_PasswordSignInRisk_PhishingResistantOnly_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "GrantControls/AuthenticationStrength/AllowedCombinations",
                "value": ["windowsHelloForBusiness", "fido2", "x509CertificateMultiFactor"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: MFA grant control",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_BlockOnly_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "GrantControls/BuiltInControls", "value": ["block"]},
                {"op": "replace", "path": "GrantControls/AuthenticationStrength", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: MFA grant control",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_OnlyHighRisk_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: medium sign-in risk level",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_OnlyMediumRisk_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/SignInRiskLevels", "value": ["medium"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: high sign-in risk level",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_NoSignInFrequency_Incorrect if {
    CAP := json.patch(SignInRiskPassword, [{"op": "remove", "path": "SessionControls"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: sign-in frequency set to every time",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_TimeBasedSignInFrequency_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "SessionControls/SignInFrequency/FrequencyInterval", "value": "timeBased"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: sign-in frequency set to every time",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_NoUsersTargeted_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": []}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: users or groups included",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_IncludeNone_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "replace", "path": "Conditions/Users/IncludeUsers", "value": ["None"]},
                {"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": []}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: users or groups included",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_IncludeApplications_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "add", "path": "Conditions/Applications/IncludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: all cloud apps included",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_ExcludeRoles_Incorrect if {
    CAP := json.patch(SignInRiskPassword,
                [{"op": "add", "path": "Conditions/Users/ExcludeRoles", "value": [SignInRiskBreakGlass]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: no excluded directory roles",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_State_Incorrect if {
    CAP := json.patch(SignInRiskPassword, [{"op": "replace", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := AppendedNearMiss(
        SignInRiskFailedStr,
        "Password Policy is missing: policy state set to On",
    )
    TestResult("MS.AAD.2.4v1", Output, Expected, false) == true
}

test_PasswordSignInRisk_NoLicense_Incorrect if {
    Output := aad.tests with input.conditional_access_policies as [SignInRiskPassword]
                        with input.service_plans as [ServicePlans[0]]

    TestResult("MS.AAD.2.4v1", Output, SignInRiskNoLicenseStr, false) == true
}

# Users and groups are compared by object ID first, group membership is only used for the IDs that do not match
SignInRiskUserB := "5f1d6d6e-0b8e-4f0b-9a52-1d1c7c3f0a01"

SignInRiskUserC := "5f1d6d6e-0b8e-4f0b-9a52-1d1c7c3f0a02"

SignInRiskUserD := "5f1d6d6e-0b8e-4f0b-9a52-1d1c7c3f0a03"

SignInRiskPasswordlessExcluding(Users, Groups) := json.patch(SignInRiskPasswordless, [
    {"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": Users},
    {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": Groups}
])

SignInRiskPasswordTargeting(Users, Groups) := json.patch(SignInRiskPassword, [
    {"op": "replace", "path": "Conditions/Users/IncludeUsers", "value": Users},
    {"op": "replace", "path": "Conditions/Users/IncludeGroups", "value": Groups}
])

SignInRiskConfig(Users, Groups) := {
    "CapExclusions": {"Users": Users, "Groups": Groups, "Applications": [], "GuestUserTypes": []}
}

SignInRiskMembershipNotTargetedStr(Ids) := SignInRiskNotTargetedStr(
    "1 conditional access policy(s) found that meet(s) all requirements:<br/>Password Policy",
    Ids
)

# Reported when users or groups are covered through group membership instead of matching IDs
SignInRiskMembershipNote(Ids) := concat(" ", [
    "The following user(s) or group(s) excluded from the MS.AAD.2.3v2 policy are covered through group membership",
    $"rather than matching object IDs: {Ids}.",
    "For ease of governance, exclude and target the same users and groups in both policies."
])

SignInRiskMembershipPassedStr(Ids) := concat(" ", [
    "1 conditional access policy(s) found that meet(s) all requirements:<br/>Password Policy.",
    SignInRiskMembershipNote(Ids),
    "<a href='#caps'>View all CA policies</a>"
])

# A user excluded from the MS.AAD.2.3v2 policy is a member of a group targeted by this control
test_PasswordSignInRisk_ExcludedUserInTargetedGroup_Correct if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([SignInRiskUserB], [])
    PasswordCAP := SignInRiskPasswordTargeting([], [SignInRiskGroupA])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {SignInRiskGroupA: [SignInRiskUserB, SignInRiskUserC]}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([SignInRiskUserB], [])

    TestResult("MS.AAD.2.3v2", Output, SignInRiskPassedStr("Test Policy"), true) == true
    TestResult("MS.AAD.2.4v1", Output, SignInRiskMembershipPassedStr(SignInRiskUserB), true) == true
}

# A group excluded from the MS.AAD.2.3v2 policy has all of its members targeted individually
test_PasswordSignInRisk_ExcludedGroupMembersTargetedIndividually_Correct if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([], [SignInRiskGroupB])
    PasswordCAP := SignInRiskPasswordTargeting([SignInRiskUserB, SignInRiskUserC], [])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {SignInRiskGroupB: [SignInRiskUserB, SignInRiskUserC]}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([], [SignInRiskGroupB])

    TestResult("MS.AAD.2.4v1", Output, SignInRiskMembershipPassedStr(SignInRiskGroupB), true) == true
}

# A group excluded from the MS.AAD.2.3v2 policy has its members targeted through another group
test_PasswordSignInRisk_ExcludedGroupMembersInTargetedGroup_Correct if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([], [SignInRiskGroupB])
    PasswordCAP := SignInRiskPasswordTargeting([], [SignInRiskGroupA])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {
                            SignInRiskGroupA: [SignInRiskUserB, SignInRiskUserC, SignInRiskUserD],
                            SignInRiskGroupB: [SignInRiskUserB, SignInRiskUserC]
                        }
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([], [SignInRiskGroupB])

    TestResult("MS.AAD.2.4v1", Output, SignInRiskMembershipPassedStr(SignInRiskGroupB), true) == true
}

# Members that are intentionally excluded from this control are not required to be targeted
test_PasswordSignInRisk_ExcludedGroupMemberExcludedFromThisControl_Correct if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([], [SignInRiskGroupB])
    PasswordCAP := json.patch(SignInRiskPasswordTargeting([SignInRiskUserB], []),
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserC]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {SignInRiskGroupB: [SignInRiskUserB, SignInRiskUserC]}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([], [SignInRiskGroupB])
                        with input.scuba_config.Aad["MS.AAD.2.4v1"] as SignInRiskConfig([SignInRiskUserC], [])

    TestResult("MS.AAD.2.4v1", Output, SignInRiskMembershipPassedStr(SignInRiskGroupB), true) == true
}

# The note about membership coverage is also shown when other users are not targeted
test_PasswordSignInRisk_MembershipCoverageWithUntargetedUser_Incorrect if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([SignInRiskUserB, SignInRiskUserC], [])
    PasswordCAP := SignInRiskPasswordTargeting([], [SignInRiskGroupA])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {SignInRiskGroupA: [SignInRiskUserB]}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([SignInRiskUserB, SignInRiskUserC], [])

    ReportDetailStr := concat(" ", [
        $"1 conditional access policy(s) found that meet(s) all requirements:<br/>Password Policy. {SignInRiskNotTargetedMsg}: {SignInRiskUserC}.",
        SignInRiskMembershipNote(SignInRiskUserB),
        "<a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.4v1", Output, ReportDetailStr, false) == true
}

# A user excluded from both policies by ID, or a group targeted by ID, does not need the note
test_PasswordSignInRisk_NoMembershipNoteWhenIDsMatch_Correct if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([SignInRiskUserB], [SignInRiskGroupB])
    PasswordCAP := json.patch(SignInRiskPasswordTargeting([], [SignInRiskGroupB]),
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [SignInRiskUserB]}])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {SignInRiskGroupB: [SignInRiskUserC]}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([SignInRiskUserB], [SignInRiskGroupB])
                        with input.scuba_config.Aad["MS.AAD.2.4v1"] as SignInRiskConfig([SignInRiskUserB], [])

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

# A group without members does not affect any user
test_PasswordSignInRisk_ExcludedGroupWithoutMembers_Correct if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([], [SignInRiskGroupB])
    PasswordCAP := SignInRiskPasswordTargeting([], [SignInRiskGroupA])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {SignInRiskGroupA: [SignInRiskUserB], SignInRiskGroupB: []}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([], [SignInRiskGroupB])

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

# The group is targeted by ID so its membership is not needed
test_PasswordSignInRisk_ExcludedGroupMatchesByID_Correct if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([], [SignInRiskGroupB])
    PasswordCAP := SignInRiskPasswordTargeting([], [SignInRiskGroupB])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([], [SignInRiskGroupB])

    TestResult("MS.AAD.2.4v1", Output, SignInRiskPassedStr("Password Policy"), true) == true
}

# The user is not a member of any group targeted by this control
test_PasswordSignInRisk_ExcludedUserNotInTargetedGroup_Incorrect if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([SignInRiskUserB], [])
    PasswordCAP := SignInRiskPasswordTargeting([], [SignInRiskGroupA])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {SignInRiskGroupA: [SignInRiskUserC]}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([SignInRiskUserB], [])

    TestResult("MS.AAD.2.4v1", Output, SignInRiskMembershipNotTargetedStr(SignInRiskUserB), false) == true
}

# Only some members of the excluded group are targeted, the members that are not targeted are listed
test_PasswordSignInRisk_ExcludedGroupPartiallyTargeted_Incorrect if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([], [SignInRiskGroupB])
    PasswordCAP := SignInRiskPasswordTargeting([SignInRiskUserB], [])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {SignInRiskGroupB: [SignInRiskUserB, SignInRiskUserC, SignInRiskUserD]}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([], [SignInRiskGroupB])

    ReportDetailStr := SignInRiskMembershipNotTargetedStr(
        $"{SignInRiskGroupB} (members not targeted: {SignInRiskUserC}, {SignInRiskUserD})"
    )
    TestResult("MS.AAD.2.4v1", Output, ReportDetailStr, false) == true
}

# Users and groups that are not targeted are all listed
test_PasswordSignInRisk_ExcludedUserAndGroupNotTargeted_Incorrect if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([SignInRiskUserC], [SignInRiskGroupB])
    PasswordCAP := SignInRiskPasswordTargeting([SignInRiskUserB], [])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {SignInRiskGroupB: [SignInRiskUserB, SignInRiskUserD]}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([SignInRiskUserC], [SignInRiskGroupB])

    ReportDetailStr := SignInRiskMembershipNotTargetedStr(
        $"{SignInRiskUserC}, {SignInRiskGroupB} (members not targeted: {SignInRiskUserD})"
    )
    TestResult("MS.AAD.2.4v1", Output, ReportDetailStr, false) == true
}

# The members of the excluded group could not be read so they are not assumed to be targeted
test_PasswordSignInRisk_ExcludedGroupMembersUnreadable_Incorrect if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([], [SignInRiskGroupB])
    PasswordCAP := SignInRiskPasswordTargeting([SignInRiskUserB], [])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([], [SignInRiskGroupB])

    ReportDetailStr := SignInRiskNotTargetedUnreadStr(
        "1 conditional access policy(s) found that meet(s) all requirements:<br/>Password Policy",
        SignInRiskGroupB,
        SignInRiskGroupB
    )
    TestResult("MS.AAD.2.4v1", Output, ReportDetailStr, false) == true
}

# The members of the targeted group could not be read so the excluded user is not assumed to be in it
test_PasswordSignInRisk_TargetedGroupMembersUnreadable_Incorrect if {
    PasswordlessCAP := SignInRiskPasswordlessExcluding([SignInRiskUserB], [])
    PasswordCAP := SignInRiskPasswordTargeting([], [SignInRiskGroupA])

    Output := aad.tests with input.conditional_access_policies as [PasswordlessCAP, PasswordCAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {}
                        with input.scuba_config.Aad["MS.AAD.2.3v2"] as SignInRiskConfig([SignInRiskUserB], [])

    ReportDetailStr := SignInRiskNotTargetedUnreadStr(
        "1 conditional access policy(s) found that meet(s) all requirements:<br/>Password Policy",
        SignInRiskUserB,
        SignInRiskGroupA
    )
    TestResult("MS.AAD.2.4v1", Output, ReportDetailStr, false) == true
}
#--

#
# Policy MS.AAD.2.5v1
#--
ExemptUser := "49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"

ExemptGroup := "49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"

# Policy that requires risk remediation with an MFA authentication strength for all users
MFAUserRiskPolicy := json.patch(UserRiskPolicy, [
    {"op": "add", "path": "GrantControls/AuthenticationStrength", "value": BuiltinMultifactorAuthenticationAuthStrength}
])

# Policy that targets only the given users
MFAUserRiskPolicyForUsers(users) := json.patch(MFAUserRiskPolicy, [
    {"op": "add", "path": "Conditions/Users/IncludeUsers", "value": users}
])

NotApplicableDetails := concat(" ", [
    "This policy is only applicable if users or groups are exempted from MS.AAD.2.1v2",
    "in the configuration file without also being exempted from MS.AAD.2.5v1. See %v for more info"
])

MFAUncoveredDetails(ids) := concat("", [
    "1 conditional access policy(s) found that meet(s) all requirements:<br/>Test Policy. ",
    "The following user(s) or group(s) are exempted from MS.AAD.2.1v2 but not targeted by a policy that meets this requirement: ",
    $"{ids}. <a href='#caps'>View all CA policies</a>"
])

MFAUncoveredUnreadDetails(ids) := concat("", [
    "1 conditional access policy(s) found that meet(s) all requirements:<br/>Test Policy. ",
    "The following user(s) or group(s) are exempted from MS.AAD.2.1v2 but not targeted by a policy that meets this requirement: ",
    $"{ids}. Group membership could not be read for {ids}, so those groups are only matched by object ID. ",
    "<a href='#caps'>View all CA policies</a>"
])

MFAMembershipDetails(ids) := concat("", [
    "1 conditional access policy(s) found that meet(s) all requirements:<br/>Test Policy. ",
    "The following user(s) or group(s) exempted from MS.AAD.2.1v2 are covered through group membership ",
    $"rather than matching object IDs: {ids}. ",
    "For ease of governance, exclude and target the same users and groups in both policies. ",
    "<a href='#caps'>View all CA policies</a>"
])

MFATargetGroup := "7a0c2b9e-3d41-4e7a-8f52-0c6b1d9e4a10"

MFAMemberA := "7a0c2b9e-3d41-4e7a-8f52-0c6b1d9e4a11"

MFAMemberB := "7a0c2b9e-3d41-4e7a-8f52-0c6b1d9e4a12"

MFAOtherUser := "7a0c2b9e-3d41-4e7a-8f52-0c6b1d9e4a13"

# Policy that targets only the given groups
MFAUserRiskPolicyForGroups(groups) := json.patch(MFAUserRiskPolicyForUsers([]), [
    {"op": "add", "path": "Conditions/Users/IncludeGroups", "value": groups}
])
test_NotApplicableNoExemptions_Correct if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.5v1", Output, CheckedSkippedDetails("MS.AAD.2.5v1", NotApplicableDetails), true) == true
}

test_NotApplicableEmptyExemptions_Correct if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig

    TestResult("MS.AAD.2.5v1", Output, CheckedSkippedDetails("MS.AAD.2.5v1", NotApplicableDetails), true) == true
}

test_AllUsersMFA_Correct if {
    Output := aad.tests with input.conditional_access_policies as [MFAUserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

test_ExemptUserTargeted_Correct if {
    CAP := MFAUserRiskPolicyForUsers([ExemptUser])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

test_ExemptGroupTargeted_Correct if {
    CAP := json.patch(MFAUserRiskPolicyForUsers([]),
                [{"op": "add", "path": "Conditions/Users/IncludeGroups", "value": [ExemptGroup]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as [ExemptGroup]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

# Guest and external user types exempted from MS.AAD.2.1v2 do not require MFA coverage;
# they are covered by MS.AAD.2.6v1 instead
test_ExemptGuestTypesNoMFACoverageRequired_NotApplicable if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.GuestUserTypes as ["b2bCollaborationGuest"]

    TestResult("MS.AAD.2.5v1", Output, CheckedSkippedDetails("MS.AAD.2.5v1", NotApplicableDetails), true) == true
}

test_NoMFAPolicy_Incorrect if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: MFA authentication strength",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

test_ExemptUserNotTargeted_Incorrect if {
    CAP := MFAUserRiskPolicyForUsers(["65fea286-22d3-42f9-b4ca-93a6f75817d4"])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, MFAUncoveredDetails(ExemptUser), false) == true
}

test_ExemptGroupNotTargeted_Incorrect if {
    CAP := MFAUserRiskPolicyForUsers([ExemptUser])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as [ExemptGroup]

    TestResult("MS.AAD.2.5v1", Output, MFAUncoveredUnreadDetails(ExemptGroup), false) == true
}

# A user exempted from MS.AAD.2.1v2 who is excluded from the MFA policy without being approved
# under MS.AAD.2.5v1 is an uncovered gap
test_ExemptUserExcluded_Incorrect if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [ExemptUser]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NearMissDetails("user exclusions"), false) == true
}

# Approved gap: a user exempted from both MS.AAD.2.1v2 and MS.AAD.2.5v1 needs no MFA coverage
test_ExemptUserApprovedInBoth_NotApplicable if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]
                        with input.scuba_config.Aad["MS.AAD.2.5v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.5v1"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, CheckedSkippedDetails("MS.AAD.2.5v1", NotApplicableDetails), true) == true
}

test_ExemptUserApprovedInBothAndExcluded_NotApplicable if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [ExemptUser]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]
                        with input.scuba_config.Aad["MS.AAD.2.5v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.5v1"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, CheckedSkippedDetails("MS.AAD.2.5v1", NotApplicableDetails), true) == true
}

test_ExemptGroupApprovedInBoth_NotApplicable if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as [ExemptGroup]
                        with input.scuba_config.Aad["MS.AAD.2.5v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.5v1"].CapExclusions.Groups as [ExemptGroup]

    TestResult("MS.AAD.2.5v1", Output, CheckedSkippedDetails("MS.AAD.2.5v1", NotApplicableDetails), true) == true
}

# Only the principals exempted from MS.AAD.2.1v2 and not approved under MS.AAD.2.5v1 need MFA coverage
test_OneApprovedOneCovered_Correct if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [ExemptUser]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser, "65fea286-22d3-42f9-b4ca-93a6f75817d4"]
                        with input.scuba_config.Aad["MS.AAD.2.5v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.5v1"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

test_OneApprovedOtherNotTargeted_Incorrect if {
    CAP := json.patch(MFAUserRiskPolicyForUsers([ExemptUser]),
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": []}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser, "65fea286-22d3-42f9-b4ca-93a6f75817d4"]
                        with input.scuba_config.Aad["MS.AAD.2.5v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.5v1"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, MFAUncoveredDetails("65fea286-22d3-42f9-b4ca-93a6f75817d4"), false) == true
}

# Approved under MS.AAD.2.5v1 only (not exempted from MS.AAD.2.1v2): behaves as a normal exclusion
test_ApprovedInSecondaryOnly_NotApplicable if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.5v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.5v1"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, CheckedSkippedDetails("MS.AAD.2.5v1", NotApplicableDetails), true) == true
}

test_OtherUserExclusionNoExempt_Incorrect if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NearMissDetails("user exclusions"), false) == true
}

test_OtherUserExclusionExempt_Correct if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]
                        with input.scuba_config.Aad["MS.AAD.2.5v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.5v1"].CapExclusions.Users as ["65fea286-22d3-42f9-b4ca-93a6f75817d4"]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

test_GroupExclusionNoExempt_Incorrect_V3 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NearMissDetails("group exclusions"), false) == true
}

test_GroupExclusionExempt_Correct if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]
                        with input.scuba_config.Aad["MS.AAD.2.5v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.5v1"].CapExclusions.Groups as ["65fea286-22d3-42f9-b4ca-93a6f75817d4"]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

test_AppExclusionNoExempt_Incorrect_V3 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Applications/ExcludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NearMissDetails("app exclusions"), false) == true
}

test_AppExclusionExempt_Correct if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Applications/ExcludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]
                        with input.scuba_config.Aad["MS.AAD.2.5v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.5v1"].CapExclusions.Applications as ["Office365"]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

# The external guest user types must be excluded from the MFA policy when it includes all users,
# and never need a config exemption
test_ExternalGuestsExcludedNoExempt_Correct_V4 if {
    Output := aad.tests with input.conditional_access_policies as [MFAUserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

test_ExternalGuestsNotExcludedAllUsers_Incorrect if {
    CAP := json.patch(MFAUserRiskPolicy, [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: external guest users excluded",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

# The guest exclusion is only available when all users are included
test_ExternalGuestsNotExcludedSpecificUsers_Correct if {
    CAP := json.patch(MFAUserRiskPolicyForUsers([ExemptUser]),
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

test_LocalGuestExclusionNoExempt_Incorrect_V4 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers",
                "value": {
                    "GuestOrExternalUserTypes": ExternalAndLocalGuestTypes,
                    "ExternalTenants": {"MembershipKind": "all"}
                }}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NearMissDetails("guest exclusions"), false) == true
}

# The MFA policy must allow methods that are not phishing-resistant
test_PhishingResistantStrengthOnly_Incorrect if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: MFA authentication strength",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

test_NoAuthenticationStrength_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "GrantControls/AuthenticationStrength", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: MFA authentication strength",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

test_BlockBuiltInControl_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "GrantControls/BuiltInControls", "value": ["block"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: require risk remediation grant",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

test_OperatorOr_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "GrantControls/Operator", "value": "OR"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: AND between grant controls",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

test_SignInRiskLevelsSet_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: no sign-in risk levels",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

test_SignInFrequencyTimeBased_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "SessionControls/SignInFrequency/FrequencyInterval", "value": "timeBased"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: sign-in frequency set to every time",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

test_IncludeApplications_Incorrect_V3 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Applications/IncludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: all cloud apps included",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

test_State_Incorrect_V3 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: policy state set to On",
    )
    TestResult("MS.AAD.2.5v1", Output, Expected, false) == true
}

test_ServicePlans_Incorrect_V2 if {
    Output := aad.tests with input.conditional_access_policies as [MFAUserRiskPolicy]
                        with input.service_plans as [ServicePlans[0]]
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    ReportDetailStr := concat("", [
        "**NOTE: Your tenant does not have a Microsoft Entra ID P2 license, which is required for this feature**.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.5v1", Output, ReportDetailStr, false) == true
}

# Group membership: an exempted user who is a member of a group targeted by the MFA policy is covered
test_ExemptUserInTargetedGroup_Correct if {
    CAP := MFAUserRiskPolicyForGroups([MFATargetGroup])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {MFATargetGroup: [ExemptUser, MFAOtherUser]}
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, MFAMembershipDetails(ExemptUser), true) == true
}

test_ExemptUserNotInTargetedGroup_Incorrect if {
    CAP := MFAUserRiskPolicyForGroups([MFATargetGroup])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {MFATargetGroup: [MFAOtherUser]}
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, MFAUncoveredDetails(ExemptUser), false) == true
}

# An exempted group is covered when every member is targeted, either individually or through a group
test_ExemptGroupMembersTargeted_Correct if {
    CAP := json.patch(MFAUserRiskPolicyForUsers([MFAMemberA]),
                [{"op": "add", "path": "Conditions/Users/IncludeGroups", "value": [MFATargetGroup]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {ExemptGroup: [MFAMemberA, MFAMemberB], MFATargetGroup: [MFAMemberB]}
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as [ExemptGroup]

    TestResult("MS.AAD.2.5v1", Output, MFAMembershipDetails(ExemptGroup), true) == true
}

test_ExemptGroupMembersPartlyTargeted_Incorrect if {
    CAP := MFAUserRiskPolicyForUsers([MFAMemberA])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {ExemptGroup: [MFAMemberA, MFAMemberB]}
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as [ExemptGroup]

    TestResult("MS.AAD.2.5v1", Output,
        MFAUncoveredDetails($"{ExemptGroup} (members not targeted: {MFAMemberB})"), false) == true
}

# A group with no members affects nobody so it is covered
test_ExemptGroupEmpty_Correct if {
    CAP := MFAUserRiskPolicyForUsers([MFAMemberA])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.group_members as {ExemptGroup: []}
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as [ExemptGroup]

    TestResult("MS.AAD.2.5v1", Output, MeetsRequirementsDetails, true) == true
}

# Exempted principals can be covered by different policies
test_ExemptPrincipalsCoveredByDifferentPolicies_Correct if {
    CAPUser := MFAUserRiskPolicyForUsers([ExemptUser])
    CAPGroup := json.patch(MFAUserRiskPolicyForGroups([ExemptGroup]),
                [{"op": "add", "path": "DisplayName", "value": "Test Policy 2"}])

    Output := aad.tests with input.conditional_access_policies as [CAPUser, CAPGroup]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as [ExemptGroup]

    [Test | some Test in Output; Test.PolicyId == "MS.AAD.2.5v1"][0].RequirementMet == true
}
#--

#
# Policy MS.AAD.2.6v1
#--
# Policy that blocks all external guest user types at high and medium user risk
GuestBlockPolicy := json.patch(ConditionalAccessPolicies, [
    {"op": "add", "path": "Conditions/UserRiskLevels", "value": ["high", "medium"]},
    {"op": "add", "path": "Conditions/SignInRiskLevels", "value": []},
    {"op": "add", "path": "Conditions/Users/IncludeUsers", "value": []},
    {"op": "add", "path": "Conditions/Users/IncludeGuestsOrExternalUsers", "value": {
        "GuestOrExternalUserTypes": ExternalGuestTypes,
        "ExternalTenants": {"MembershipKind": "all"}
    }}
])

test_GuestBlock_Correct if {
    Output := aad.tests with input.conditional_access_policies as [GuestBlockPolicy]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, MeetsRequirementsDetails, true) == true
}

# Local guest users can remediate risk, so the block policy does not need to include them but may
test_GuestBlockIncludesLocalGuests_Correct if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "Conditions/Users/IncludeGuestsOrExternalUsers/GuestOrExternalUserTypes",
        "value": ExternalAndLocalGuestTypes}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, MeetsRequirementsDetails, true) == true
}

test_GuestBlockAllUsers_Correct if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "Conditions/Users/IncludeUsers", "value": ["All"]},
        {"op": "remove", "path": "Conditions/Users/IncludeGuestsOrExternalUsers"}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, MeetsRequirementsDetails, true) == true
}

test_GuestBlockNoGuestsTargeted_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "remove", "path": "Conditions/Users/IncludeGuestsOrExternalUsers"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: all external guest users included",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

test_GuestBlockMissingGuestType_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "Conditions/Users/IncludeGuestsOrExternalUsers/GuestOrExternalUserTypes",
        "value": "b2bCollaborationGuest,b2bCollaborationMember,b2bDirectConnectUser,otherExternalUser"}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: all external guest users included",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

# Guests from only selected external organizations leave other organizations uncovered
test_GuestBlockEnumeratedTenants_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "Conditions/Users/IncludeGuestsOrExternalUsers/ExternalTenants", "value": {
            "MembershipKind": "enumerated",
            "Members": ["11111111-1111-1111-1111-111111111111"]
        }}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: all external guest users included",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

# Both risk levels must be selected in the same policy, as in MS.AAD.2.1v2
test_GuestBlockHighOnly_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: medium user risk level",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

test_GuestBlockMediumOnly_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["medium"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: high user risk level",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

test_GuestBlockRiskRemediation_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "GrantControls/BuiltInControls", "value": ["riskRemediation"]}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: block access grant",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

test_GuestBlockSignInRiskSet_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: no sign-in risk levels",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

test_GuestBlockIncludeApplications_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "Conditions/Applications/IncludeApplications", "value": ["Office365"]}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: all cloud apps included",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

test_GuestBlockExcludeRoles_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "Conditions/Users/ExcludeRoles", "value": ["62e90394-69f5-4237-9190-012177145e10"]}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: no excluded directory roles",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

test_GuestBlockState_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    Expected := NearMiss(
        NoPolicyDetails,
        "Test Policy is missing: policy state set to On",
    )
    TestResult("MS.AAD.2.6v1", Output, Expected, false) == true
}

test_GuestBlockUserExclusionNoExempt_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [ExemptUser]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, NearMissDetails("user exclusions"), false) == true
}

test_GuestBlockUserExclusionExempt_Correct if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": [ExemptUser]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.6v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.6v1"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.6v1", Output, MeetsRequirementsDetails, true) == true
}

test_GuestBlockServicePlans_Incorrect if {
    Output := aad.tests with input.conditional_access_policies as [GuestBlockPolicy]
                        with input.service_plans as [ServicePlans[0]]

    ReportDetailStr := concat("", [
        "**NOTE: Your tenant does not have a Microsoft Entra ID P2 license, which is required for this feature**.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.6v1", Output, ReportDetailStr, false) == true
}
#--

#
# License coverage warning for the user risk and sign-in risk controls
#--
# The user risk and sign-in risk policies only evaluate users that have a Microsoft Entra ID P2 license
P2CoverageNoteStr(Licensed, Total) := concat(" ", [
    $"**NOTE: Only {Licensed} of {Total} enabled member users are assigned a license",
    "that includes Microsoft Entra ID P2. Users without a P2 license are not evaluated by user risk or sign-in risk",
    "policies and remain unprotected regardless of this result.",
    "Assign P2 licenses to all users who should be protected**"
])

WithP2CoverageNote(Details, Licensed, Total) := replace(
    Details, ". <a href='#caps'>", $". {P2CoverageNoteStr(Licensed, Total)}. <a href='#caps'>")

test_P2CoverageGap_UserRisk_Warns if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.p2_license_coverage as {"EnabledMemberUsers": 28, "P2LicensedEnabledMemberUsers": 12}

    # The warning does not change whether the requirement is met
    TestResult("MS.AAD.2.1v2", Output, WithP2CoverageNote(MeetsRequirementsDetails, 12, 28), true) == true
}

test_P2CoverageGap_UserRiskNotMet_Warns if {
    Output := aad.tests with input.conditional_access_policies as [ConditionalAccessPolicies]
                        with input.service_plans as ServicePlans
                        with input.p2_license_coverage as {"EnabledMemberUsers": 28, "P2LicensedEnabledMemberUsers": 0}

    Expected := NearMiss(
        WithP2CoverageNote(NoPolicyDetails, 0, 28),
        concat("", [
            "Test Policy is missing: external guest users excluded, medium user risk level, require risk ",
            "remediation grant, AND between grant controls, no sign-in risk levels, sign-in frequency set to ",
            "every time",
        ]),
    )
    TestResult("MS.AAD.2.1v2", Output, Expected, false) == true
}

test_P2CoverageGap_SignInRisk_Warns if {
    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless]
                        with input.service_plans as ServicePlans
                        with input.p2_license_coverage as {"EnabledMemberUsers": 28, "P2LicensedEnabledMemberUsers": 12}

    TestResult("MS.AAD.2.3v2", Output, WithP2CoverageNote(SignInRiskPassedStr("Test Policy"), 12, 28), true) == true
}

test_P2CoverageGap_PasswordSignInRisk_Warns if {
    Output := aad.tests with input.conditional_access_policies as [SignInRiskPasswordless]
                        with input.service_plans as ServicePlans
                        with input.p2_license_coverage as {"EnabledMemberUsers": 28, "P2LicensedEnabledMemberUsers": 12}

    TestResult("MS.AAD.2.4v1", Output, WithP2CoverageNote(SignInRiskNotRequiredStr, 12, 28), true) == true
}

test_P2CoverageGap_MFAUserRisk_Warns if {
    Output := aad.tests with input.conditional_access_policies as [MFAUserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]
                        with input.p2_license_coverage as {"EnabledMemberUsers": 28, "P2LicensedEnabledMemberUsers": 12}

    TestResult("MS.AAD.2.5v1", Output, WithP2CoverageNote(MeetsRequirementsDetails, 12, 28), true) == true
}

test_P2CoverageGap_GuestBlock_Warns if {
    Output := aad.tests with input.conditional_access_policies as [GuestBlockPolicy]
                        with input.service_plans as ServicePlans
                        with input.p2_license_coverage as {"EnabledMemberUsers": 28, "P2LicensedEnabledMemberUsers": 12}

    TestResult("MS.AAD.2.6v1", Output, WithP2CoverageNote(MeetsRequirementsDetails, 12, 28), true) == true
}

# Not applicable results have nothing to protect, so they are not annotated
test_P2CoverageGap_MFANotApplicable_NoWarning if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.p2_license_coverage as {"EnabledMemberUsers": 28, "P2LicensedEnabledMemberUsers": 12}

    TestResult("MS.AAD.2.5v1", Output, CheckedSkippedDetails("MS.AAD.2.5v1", NotApplicableDetails), true) == true
}

test_P2CoverageFull_NoWarning if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.p2_license_coverage as {"EnabledMemberUsers": 28, "P2LicensedEnabledMemberUsers": 28}

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

# The provider exports -1 when the counts could not be read
test_P2CoverageUnknown_NoWarning if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.p2_license_coverage as {"EnabledMemberUsers": -1, "P2LicensedEnabledMemberUsers": -1}

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

test_P2CoverageNoEnabledMembers_NoWarning if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as ServicePlans
                        with input.p2_license_coverage as {"EnabledMemberUsers": 0, "P2LicensedEnabledMemberUsers": 0}

    TestResult("MS.AAD.2.1v2", Output, MeetsRequirementsDetails, true) == true
}

# Without a P2 license the existing license warning already explains the gap
test_P2CoverageGap_NoP2License_OnlyLicenseWarning if {
    Output := aad.tests with input.conditional_access_policies as [UserRiskPolicy]
                        with input.service_plans as [ServicePlans[0]]
                        with input.p2_license_coverage as {"EnabledMemberUsers": 28, "P2LicensedEnabledMemberUsers": 0}

    ReportDetailStr := concat("", [
        "**NOTE: Your tenant does not have a Microsoft Entra ID P2 license, which is required for this feature**.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.1v2", Output, ReportDetailStr, false) == true
}


#
# Near misses for related policies that do not meet every requirement
#--

# The scenario from the issue: all users, high user risk only, block access
test_NearMiss_ListsEveryMissingRequirement if {
    CAP := json.patch(ConditionalAccessPolicies, [
        {"op": "replace", "path": "Conditions/UserRiskLevels", "value": ["high"]},
        {"op": "replace", "path": "Conditions/SignInRiskLevels", "value": []},
        {"op": "replace", "path": "Conditions/Users/ExcludeGroups", "value": ["emergency-access"]}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, NearMiss(NoPolicyDetails, concat("", [
        "Test Policy is missing: medium user risk level ",
        "(group exclusions also not in the config file)"
    ])), false) == true
}

# A policy without a risk condition is not related to the risk controls
test_NearMiss_UnrelatedPolicyNotListed if {
    CAP := json.patch(ConditionalAccessPolicies, [
        {"op": "replace", "path": "Conditions/UserRiskLevels", "value": []},
        {"op": "replace", "path": "Conditions/SignInRiskLevels", "value": null}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
}
