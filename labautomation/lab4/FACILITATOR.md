# Lab 4 facilitator notes

The participant guide is `labs/04-deploy/README.md`. These notes are for the
presenter and helpers only.

## The story in one minute

| Version | Where "day" comes from | Gate (expected) |
|---|---|---|
| 1, provisioned and live | The `day` field the customer typed | PASS, 11/12: fooled by the `wrong-day` ticket |
| N, change #57 | The server clock now, in UTC | BLOCKED, 6/12, no critical failure (`route-correct` fails) |
| M, change #58 | `created_at`, in the customer's time zone from the CRM | PASS, 12/12 |
| Extra, change #42 on top of #58 | The customer's own plan claim, no lookup | BLOCKED, 8/12, critical failure (`tool-called` fails) |

The flow: every version is activated in **dev** and evaluated there, because
`azd ai eval` evaluates the version the agent serves; it cannot target a
version. A version that is BLOCKED is rolled back in dev and never reaches
prod. Only #58 is promoted.

The point of #57: the model does everything right (correct incident, sends
`day: "Saturday"`), the tool ignores the day. Agent failures are not always
the model's fault, and a valid concern can still produce a wrong fix.

These results come from offline simulation with a perfect model
(`tests/lab-04/test_support_agent.py`). Rehearsal in a real tenant
(December 2026) matched them: #57 gave 6/12 BLOCKED with only `route-correct`
failing, and #58 gave 11/12 and 12/12 PASS. All three evaluators are judges on
`bootcamp-judge`, so expect a little noise: `answer-quality` occasionally flags
one reply (for example a reply for an `open_ticket` route that never says to open
a ticket). The gate allows two failures outside the critical cases for this
reason. What we learned about azd evaluations, including why there are no code
evaluators, is in `EVAL-NOTES.md`.

## Before the event

- [ ] The **Lab 4 dev container check** workflow is green on the commit you hand out.
      If it fails on the weekly run, a tool changed upstream: update `tools.json`
      only after rehearsing with the new version.
- [ ] Open one Codespace yourself and run `./lab.ps1 -Action Tools`.

- [ ] Rehearse on a **weekday**. #57 only fails when the server clock is on a
      weekday; at the weekend it passes 12/12, which is itself the lesson about
      tests that depend on the current date.
- [ ] Run the whole lab once with an account that has exactly the
      participants' roles (Foundry User on the account, Owner on the
      resource group).
- [ ] Run `Evals` once on #57 and once on #58 in a rehearsal project. Expect
      6/12 BLOCKED (only the route column fails) and at least 10/12 PASS. The
      gate prints the judges' reasons for every failure; read them. The run
      results are saved in `labs/04-deploy/evals/results/`.
- [ ] Check that provisioning pinned version 1 (participants' Preflight shows
      `version 1, 100%`). If the pin warning appeared in provisioning logs,
      participants pin in the portal as step 2 describes.
- [ ] Run one evaluation per participant at the same time, at realistic room
      size, to see whether `bootcamp-chat` or `bootcamp-judge` returns 429s.
      Fallback: participants run their evaluation a minute apart, or the
      presenter shows the expected gate output.
- [ ] Confirm `lab4-dev` has **no** telemetry connection and `lab4-prod` has
      `lab4-prod-telemetry` (both come from `labautomation/foundry-core.bicep`).

## Timing

| Minutes | Step |
|---|---|
| 0-2 | 1. Two layers |
| 2-5 | 2. Configure and check dev; explain Preflight |
| 5-10 | 3. Walk through the hosted agent: the three files and the first call |
| 10-17 | 4. Telemetry: connection + role grant; explain TPM while waiting |
| 17-20 | 5. Review #57 ("would you approve this?"), apply it |
| 20-23 | 6. Deploy the candidate; dev still serves version 1 |
| 23-30 | 7. Activate it in dev, gate BLOCKED, read the failed rows in the portal |
| 30-38 | 8. Roll back dev, #58, deploy, activate, start the second evaluation and discuss while it runs |
| 38-44 | 9. Promote to prod |

## Fallbacks

- A participant's deploy or evaluation fails twice: show the expected gate
  output on screen and let them continue from the next step.
- Traces still empty after step 7: check the connection and the role grant
  (`./lab.ps1 -Action GrantTelemetry -Environment dev` repeats the grant).
- Someone activated #57 in prod by mistake: `./lab.ps1 -Action Activate
  -Environment prod -Version <previous>`, or **Active version > Edit**.
  Activation never needs a rebuild.
- `Activate` fails for someone: they use **Details > Active version > Edit** in
  Foundry; `Evals` checks the live version either way.
