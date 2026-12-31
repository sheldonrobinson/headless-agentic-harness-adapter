# Pool runner implementation — Agent Action Capsule evidence archive

Evidence that the pool-runner implementation work was recorded through the
native Agent Action Capsule recorder shipped in this repository
(`bin/pool-runner.sh` / `bin/pool-runner.ps1`, no Python at runtime).

- Recorded: 2026-12-31
- Pool ID: `haha-pool-1798721454-113196`
- Implementation commit: `f8c03e0` (feat(pool): native bash + PowerShell pool runners)
- Ledger: 11 records, hash chain intact (`chain_ok: true`)
- Checkpoint: Ed25519, signature verified at pool time and offline
- Canonicalization: `json-sortkeys-compact-ascii` (CPB payload-binding discipline)

## Ledger actions

`pool_start`, then per task (`impl-bash` → `impl-powershell` → `impl-tests`,
in dependency order): `task_claim`, `task_review_shipped`, `task_merge`,
then `pool_completed`. All verdicts `executed`.

## Contents

| File | Purpose |
|---|---|
| `ledger.jsonl` | Hash-chained capsule ledger (11 records) |
| `checkpoint.json` | Ledger commitment: `{pool_id,ledger,size,head_hash,ts,canonicalization,key_id,signature}` |
| `capsule-key.pub.pem` | Ed25519 public key (`key_id` = SHA-256 of this PEM text) |

## Offline verification

The signed body is the checkpoint with `signature`, `key_id`, and
`signature_alg` removed, canonicalized (`json-sortkeys-compact-ascii`,
no trailing newline). With jq and openssl (any OpenSSL ≥ 1.1.1):

```bash
jq -c -j 'del(.signature,.key_id,.signature_alg)' checkpoint.json > body.json
jq -j .signature checkpoint.json | base64 -d > sig.bin
openssl pkeyutl -verify -rawin -pubin -inkey capsule-key.pub.pem \
    -sigfile sig.bin -in body.json
# -> Signature Verified Successfully
```

The hash chain of `ledger.jsonl` is verified by
`Haha_pool_status` (`verifyCapsules: true`) or by
`tests/decision-provider/test-pool-runner.ps1` (tamper-detection group).

## Reproducing an evidence run

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tests\decision-provider\record-pool-evidence.ps1
```

The driver clones the repo at HEAD, runs a 3-task `workCommand` DAG
(one git worktree per task, strictly sequential merge), and appends the
capsule ledger under `<state-base>/pool/<poolId>/capsules/`
(state base defaults to `./.haha/`, gitignored).
