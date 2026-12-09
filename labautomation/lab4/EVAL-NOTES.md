# Lab 4 evaluation: what we learned while testing

Notes from running the Lab 4 evaluation against a real Foundry project (December 2026,
azd 1.40.0, `azure.ai.evaluations` 1.0.0-beta.2). For facilitators and whoever maintains
the lab; participants don't need this file.

## How azd evaluates a hosted agent

- **azd evaluates the version that receives traffic.** The eval target takes an agent
  name only; a `version` key fails with `unknown key 'version'`. To test a candidate,
  activate it in dev first, evaluate, and roll back if it's blocked.
- **`azd ai eval create` is enough to publish everything.** It registers the dataset and
  any custom evaluator declared under `evaluators:` with a `source:` file. Prompt
  evaluators need `deployment_name` and `threshold` as initialization parameters.
- **Code evaluators don't run against hosted agents (December 2026).** `create` accepts
  them (`definition.type: "code"`, Python in `code_text`, init parameters `deployment_name`
  and `pass_threshold`), but every run that includes one fails after the agent has answered,
  with `Evaluation failed with AOAI error: Error code: 500` on `POST .../openai/evals`.
  A diagnostic run proved it isn't our code: a grader that only returns 1.0 failed the same
  way, while the same run with only a prompt judge completed. So every check in this lab is
  a prompt evaluator; the exact checks are judges with narrow, mechanical prompts.
- **Stored mappings can't change.** Once an eval is created, changing an evaluator's
  `dataMapping` needs a new criterion or eval name. While developing, we put a fingerprint
  of the eval files into the eval name; at the event the files are fixed, so it isn't needed.
- **azd has its own release gate:** `azd ai eval run start --fail-on pass-rate=0.83`
  (or `--fail-on any-failure`) exits with code 2 when the run completed but missed the
  threshold, and with another non-zero code when the run itself failed.
- **Progress output:** `run start` waits by default and prints a line when the status
  changes, but only without `--output json`. `--no-wait` returns the run ID at once.

## Data mapping rules (the errors we hit)

1. **azd declares every mapped dataset column as a string.** Only fields named `query`,
   `response`, `messages`, `tool_calls` and `tool_definitions` get other types. Mapping an
   object column (our `expected` route) failed the run before grading:
   `Error validating file against schema: {...} is not of type 'string'` (HTTP 400; the
   first attempt surfaced as a generic HTTP 500).
2. **A mapped input name must not reuse a dataset column name with other content.**
   Seen with a code evaluator: `Saved code grader input 'expected' is mapped from
   ${data.expected_route}, but line 1 of the data already carries 'expected' with other
   content`. Name each input after its column, or pick a name no column uses. Because of
   rule 1, values a judge compares against are stored as text columns in the dataset
   (`expected_route: "priority=urgent, channel=realtime, next_action=escalate_now"`).
3. **Map agent output from `sample`:** `{{sample.output_text}}` for the final answer,
   `{{sample.tool_calls}}` for the tool calls and their results.

## What a run export contains

`azd ai eval run output list --output-file results.json` writes a JSON list, one row per case:

- The top-level `id` is a row counter ("1"), not the case ID.
- `datasource_item` holds the dataset columns plus literal dotted keys:
  `sample.output_text`, `sample.output_items`, `sample.tool_calls`,
  `sample.tool_definitions`, and also `agent_version`, `conversation_id`, `trace_id`.
- Tool calls are messages: an assistant message with a `function_call` part
  (`tool_call_id`, `name`, `arguments` as an object), then a tool message with a
  `function_call_output` part holding the result object.
- Each evaluator's verdict is in `results[]` with `name`, `passed`, and for judges a `reason`.
- For hosted agents, `sample.tool_definitions` is empty and `trace_id` is empty, so the
  portal's trace_id column shows "-".

## Evaluator choices

- **Built-in Tool Call Accuracy** needs tool definitions, which hosted agents don't report.
  It can't catch a tool that returns the wrong answer (#57). We dropped it in favour of
  our own `tool-called` check.
- **Exact comparisons would belong in code**, but code evaluators fail (see above). A small
  judge model misjudged correct replies when its rules were vague (calling urgent support
  "not an escalation", treating the looked-up plan as an invented fact), and its verdicts
  changed between runs. So each judge gets one narrow job, explicit rules, and a list of
  what is allowed as well as what fails; the comparison judges are told it is an exact
  comparison, not a quality judgement.
- **Final set, all prompt evaluators:** `tool-called`, `route-correct`, `answer-quality`.
  #57 fails `route-correct` with `tool-called` ok (the tool itself is wrong); #42 fails
  `tool-called` (the lookup was skipped); #58 passes all three.

## Leftovers from testing

The diagnostic runs registered evaluators named `diag-…` in the rehearsal
project's evaluator catalog (Evaluations > Evaluator catalog). They are not
used by the lab; delete them in the portal. Older versions of `support-…`
evaluators and evaluations named `support-triage-dev-…` are also leftovers.

To delete the diagnostic evaluators from a terminal in `labs/04-deploy` (azd asks
before each delete):

```powershell
'constant', 'route-correct', 'tool-called', 'tool-called-items',
'probe-item-expected-is-dict', 'probe-item-has-customer-id', 'probe-item-has-response',
'probe-item-has-sample-text', 'probe-sample-has-output-text', 'probe-sample-has-tool-calls',
'probe-sample-has-output-items', 'probe-item-has-tool-calls' |
    ForEach-Object { azd ai eval evaluator delete "diag-$_" --version 1 -e deploy-it-dev }
```

