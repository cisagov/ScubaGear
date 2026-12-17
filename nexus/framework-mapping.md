# Framework Mapping: ScubaGear Baselines

How to map ScubaGear (M365 SCuBA baseline) results to the frameworks Nexus clients care about. This is a **family-level starting point**; validate each mapping against the specific control text before it goes into a client report.

| SCuBA baseline area | NIST CSF 2.0 | NIST SP 800-171 / CMMC L2 | HIPAA Security Rule | SOC 2 (TSC) |
|---|---|---|---|---|
| **Entra ID (aad):** MFA, legacy auth, Conditional Access, privileged roles | PR.AA | 3.1 Access Control, 3.5 Identification & Authentication | §164.312(a) Access control, §164.312(d) Authentication | CC6.1–CC6.3 |
| **Exchange Online (exo):** SPF/DKIM/DMARC, forwarding, mailbox auditing | PR.DS, DE.CM | 3.13 System & Communications Protection, 3.3 Audit & Accountability | §164.312(e) Transmission security, §164.312(b) Audit controls | CC6.7, CC7.2 |
| **Defender:** anti-phishing, Safe Links/Attachments, alerting, DLP | PR.PS, DE.CM, DE.AE | 3.14 System & Information Integrity | §164.308(a)(5)(ii)(B) Protection from malicious software | CC6.8, CC7.2 |
| **SharePoint / OneDrive:** external sharing, link defaults | PR.DS, PR.AA | 3.1 Access Control (3.1.3 control CUI flow), 3.13 SC | §164.312(a) Access control | CC6.1, CC6.7 |
| **Teams:** external access, guest access, meeting controls | PR.AA, PR.DS | 3.1 Access Control | §164.312(a) Access control | CC6.1 |
| **Power Platform:** environment creation, DLP policies | PR.PS, PR.DS | 3.4 Configuration Management | §164.308(a)(1) Security management process | CC8.1 |
| **Audit logging** (across products) | DE.CM | 3.3 Audit & Accountability | §164.312(b) Audit controls | CC7.2–CC7.3 |

## Notes

- CMMC Level 2 practices align with NIST SP 800-171 requirements; cite the 800-171 requirement number in reports. For CUI, confirm whether the client is on a GCC High / government tenant. Commercial M365 alone may not meet their contractual obligations.
- Cyber-insurance questionnaires focus heavily on MFA, email security, and privileged access. The Entra ID and Exchange findings usually answer most of them.
- HIPAA is risk-based. Present findings as inputs to the client's risk analysis, not as pass/fail compliance.

## Framework versions and status (verified 2026-12-17)

Check these before every engagement; regulatory timelines move.

| Framework | Version to assess against | Status that matters for clients |
|---|---|---|
| NIST CSF | **2.0** (Feb 2024) | Adds the *Govern* function; CSF 1.1 category IDs no longer apply. |
| NIST SP 800-171 | **Rev 2** for CMMC; Rev 3 (May 2024) for awareness | CMMC Level 2 practices are defined by **Rev 2**. Use Rev 2 requirement numbers in CMMC reports even though Rev 3 is current. |
| CMMC | **2.0** (32 CFR 170; 48 CFR DFARS rule effective **Nov 10, 2025**) | **Phase 2 (Nov 10, 2026 C3PAO requirement) is suspended** as of July 13, 2026, with no announced end date. Level 2 self-assessments under Phase 1 still apply. Confirm current status before any engagement; the phase schedule after Phase 2 is also in question. |
| HIPAA Security Rule | 45 CFR 164 Subpart C (current rule) | The Jan 2025 proposed overhaul (mandatory MFA, encryption, asset inventory) is **not final**. The Fall 2026 Unified Agenda moved it to **long-term actions** with a July 2027 projected date, so the current rule stays in force. Recommend the proposed controls as best practice, but assess against the current rule. |
| SOC 2 | AICPA Trust Services Criteria (2017) with **revised points of focus (2022)** | Readiness only; the client's auditor decides. |

```mermaid
flowchart LR
    T[ScubaGear<br/>Microsoft 365] -->|raw findings| V[Nexus validation<br/>false positives, context]
    V -->|validated evidence| C[CISO Assistant<br/>risk register + assessments]
    C --> R[Client report<br/>framework-mapped, prioritized]
    C --> P[Remediation plan<br/>owners + dates]
    P -->|re-scan| T
```

## References

Sources are kept to roughly the last four years; re-verify the status column above at each engagement.

- Department of War CIO (2026). *CMMC Reform Memorandum* (suspension of Phase 2, July 13, 2026). <https://dowcio.war.gov/Portals/0/Documents/Library/CMMC-ReformMemo.pdf>
- Hunton Andrews Kurth (2026). *CMMC Phase 2 remains paused; what's next*. Reports the pause still in effect with no announced end date. <https://www.hunton.com/government-contracts-intelligence-briefing/cmmc-phase-2-remains-paused-whats-next>
- **CISA BOD 25-01** (Dec 2024) requires federal civilian agencies to deploy SCuBA secure configuration baselines for Microsoft 365 and Google Workspace and to report with ScubaGear / ScubaGoggles. Not binding on private clients, but it makes the baseline a defensible federal benchmark. <https://www.cisa.gov/news-events/directives/bod-25-01-implementing-secure-practices-cloud-services>
- NIST (2024). *The NIST Cybersecurity Framework (CSF) 2.0* (CSWP 29). <https://csrc.nist.gov/pubs/cswp/29/the-nist-cybersecurity-framework-csf-20/final>
- Ross, R., & Pillitteri, V. (2024). *Protecting controlled unclassified information in nonfederal systems and organizations* (NIST SP 800-171 Rev. 3). <https://csrc.nist.gov/pubs/sp/800/171/r3/final>
- Department of Defense (2025). *DFARS: Assessing contractor implementation of cybersecurity requirements* (CMMC 48 CFR final rule, effective Nov 10, 2025). Summary and phase dates: <https://www.cooley.com/news/insight/2025/2025-09-25-dod-releases-long-awaited-final-rule-implementing-cybersecurity-maturity-model-certification-contract-clause>
- Clark Hill (2026, July 13). *HHS Moves HIPAA Security Rule Overhaul to Long-Term Agenda*. Reports the Fall 2026 Unified Agenda placing the rule in long-term actions. <https://clarkhill.com/news-events/news/hipaa-security-rule-update-delayed-until-2027/>
- Fierce Healthcare (2026). *Feds push back HIPAA security rule overhaul to July 2027*. <https://www.fiercehealthcare.com/health-tech/feds-push-back-hipaa-security-rule-overhaul-july-2027>
- AICPA (2022). *2017 Trust Services Criteria (with revised points of focus, 2022)*. Overview: <https://www.barradvisory.com/resource/whats-new-with-soc-2/>
- Nelson, A., Rekhi, S., Souppaya, M., & Scarfone, K. (2025). *Incident response recommendations and considerations for cybersecurity risk management* (NIST SP 800-61r3). <https://csrc.nist.gov/pubs/sp/800/61/r3/final>
