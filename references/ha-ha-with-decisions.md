# Recommendation

> **Historical design proposal - not active documentation.** This document records the original `off` / `shadow` /
> `hybrid` mode proposal. Those modes have since been removed: the decision provider is now a standalone callable
> service that is always invoked directly (see `HAHA_EXECUTION_PATH.md` and the current README). Keep this file for
> design history only; do not use it as a reference for CLI flags, environment variables, or current behavior.

Add a **separate, optional decision-provider layer** around Ralph’s existing review flow. Do **not** add `gpt-6-luna`, `gemini-decision-1`, or `Microsoft-Decision-1.1` as ordinary reviewer models.

The Decisions APIs return typed judgments and probabilities. They do **not** return the actionable written feedback required when HaHa returns `REVISE`. The existing generative reviewer must therefore remain responsible for feedback, confirmation, and fallback.

No repository files were modified.

## 1. Provider roles

| Provider | Recommended HaHa role | Integration |
|---|---|---|
| **OpenAI** | Typed `SHIP`/`REVISE` judgment | Native Decisions adapter using `POST /v1/decisions`; official `openai` CLI is a viable transport |
| **Azure OpenAI** | Same judgment family, separate configuration | Separate adapter for `/openai/v1/decisions`, Azure deployment names, and `api-key` or Entra authentication |
| **Gemini** | Typed judgment | Direct REST adapter for `/v1beta/decisions` with `gemini-decision-1` |
| **Microsoft-Decision-1.1** | Typed judgment | Separate Microsoft Foundry adapter for `/providers/microsoft/v1/systemone` |
| **Anthropic / `ant`** | Generative reviewer or feedback provider only for now | No native Anthropic Decisions contract was established |
| **GitHub Copilot** | Existing generative worker/reviewer | No native Copilot Decisions integration was established; Microsoft-Decision-1.1 is a separate Foundry service |

Important CLI distinctions:

- `codex`, `claude`, `agy`, `copilot`, and `goose` are currently used as **agent/generative CLIs**.
- `openai` is the official OpenAI REST CLI and supports Decisions; it is separate from Codex.
- `gemini-api` is not the existing `agy` harness. Its generic request functionality might eventually invoke Decisions, but direct support was not confirmed.
- `ant`/`anthropic-cli` should not be registered as a typed decision provider without a verified API contract.

## 2. Integration seam

Introduce a common operation such as:

```text
Invoke-RalphReview / invoke_HA_HA_review
    -> Decision adapter, when enabled
    -> Review policy
    -> Existing generative reviewer for feedback or fallback
    -> Existing { decision, feedback } result plus optional metadata
```

Place this **around**, rather than inside, the existing reviewer output parsers:

- PowerShell:
  - `Call-ReviewerLlm`: `bin/ha-ha.ps1:756`
  - `Parse-ReviewerOutput`: `bin/ha-ha.ps1:880`
  - Automated call sites: approximately lines `1353` and `1742`
- Bash:
  - `call_llm_reviewer`: `bin/ha-ha.sh:1004`
  - `parse_reviewer_output`: `bin/ha-ha.sh:1172`
  - Automated call sites: approximately lines `1638` and `2072`

Both the automated CLI loop and automated MCP `ha_ha_run` should call this new orchestration function.

Leave these unchanged:

- `Parse-ReviewerOutput`/`parse_reviewer_output` for generative text.
- Monitor-based reparsing.
- Manual `ha_ha_submit_review`.
- Stop-hook `decision: "block"`—that is hook protocol control flow, unrelated to Decisions APIs.

A reasonable shell structure is:

```text
bin/
  decision-provider.psm1
  decision-provider.sh
  ha-ha.ps1
  ha-ha.sh
```

Use shared JSON fixtures to keep the PowerShell and Bash adapters behaviorally identical.

## 3. Use one common semantic question

Use a single `choice` question named `HA_HA_review` with three options:

| Option | Meaning |
|---|---|
| `ship` | All acceptance criteria are supported by the supplied evidence; no revision is needed |
| `revise` | Specific requirements remain incomplete or incorrect |
| `insufficient_evidence` | The evidence is incomplete, truncated, contradictory, or unsuitable for a reliable decision |

The evidence envelope should contain bounded versions of:

- Task and acceptance criteria.
- Review guidelines.
- Worker submission and summary.
- Previous unresolved feedback.
- Reported tests and results, clearly marked as **reported**, not independently verified.
- An explicit `truncated` flag when content was omitted.

Initially use text/JSON across all providers rather than introducing provider-specific multimodal paths.

### Provider mappings

| Common field | OpenAI | Azure OpenAI | Gemini | Microsoft-Decision-1.1 |
|---|---|---|---|---|
| Evidence | `input` | `input` | `input` | `state` |
| Questions | Array | Array | Object map | Object map |
| Question type | `choice` | `choice` | `choice` | `choice` |
| Options | `choices: [{value, description}]` | Same as OpenAI | `criteria: {option: description}` | `criteria: {option: description}` |
| Model | `gpt-6-luna` | Azure deployment name | `gemini-decision-1` | Foundry deployment name |
| Answer location | Ordered `answers` array | Ordered `answers` array | `answers.HA_HA_review` | `answers.HA_HA_review` |

Gemini sorts choice keys before evaluation, so its adapter must map probabilities by **option ID**, not request position.

## 4. Normalized internal result

Every adapter should return the same internal representation:

```json
{
  "schemaVersion": 1,
  "provider": "gemini",
  "model": "gemini-decision-1",
  "status": "answered",
  "question": "HA_HA_review",
  "selected": "revise",
  "decision": "REVISE",
  "selectedProbability": 0.94,
  "confidence": 0.89,
  "probabilities": {
    "ship": 0.02,
    "revise": 0.94,
    "insufficient_evidence": 0.04
  },
  "fallbackReason": null
}
```

Rules:

- `decision` is only `SHIP`, `REVISE`, or `null`.
- `status` should distinguish `answered`, `abstained`, `refused`, and `error`.
- `selectedProbability` and `confidence` remain separate.
- `confidence` is nullable. Never synthesize it by copying probability.
- Preserve all option probabilities for thresholding and auditing.
- Unknown option names, missing answers, malformed probabilities, and unsupported answer types produce no decision.
- Do not persist credentials or raw sensitive evidence in session state.

## 5. Review and feedback policy

Implement three modes:

### `off` — default

Exactly the current behavior. No decision-service request is made.

### `shadow`

Call both the decision service and existing reviewer, but let the existing reviewer determine the result. Record agreement, probabilities, latency, and failures.

This supplies the labeled examples needed to calibrate thresholds without changing loop behavior.

### `hybrid`

Recommended initial active behavior:

1. **Accepted typed `REVISE`**
   - Call the existing reviewer harness with a feedback-specific prompt:
     - The decision is fixed to `REVISE`.
     - It must identify concrete failed criteria and produce nonempty `FEEDBACK`.
   - Return `REVISE` only when actionable feedback is present.
   - Never insert generic text such as â“The decision provider requested revision.â”

2. **Accepted typed `SHIP`**
   - Initially require the existing generative reviewer to confirm `SHIP`.
   - If that reviewer returns `REVISE` with feedback, conservatively return `REVISE`.
   - This prevents a typed judgment based only on supplied evidence from becoming an unguarded completion signal.

3. **Low confidence, `insufficient_evidence`, refusal, or error**
   - Abstain and run the existing full reviewer path.
   - Record `fallbackReason`; do not convert failure into either `SHIP` or `REVISE`.

4. **Unresolvable disagreement**
   - If typed `REVISE` is accepted but the generative reviewer returns `SHIP`, block or escalate for manual review rather than inventing feedback or silently shipping.

A future `decision-only-ship` option could be considered after shadow calibration. It should require untruncated evidence, deterministic test success, no unresolved feedback, and provider-specific thresholds. It should not be part of the initial implementation.

## 6. Thresholds and failure handling

Use asymmetric thresholds because an incorrect `SHIP` is more expensive than an unnecessary revision.

Reasonable **bootstrap values for shadow evaluation**, not claimed calibrated defaults:

| Gate | Selected probability | Confidence, when returned | Margin over next option |
|---|---:|---:|---:|
| `SHIP` | â≥ 0.95 | â≥ 0.90 | â≥ 0.30 |
| `REVISE` | â≥ 0.80 | â≥ 0.70 | â≥ 0.20 |

Additional rules:

- Apply confidence thresholds only when the provider actually returns confidence.
- `insufficient_evidence` always abstains, regardless of probability.
- Tune thresholds per provider from representative shadow results; do not assume confidence is calibrated identically across services.
- Retry once for network errors, HTTP `408`, `429`, and retryable `5xx`, honoring `Retry-After`.
- Do not retry ordinary authentication, authorization, validation, or schema errors.
- After retries, use the generative reviewer; do not silently switch credentials or providers.
- Treat OpenAI-family `refusal` answers as abstention, not as negative review evidence.

## 7. Configuration and `OPENAI_BASE_URL`

Suggested non-secret configuration:

```text
HA_HA_DECISION_MODE=off|shadow|hybrid
HA_HA_DECISION_PROVIDER=openai|azure-openai|gemini|microsoft-foundry
HA_HA_DECISION_MODEL=<model-or-deployment>
HA_HA_DECISION_SHIP_MIN_PROBABILITY=0.95
HA_HA_DECISION_REVISE_MIN_PROBABILITY=0.80
HA_HA_DECISION_TIMEOUT_SECONDS=30
```

Equivalent CLI options and optional profile fields can be added. Credentials remain environment-only.

For native OpenAI, the confirmed CLI invocation is:

```bash
OPENAI_UNTRUSTED_STDIN=true openai --format json decisions create < request.json
```

`OPENAI_UNTRUSTED_STDIN=true` is important because submitted code or text beginning with `@` must remain literal.

### Base URL rules

- Honor `OPENAI_BASE_URL` only for the native OpenAI adapter or a genuinely compatible endpoint.
- Default: `https://api.openai.com/v1`.
- `--base-url` overrides the environment variable.
- Require HTTPS except for localhost or literal loopback addresses.
- Do not automatically apply `OPENAI_BASE_URL` to Codex, Gemini, Azure, Foundry, or other agent CLIs.
- Do not accept an arbitrary base URL through MCP tool arguments.
- Do not forward authorization across cross-origin redirects.

Azure OpenAI needs its own endpoint and authentication configuration. Changing `OPENAI_BASE_URL` alone does not reconcile Azure’s path, deployment naming, and `api-key` authentication. Microsoft Foundry’s `systemone` endpoint is likewise not an OpenAI-compatible base-url substitution.

## 8. MCP compatibility

Keep `ha_ha_submit_review` exactly as it is:

- `decision`: `SHIP` or `REVISE`
- `feedback`: mandatory and nonempty for `REVISE`

Optionally add non-secret decision configuration to `ha_ha_initialize` and `ha_ha_run`, and expose redacted configuration through `ha_ha_get_config`.

Add normalized decision metadata to automated status/output as an optional field. Do not require manual reviewers to provide probabilities or provider metadata.

## 9. Implementation order

1. Add normalized result schema and shared provider fixtures.
2. Add `off` and `shadow` modes, preserving existing behavior.
3. Implement native OpenAI, Gemini, Azure OpenAI, and Microsoft Foundry adapters independently.
4. Route both automated review call sites through `Invoke-RalphReview`.
5. Add feedback generation and conservative `hybrid` policy.
6. Add PowerShell/Bash parity tests, including malformed answers, refusals, low confidence, retries, missing feedback, and MCP manual-review compatibility.
7. Update README, skill documentation, profiles, and MCP configuration documentation.
8. Enable `hybrid` only after evaluating shadow results with real credentials and representative HaHa tasks.

The central principle is: **Decisions APIs can strengthen and route Ralph’s review judgment, but the existing generative reviewer remains necessary for actionable revision feedback and, initially, for safe `SHIP` confirmation.**
