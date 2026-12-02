package aad_test
import rego.v1
import data.aad
import data.utils.report.NotCheckedDetails
import data.utils.report.CheckedSkippedDetails
import data.utils.key.TestResult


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

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_IncludeUsers_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/Users/IncludeUsers", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_BuiltInControls_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/BuiltInControls", "value": [""]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

# The previous block-based policy no longer satisfies the baseline
test_BlockBuiltInControl_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/BuiltInControls", "value": ["block"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_NoAuthenticationStrength_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/AuthenticationStrength", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

# The primary policy requires phishing-resistant MFA, general MFA strengths do not satisfy it
test_MFAAuthenticationStrength_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/AuthenticationStrength",
                "value": BuiltinMultifactorAuthenticationAuthStrength}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_MixedAuthenticationStrength_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/AuthenticationStrength/AllowedCombinations",
                "value": ["fido2", "password,microsoftAuthenticatorPush"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_OperatorOr_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "GrantControls/Operator", "value": "OR"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_NoOperator_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "remove", "path": "GrantControls/Operator"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_SignInRiskLevelsSet_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_SignInFrequencyNotEnabled_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "SessionControls/SignInFrequency/IsEnabled", "value": false}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_SignInFrequencyTimeBased_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "SessionControls/SignInFrequency/FrequencyInterval", "value": "timeBased"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_State_Incorrect_V1 if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_UserRiskLevelsMediumOnly_Incorrect if {
    CAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["medium"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
}

test_UserRiskLevelsSeparatePolicies_Incorrect if {
    HighCAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["high"]}])
    MediumCAP := json.patch(UserRiskPolicy,
                [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["medium"]}])

    Output := aad.tests with input.conditional_access_policies as [HighCAP, MediumCAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.1v2", Output, NoPolicyDetails, false) == true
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
# Policy MS.AAD.2.3v1
#--
test_NoExclusionsConditions_Correct_V2 if {
    Output := aad.tests with input.conditional_access_policies as [ConditionalAccessPolicies]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

test_NoExclusionsExemptUsers_Correct_V2 if {
    Output := aad.tests with input.conditional_access_policies as [ConditionalAccessPolicies]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

test_NoExclusionsExemptGroups_Correct_V2 if {
    Output := aad.tests with input.conditional_access_policies as [ConditionalAccessPolicies]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}
test_ApplicationExclusions_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Applications/ExcludeApplications",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans


    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " app exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

# User exclusions test
test_UserExclusionNoExempt_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " user exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_UserExclusionConditions_Correct_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

test_UserExclusionsNoExempt_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " user exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_UserExclusionsSingleExempt_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " user exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_MultiUserExclusionsConditions_Correct_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Users as [
                            "49b4dcdf-1f90-41a7c3609b425-9dd7-5e3",
                            "65fea286-22d3-42f9-b4ca-93a6f75817d4"
                        ]

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

# Group Exclusion tests
test_GroupExclusionNoExempt_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " group exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_GroupExclusionsConditions_Correct_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

test_GroupExclusionsNoExempt_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " group exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_GroupExclusionsSingleExempt_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " group exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_MultiGroupExclusionsConditions_Correct_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups",
                "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Groups as [
                            "49b4dcdf-1f90-41a5-9dd7-5e7c3609b423",
                            "65fea286-22d3-42f9-b4ca-93a6f75817d4"
                        ]

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

# User and group exclusions tests
test_UserGroupExclusionConditions_Correct_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

test_UserGroupExclusionNoExempt_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " user exclusions, group exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_UserGroupExclusionUserExemptOnly_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " group exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_UserGroupExclusionGroupExemptOnly_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Groups as ["49b4dcdf-1f90-41a5-9dd7-5e7c3609b423"]

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " user exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_UserGroupExclusionTooFewUserExempts_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers",
                "value": ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3", "65fea286-22d3-42f9-b4ca-93a6f75817d4"]},
                {"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["65fea286-22d3-42f9-b4ca-93a6f75817d4"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Users as ["49b4dcdf-1f90-41a7c3609b425-9dd7-5e3"]
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Groups as ["65fea286-22d3-42f9-b4ca-93a6f75817d4"]

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " user exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

# Other Conditions
test_Conditions_Correct if {
    Output := aad.tests with input.conditional_access_policies as [ConditionalAccessPolicies]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

test_IncludeApplications_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Applications/IncludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_IncludeUsers_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/IncludeUsers", "value": ["8bc7c6ee-39a2-42a5-a31b-f77fb51db652"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_ExcludeUsers_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeUsers", "value": ["8bc7c6ee-39a2-42a5-a31b-f77fb51db652"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " user exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_ExcludeGroups_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeGroups", "value": ["8bc7c6ee-39a2-42a5-a31b-f77fb51db652"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " group exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_ExcludeRoles_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeRoles", "value": ["8bc7c6ee-39a2-42a5-a31b-f77fb51db652"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_SignInRiskLevels_Incorrect if {
    CAP := json.patch(ConditionalAccessPolicies, [{"op": "add", "path": "Conditions/SignInRiskLevels", "value": [""]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_BuiltInControls_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies, [{"op": "add", "path": "GrantControls/BuiltInControls", "value": [""]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

test_State_Incorrect_V2 if {
    CAP := json.patch(ConditionalAccessPolicies, [{"op": "add", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <a href='#caps'>View all CA policies</a>"
    ])
    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
}

# tests for Application exclusions
test_AppExclusionConditions_Correct_V3 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Applications/ExcludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.Applications as ["Office365"]

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

# tests for guest user type exclusions
test_GuestUserTypeExclusionConditions_Correct_V3 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers",
                "value": {
                    "GuestOrExternalUserTypes": "b2bCollaborationGuest,internalGuest",
                    "ExternalTenants": {"MembershipKind": "all"}
                }}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.3v1"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.3v1"].CapExclusions.GuestUserTypes as [
                            "b2bCollaborationGuest",
                            "internalGuest"
                        ]

    ReportDetailStr := concat("", [
        "1 conditional access policy(s) found that meet(s) all requirements:",
        "<br/>Test Policy. <a href='#caps'>View all CA policies</a>"
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, true) == true
}

test_GuestUserTypeExclusionNoExempt_Incorrect_V3 if {
    CAP := json.patch(ConditionalAccessPolicies,
                [{"op": "add", "path": "Conditions/Users/ExcludeGuestsOrExternalUsers",
                "value": {
                    "GuestOrExternalUserTypes": "b2bCollaborationGuest",
                    "ExternalTenants": {"MembershipKind": "all"}
                }}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    ReportDetailStr := concat("", [
        "0 conditional access policy(s) found that meet(s) all requirements.",
        " <br/><br/><strong>Near miss: </strong> Test Policy would pass if ",
        "the config file is updated to include:",
        " guest exclusions. <a href='#caps'>View all CA policies</a>. ",
        "<a href=\"https://github.com/cisagov/ScubaGear/blob/main/docs/configuration/scubaconfiganalyzer.md\" ",
        "target=\"_blank\">Run the Start-SCuBAConfigAnalyzer cmdlet</a> ",
        "and import your ScubaResults JSON file to determine which specific exclusions to add to the configuration file."
    ])

    TestResult("MS.AAD.2.3v1", Output, ReportDetailStr, false) == true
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

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
}

test_ExemptUserNotTargeted_Incorrect if {
    CAP := MFAUserRiskPolicyForUsers(["65fea286-22d3-42f9-b4ca-93a6f75817d4"])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
}

test_ExemptGroupNotTargeted_Incorrect if {
    CAP := MFAUserRiskPolicyForUsers([ExemptUser])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Groups as [ExemptGroup]

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
}

test_NoAuthenticationStrength_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "GrantControls/AuthenticationStrength", "value": null}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
}

test_BlockBuiltInControl_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "GrantControls/BuiltInControls", "value": ["block"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
}

test_OperatorOr_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "GrantControls/Operator", "value": "OR"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
}

test_SignInRiskLevelsSet_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
}

test_SignInFrequencyTimeBased_Incorrect_V2 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "SessionControls/SignInFrequency/FrequencyInterval", "value": "timeBased"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
}

test_IncludeApplications_Incorrect_V3 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "Conditions/Applications/IncludeApplications", "value": ["Office365"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
}

test_State_Incorrect_V3 if {
    CAP := json.patch(MFAUserRiskPolicy,
                [{"op": "add", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans
                        with input.scuba_config.Aad["MS.AAD.2.1v2"] as ScubaConfig
                        with input.scuba_config.Aad["MS.AAD.2.1v2"].CapExclusions.Users as [ExemptUser]

    TestResult("MS.AAD.2.5v1", Output, NoPolicyDetails, false) == true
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
#--

#
# Policy MS.AAD.2.6v1
#--
# Policy that blocks all external guest user types at high user risk
GuestBlockPolicy := json.patch(ConditionalAccessPolicies, [
    {"op": "add", "path": "Conditions/UserRiskLevels", "value": ["high"]},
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

    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
}

test_GuestBlockMissingGuestType_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "Conditions/Users/IncludeGuestsOrExternalUsers/GuestOrExternalUserTypes",
        "value": "b2bCollaborationGuest,b2bCollaborationMember,b2bDirectConnectUser,otherExternalUser"}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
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

    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
}

# Medium user risk does not need to be targeted, but targeting it as well is accepted
test_GuestBlockHighAndMedium_Correct if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["high", "medium"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, MeetsRequirementsDetails, true) == true
}

test_GuestBlockMediumOnly_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "Conditions/UserRiskLevels", "value": ["medium"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
}

test_GuestBlockRiskRemediation_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "GrantControls/BuiltInControls", "value": ["riskRemediation"]}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
}

test_GuestBlockSignInRiskSet_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "Conditions/SignInRiskLevels", "value": ["high"]}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
}

test_GuestBlockIncludeApplications_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "Conditions/Applications/IncludeApplications", "value": ["Office365"]}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
}

test_GuestBlockExcludeRoles_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [
        {"op": "add", "path": "Conditions/Users/ExcludeRoles", "value": ["62e90394-69f5-4237-9190-012177145e10"]}
    ])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
}

test_GuestBlockState_Incorrect if {
    CAP := json.patch(GuestBlockPolicy, [{"op": "add", "path": "State", "value": "disabled"}])

    Output := aad.tests with input.conditional_access_policies as [CAP]
                        with input.service_plans as ServicePlans

    TestResult("MS.AAD.2.6v1", Output, NoPolicyDetails, false) == true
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
