# Strategy Review privacy and support

## What happens to a question

Opening a review, comparing plans, consulting evidence, typing into Ask and changing goals all work locally. Review starts with an empty field. It never reads the conversation in Ask. **Stay on device** uses deterministic measurements. **Use on-device model** explicitly requests a tool-free Apple model on supported systems. The original local commands, comparisons and manual controls remain available without Apple Intelligence.

Only an authorized build can offer **Send to Private Cloud Compute**. Send allows Apple’s system service to initialize and check availability, language support and quota. The question stays local during these checks. Near the daily limit you must choose **Continue once**. Sending discloses the exact question and the selected facts in the preview to Apple for that request. Any personal details you put in the question will be sent. Leave them out. A nickname removal option and checks for links, contact details, handles, pasted sets and one-line length cannot identify every personal detail. Even anonymous measurements can reveal strategy.

The preview includes a schema version, comparison kind, aliases in display order, reference alias, scope and relevant measured facts. A search comparison can include counts and two verified historical examples. The app keeps the alias map, roster identities, build IDs, targets, team names, imports, locks, saved copies, answers, preferences, weights and device identifiers out of the generated payload. The instructions are fixed. The model may select identifiers, request clarification or abstain. Only verified local data supplies visible text and actions.

Pokélytics keeps no review history. Closing, backgrounding or replacing the review, editing a comparison or invalidating its source discards the turn. The app does not persist the request, response or aliases in SwiftData, iCloud, logs, analytics, crash breadcrumbs or saved transcripts. Team copies and opted-in preferences follow their existing independent storage settings. Apple describes transient content processing and separately discusses limited operational metadata in [Apple Intelligence & Privacy](https://www.apple.com/legal/privacy/data/en/intelligence-engine/).

## Troubleshooting

| What you see | What to do |
|---|---|
| No cloud option | Use the local comparison. Ordinary builds, simulators, older systems and forced offline builds omit cloud access. Enabling team sync does not enable PCC. |
| Missing or ambiguous evidence | Pick the reference for costs and use the displayed A/B/C order. Name the exact move and measure. Shorten the question to at most four verifiable conditions and 480 UTF-8 bytes. Check which evidence the original draft supports. |
| A provisional or bounded comparison | Base typing supports defense. Known moves add confirmed coverage and roles. Complete sets can support default Speed and resolved pinned threats. Bounded results cover searched options only. Local eligibility does not replace separate Showdown validation. |
| No comparable searches | Complete an exact catalog finish search, change only one base-type cap to a tighter value, then refresh. Keep the same draft, pins, measures, slots, evidence and catalog. No new efficient rows means counts alone explain the result. |
| System not ready or locale unavailable | Review the device’s Apple Intelligence settings and return to manual controls. |
| Daily limit reached | Sending is disabled for that review. A reset date appears only when supplied. Open Apple’s suggestion only if you want to see the available options. |
| Offline, service unavailable or slow | Read the evidence or edit and preview a fresh request later. Preflight ends after eight seconds. Generation ends after twelve seconds. Waiting for your quota decision uses neither budget. There is no automatic retry. |
| Refusal or invalid answer | No partial answer or generated prose is shown. Edit the question or inspect local facts. A declined request is never automatically sent to another model. |
| Cancelled or expired | A sent request cannot be recalled. Late results are discarded. Reopen from a current search for a new review. |

## App Store privacy worksheet

These answers cover **the incremental review feature**. Assess the rest of the app, any independent sync settings, third-party code and the exact signed version separately before submission. Do not change existing answers for unrelated data flows. The default build has no PCC flow.

| App Store Connect question | Answer for this implementation |
|---|---|
| Data collected by the developer or a third-party partner from Strategy Review | None retained by the app or developer. Local computation adds no off-device data collection. In a PCC build, the optional question and selected gameplay facts are processed only to service the real-time request. |
| User content or gameplay data | The player explicitly sends these for app functionality in a PCC build. The developer receives no copy. Under Apple’s real-time processing definition, the transient content alone does not add a retained data type. |
| Linked to identity, used for tracking or advertising | No. There is no account linkage, advertising, cross-app tracking or model training by Pokélytics in this feature. |
| Identifiers, analytics or diagnostics added by the app | None. Apple’s operational metadata is addressed in its own disclosure. Do not promise zero network traffic or zero metadata. |

Verify the worksheet against the then-current [App Store privacy questions](https://developer.apple.com/app-store/app-privacy-details/) and [Apple’s processing disclosure](https://www.apple.com/legal/privacy/data/en/intelligence-engine/) before enabling the [managed capability](https://developer.apple.com/private-cloud-compute/). Reassess if the developer or any partner gains access beyond the real-time request. These are repository release notes. No App Store Connect or public policy changes have been submitted.

## Release status

The deployment floor remains iOS and iPadOS 17. Keep the local-only build available with `POKELYTICS_PCC=NO`. Use the [build checks and distribution instructions](Tools/Signing/README.md) and [evaluation runbook](Tools/ReviewEvaluation/README.md) together. The initial 39/40 template score leaves only one additional correct case possible. The proposed four-case improvement gate cannot pass on this corpus. Preserve the original results. Any future change to the launch criteria or corpus requires a separate decision. No user reviews need migration when PCC is disabled.
