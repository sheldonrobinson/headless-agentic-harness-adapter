# Ralph Wiggum Loop — Agentic Execution Path

```mermaid
flowchart TD
    %% Entry points
    A[Task Request] --> B[Run-Cli / MCP Entry]
    B --> C[Resolve Session & State Dir]
    C --> D[Load / Initialize config.json]

    %% Profile resolution
    D --> E[--profile harness \| family\|tier]
    E --> F[Resolve Harness Name]
    F --> G[Alias Chain depth ≤ 8]
    G --> H[Catalog Key: provider/agent/family]
    H --> I[Get Worker/Reviewer/Monitor model+provider+agent]
    I --> J[Cross-model review enforcement: worker !== reviewer]

    %% Mode selection: -i = interactive, absent = autonomous (default)
    J --> K{Execution Mode}
    K -- -i (interactive) --> L[Wait for user on interrupt]
    K -- absent (autonomous) --> M[Auto-resolve blockers]

    %% Decision layer config — standalone callable service
    J --> N[Decision Provider: openai | azure-openai | gemini | microsoft-foundry]
    N --> O[Thresholds: SHIP ≥0.95 / REVISE ≥0.80]
    O --> P[Iteration 1]

    %% Main loop — Monitor Stage wraps Worker and Reviewer
    P --> Q{Max iterations?}
    Q -- No --> R[STOP: iteration limit]

    Q -- Yes --> S[Monitor Stage — orchestration boundary]
    S --> S1{Hints pending?}
    S1 -- Yes --> S2[Inject hints into task context]
    S2 --> T[Worker Stage]
    S1 -- No --> T

    %% Resume support
    S --> S3{Resume from checkpoint?}
    S3 -- Yes --> S4[Restore stage/iteration from monitor-checkpoint.json]
    S4 --> T
    S3 -- No --> T

    %% Worker Stage — wrapped by Monitor
    T --> U[Call-WorkerLlm via harness agent CLI]
    U --> V[Parse-WorkerOutput]
    V --> W[Work produced?]
    W -- No --> X[Retry / backoff on rate limit]
    X --> X1{Autonomous mode?}
    X1 -- Yes --> X2[Auto-resolve: tier switch + hint + retry up to N times]
    X2 --> X3{Resolved?}
    X3 -- Yes --> U
    X3 -- No --> Z4[Block: exit 1 / MCP error]
    X1 -- No --> Z4
    W -- Yes --> AA[Save work.json]

    %% Review Stage — wrapped by Monitor
    AA --> AB[Review Stage]
    AB --> AC[Generative Reviewer LLM]
    AC --> AD[Parse-ReviewerOutput: DECISION + FEEDBACK]

    %% Reviewer feedback loop back to Worker for next task
    AD --> AE{Decision: SHIP / REVISE}
    AE -- REVISE --> AF[Reviewer feedback → Worker context for next iteration]
    AF --> AG[Update task.json + history/iteration_N]
    AG --> S[Loop back to Monitor Stage]

    %% Optional typed decision provider — callable by any stage
    S --> AH{Monitor decision gate}
    AH -- call provider --> AI[Call Decision Model via Monitor]
    AI --> AJ{Typed result}
    AJ -- SHIP + high conf --> AK[Generative confirmation required]
    AJ -- REVISE + high conf --> AL[Feedback-specific reviewer prompt]
    AJ -- low conf / insufficient_evidence / refusal / error --> AM[Abstain → fall back to generative]

    AK --> AN{Confirm SHIP?}
    AN -- Yes --> AO[SHIP]
    AN -- No --> AP[Disagreement → block/escalate]

    AO --> AQ{Non-empty FEEDBACK?}
    AQ -- Yes --> AR[REVISE + feedback → Worker]
    AQ -- No --> AS[Block: never invent feedback]

    AM --> AD

    %% Outcomes
    AR --> SA[SAVE: complete]
    AS --> SB[BLOCK]

    %% Monitor interrupts
    S --> S5{Interrupt?}
    S5 -- Yes --> S6[Save monitor-checkpoint.json]
    S5 -- No --> T
    S6 --> S7[Await resume / hint via ralph_loop_resume or ralph_loop_add_hint]
    S7 -- interactive --> S8[Exit code 2 / MCP interrupted result — user resumes]
    S7 -- autonomous --> S9[Auto-resolve: tier switch + hint + retry]
    S9 --> S10{Resolved?}
    S10 -- Yes --> T
    S10 -- No --> Z4

    %% Persistence
    SA --> SC[Persist session state + history/iteration_N]
    SB --> SC
    AG --> SC

    style S fill:#e1f5e1
    style T fill:#e3f2fd
    style AB fill:#fff3e0
    style AH fill:#fce4ec
    style R fill:#ffcdd2
    style SA fill:#c8e6c9
    style SB fill:#ffcdd2
    style AF fill:#ffe0b2
    style X2 fill:#ffe0b2

    linkStyle default stroke-width:2px
```

## Key stages

| Stage | Role |
|-------|------|
| **Profile resolution** | Alias chain (depth ≤ 8) → canonical `provider/agent/family` catalog key → worker/reviewer/monitor models |
| **Mode selection** | `-i` = interactive (wait for user on interrupt); absent = autonomous (auto-resolve blockers via tier switch + hint + retry) |
| **Monitor Stage** | Orchestration boundary that wraps **both** Worker and Reviewer stages; can interrupt processing and inject hints via `ralph_loop_add_hint` |
| **Resume support** | On restart with same session ID, reads `monitor-checkpoint.json` and continues from the interrupted stage/iteration |
| **Worker Stage** | Worker LLM via the harness agent CLI; rate-limit retries with exponential backoff |
| **Review Stage** | Generative reviewer produces DECISION (SHIP/REVISE) + FEEDBACK; REVISE requires non-empty feedback |
| **Decision layer (standalone service)** | Optional typed Decisions API layer that can be called by any stage (monitor, worker, reviewer). Returns probabilities only — never replaces the generative reviewer |
| **Feedback loop** | Reviewer feedback is written back into the Worker's task context for the next iteration/task |
| **Autonomous blocker resolution** | On interrupt or rate limit: tries adaptive tier switch, injects guidance hint, retries — up to `--max-autonomous-retries` times |
| **Adaptive switch** | Tier-aware ladder filtered to tiers the active harness exposes (ultra → pro → plus → lite) |

## CLI Usage

### Interactive mode (`-i`)
```bash
# Run interactively - exits on interrupt
./bin/ralph-wiggum-loop.sh "Implement feature X" --profile nvidia/goose/nvidia|pro -i

# Resume from the interrupted checkpoint
./bin/ralph-wiggum-loop.sh "Implement feature X" --session-id ralph-20261207120000 -i
```

### Autonomous mode (default, no `-i` flag)
```bash
# Auto-resolve blockers up to 5 times
./bin/ralph-wiggum-loop.sh "Implement feature X" \
  --profile nvidia/goose/nvidia|pro \
  --max-autonomous-retries 5
```

## MCP Tools

| Tool | Purpose |
|------|---------|
| `ralph_loop_initialize` | Create session with optional `i` and `maxAutonomousRetries` |
| `ralph_loop_run` | Run the loop; supports `i` and `maxAutonomousRetries` params |
| `ralph_loop_add_hint` | Inject a hint into the next Work/Review stages |
| `ralph_loop_resume` | Resume an interrupted session from its checkpoint |
| `ralph_loop_get_status` | Get session status, phase, iteration, configuration |

## Anthropic-inspired design notes

- **Interrupts & hints**: The Monitor Stage persists `monitor-checkpoint.json` and accepts hints via `ralph_loop_add_hint`, matching the HITL interrupt/checkpoint/resume pattern.
- **Decision layer separation**: Typed Decisions APIs return judgments + probabilities only — they do not produce actionable written feedback, so the generative reviewer remains responsible for feedback, confirmation, and fallback. The decision layer is a standalone callable service, not gated by `off`/`shadow`/`hybrid` modes.
- **Reviewer → Worker feedback**: REVISE decisions carry reviewer feedback into the next Worker iteration via `task.json` and per-iteration history directories.
- **Interactive vs autonomous**: Interactive mode (`-i`) exits on interrupt (code 2 / MCP `interrupted: true`) for human-in-the-loop resumption. Autonomous mode (default) attempts programmatic resolution via tier switching, hint injection, and retry.