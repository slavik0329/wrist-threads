# Watch UX review

December 26, 2026 · Baseline `b7d42fe` · Apple Watch SE 3, 40 mm simulator

The watch scheme built successfully. These are fresh launches using the built-in demo screen routes. No live commands were sent. The review covers layout and source behavior. It does not measure physical Crown use, dictation quality, relay reliability or actual usage frequency.

| Inbox | Approval deck | Project picker |
|---|---|---|
| ![First pending row partly visible](inbox.png) | ![Command truncated at /etc/Ca](deck.png) | ![Three project choices](new.png) |
| Running | Composer | Completed |
| ![Live work beneath reply](running.png) | ![Mic and Stop](composer.png) | ![Reply beneath result](detail.png) |

## Correctness first

1. **Make approvals inspectable.** The demo command ends in `/etc/Caddyfile`. The deck shows `/etc/Ca…`. [Deck](../../Watch/PendingDeckView.swift#L161) and [detail](../../Watch/ThreadDetailView.swift#L415) cap text at two and four lines, omit the reason and option warnings, and can invent Allow or Decline. The [client](../../Shared/T3Client.swift#L307) also turns an unresolved runtime request into an approval, as does the deck on missing detail. Show full short commands and expandable long commands, expose warnings before action, and offer Refresh when the request cannot be identified. Test two commands differing only in their last argument, a missing turn item, and a restricted set of decisions.
2. **Collect the entire answer.** [Deck](../../Watch/PendingDeckView.swift#L154) and [detail](../../Watch/ThreadDetailView.swift#L448) take only the first question. Detail also sends a single option immediately for multi-select and has no free-text answer control. Share one form, keep one-tap single choices, and step through grouped questions with Back and Send on the last one. Verify one payload keyed by all question IDs, with arrays for multiple selections. Preserve answers on failure and reset on request change.
3. **Keep a failed reply editable.** [sendDraft](../../Watch/ThreadDetailView.swift#L575) clears the field before the relay succeeds. Keep text until acknowledgement, guard duplicate submissions and preserve newer edits. Test an unreachable phone and a delayed success. Avoid automatic retries when delivery is uncertain.

## Optional improvements over the next 90 days

Same current build and usage for all candidates. Values 1–2 mean occasional friction removed, 3–4 mean repeated savings across a core flow. Effort 1 is a small localized change including tests, review, rollout and maintenance. Probabilities estimate implementation effectiveness. Ranges reflect missing usage data. Ordered by midpoint, with overlapping ranges, so no usage-based winner is established.

| Idea | Expected benefit and evidence | Value | Probability | Effort | Fruit Score | Biggest ranking uncertainty |
|---|---|---:|---:|---:|---:|---|
| Review dictated follow-ups before Send | One opportunity to correct each transcript. The mic currently sends immediately, while New Thread allows review. Costs an extra tap for accurate transcripts. | 1–3 | 0.9 | 1 | 0.90–2.70 | How often users correct dictation versus prefer instant sending |
| Jump to Reply from thread actions | Two taps to bypass a long answer or live work card. Detail opens at the latest message and the composer follows the work card. Short demo replies benefit little. | 1–3 | 0.85 | 1.5 | 0.57–1.70 | How often people reply without reading to the end |
| Open Needs you from the complication | Skip the inbox scroll and row tap when launching to respond. The first pending row barely appears on 40 mm. Complication counts cover all machines, so handle stale counts and filters without changing the saved filter. | 1–4 | 0.75 | 3 | 0.25–1.00 | Share of launches from complications with actionable requests |

Before choosing among these, sample ordinary watch sessions for transcript corrections, scrolling solely to reach Reply, and launches from the complication to resolve requests. Count events only. No message or command content is needed.
