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

    %% Mode selection
    J --> K{Execution Mode}
    K -- interactive --> L[Wait for user on interrupt]
    K -- autonomous --> M[Auto-resolve blockers]

    %% Decision layer config — owned by Monitor Stage
    J --> N[Decision Mode: off / shadow / hybrid]
    N --> O[Decision Provider: openai | azure-openai | gemini | microsoft-foundry]
    O --> P[Thresholds: SHIP ≥0.95 / REVISE ≥0.80]
    P --> Q[Iteration 1]

    %% Main loop — Monitor Stage wraps Worker and Reviewer
    Q --> R{Max iterations?}
    R -- No --> S[STOP: iteration limit]

    R -- Yes --> T[Monitor Stage — orchestration boundary]
    T --> T1{Hints pending?}
    T1 -- Yes --> T2[Inject hints into task context]
    T2 --> U[Worker Stage]
    T1 -- No --> U

    %% Resume support
    T --> T3{Resume from checkpoint?}
    T3 -- Yes --> T4[Restore stage/iteration from monitor-checkpoint.json]
    T4 --> U
    T3 -- No --> U

    %% Worker Stage — wrapped by Monitor
    U --> V[Call-WorkerLlm via harness agent CLI]
    V --> W[Parse-WorkerOutput]
    W --> X[Work produced?]
    X -- No --> Y[Retry / backoff on rate limit]
    Y --> Y1{Autonomous mode?}
    Y1 -- Yes --> Y2[Auto-resolve: tier switch + hint + retry up to N times]
    Y2 --> Y3{Resolved?}
    Y3 -- Yes --> V
    Y3 -- No --> Z4[Block: exit 1 / MCP error]
    Y1 -- No --> Z4
    X -- Yes --> AA[Save work.json]

    %% Review Stage — wrapped by Monitor
    AA --> AB[Review Stage]
    AB --> AC[Generative Reviewer LLM]
    AC --> AD[Parse-ReviewerOutput: DECISION + FEEDBACK]

    %% Reviewer feedback loop back to Worker for next task
    AD --> AE{Decision: SHIP / REVISE}
    AE -- REVISE --> AF[Reviewer feedback → Worker context for next iteration]
    AF --> AG[Update task.json + history/iteration_N]
    AG --> T[Loop back to Monitor Stage]

    %% Optional typed decision provider — used by Monitor Stage
    T --> AH{Monitor decision gate}
    AH -- off --> AI[Skip typed decision]
    AH -- shadow --> AJ[Call Decision Model in background]
    AJ --> AK[Record agreement/probability/latency/failure]
    AK --> AL[Existing reviewer decides]
    AL --> AD
    AH -- hybrid --> AM[Call Decision Model via Monitor]
    AM --> AN{Typed result}
    AN -- SHIP + high conf --> AO[Generative confirmation required]
    AN -- REVISE + high conf --> AP[Feedback-specific reviewer prompt]
    AN -- low conf / insufficient_evidence / refusal / error --> AQ[Abstain → fall back to generative]

    AO --> AR{Confirm SHIP?}
    AR -- Yes --> AS[SHIP]
    AR -- No --> AT[Disagreement → block/escalate]

    AS --> AU{Non-empty FEEDBACK?}
    AU -- Yes --> AV[REVISE + feedback → Worker]
    AU -- No --> AW[Block: never invent feedback]

    AQ --> AD

    %% Outcomes
    AV --> SA[SAVE: complete]
    AW --> SB[BLOCK]

    %% Monitor interrupts
    T --> T5{Interrupt?}
    T5 -- Yes --> T6[Save monitor-checkpoint.json]
    T5 -- No --> U
    T6 --> T7[Await resume / hint via ralph_loop_resume or ralph_loop_add_hint]
    T7 -- interactive --> T8[Exit code 2 / MCP interrupted result — user resumes]
    T7 -- autonomous --> T9[Auto-resolve: tier switch + hint + retry]
    T9 --> T10{Resolved?}
    T10 -- Yes --> U
    T10 -- No --> Z4

    %% Persistence
    SA --> SC[Persist session state + history/iteration_N]
    SB --> SC
    AG --> SC

    style T fill:#e1f5e1
    style U fill:#e3f2fd
    style AB fill:#fff3e0
    style AH fill:#fce4ec
    style S fill:#ffcdd2
    style SA fill:#c8e6c9
    style SB fill:#ffcdd2
    style AF fill:#ffe0b2
    style Y2 fill:#ffe0b2

    linkStyle default stroke-width:2px
```

## Key stages

| Stage | Role |
|-------|------|
| **Profile resolution** | Alias chain (depth ≤ 8) → canonical `provider/agent/family` catalog key → worker/reviewer/monitor models |
| **Mode selection** | `interactive` (default) waits for user on interrupt; `autonomous` auto-resolves blockers |
| **Monitor Stage** | Orchestration boundary that wraps **both** Worker and Reviewer stages; can interrupt processing and inject hints via `ralph_loop_add_hint` |
| **Resume support** | On restart with same session ID, reads `monitor-checkpoint.json` and continues from the interrupted stage/iteration |
| **Worker Stage** | Worker LLM via the harness agent CLI; rate-limit retries with exponential backoff |
| **Review Stage** | Generative reviewer produces DECISION (SHIP/REVISE) + FEEDBACK; REVISE requires non-empty feedback |
| **Decision layer (Monitor-owned)** | Optional typed Decisions API layer (`off` / `shadow` / `hybrid`) returning probabilities — used at the Monitor gate; never replaces the generative reviewer |
| **Feedback loop** | Reviewer feedback is written back into the Worker's task context for the next iteration/task |
| **Autonomous blocker resolution** | On interrupt or rate limit: tries adaptive tier switch, injects guidance hint, retries — up to `--max-autonomous-retries` times |
| **Adaptive switch** | Tier-aware ladder filtered to tiers the active harness exposes (ultra → pro → plus → lite) |

## CLI Usage

### Interactive mode (default)
```bash
# Run and wait on interrupt
./bin/ralph-wiggum-loop.sh "Implement feature X" --profile nvidia/goose/nvidia|pro

# Resume after interrupt
./bin/ralph-wiggum-loop.sh "Implement feature X" --session-id ralph-20261207120000 --mode interactive
```

### Autonomous mode
```bash
# Auto-resolve blockers up to 5 times
./bin/ralph-wiggum-loop.sh "Implement feature X" --profile nvidia/goose/nvidia|pro --mode autonomous --max-autonomous-retries 5
```

## MCP Tools

| Tool | Purpose |
|------|---------|
| `ralph_loop_initialize` | Create session with optional `mode` and `maxAutonomousRetries` |
| `ralph_loop_run` | Run the loop; supports `mode` and `maxAutonomousRetries` params |
| `ralph_loop_add_hint` | Inject a hint into the next Work/Review stages |
| `ralph_loop_resume` | Resume an interrupted session from its checkpoint |
| `ralph_loop_get_status` | Get session status, phase, iteration, configuration |

## Anthropic-inspired design notes

- **Interrupts & hints**: The Monitor Stage persists `monitor-checkpoint.json` and accepts hints via `ralph_loop_add_hint`, matching the HITL interrupt/checkpoint/resume pattern.
- **Decision layer separation**: Typed Decisions APIs return judgments + probabilities only — they do not produce actionable written feedback, so the generative reviewer remains responsible for feedback, confirmation, and fallback.
- **Reviewer → Worker feedback**: REVISE decisions carry reviewer feedback into the next Worker iteration via `task.json` and per-iteration history directories.
- **Interactive vs autonomous**: Interactive mode exits on interrupt (code 2 / MCP `interrupted: true`) for human-in-the-loop resumption. Autonomous mode attempts programmatic resolution via tier switching, hint injection, and retry.