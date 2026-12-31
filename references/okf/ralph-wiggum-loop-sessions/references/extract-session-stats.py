#!/usr/bin/env python3
"""Extract-session-stats: reproduce the quantitative claims in this OKF bundle.

Usage:
    python extract-session-stats.py /path/to/working-session-001.json \
        /path/to/working-session-002.json /path/to/working-session-003.json

Reads goose session-export JSON files and prints: session metadata, message and
tool counts, token usage, retry-turn ratio, and an error census. This is the
"recipe" for the bundle: every number in status.md / summary.md / the session
analyses was produced by this script's logic.
"""
import json
import re
import sys
from collections import Counter


def load(path):
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def entry_errors(conv):
    """Census of conversation parts with type == 'error', keyed by a short message prefix."""
    errs = Counter()
    for m in conv:
        for p in m.get("content") or []:
            if p.get("type") == "error":
                raw = p.get("error") or p
                s = raw.get("message") if isinstance(raw, dict) else str(raw)
                s = " ".join((s or json.dumps(raw)).split())
                errs[s[:110]] += 1
    return errs


def describe(path):
    j = load(path)
    conv = j["conversation"]
    roles = Counter(m.get("role") for m in conv)
    ptypes = Counter(p.get("type") for m in conv for p in (m.get("content") or []))
    tools = Counter(
        ((p.get("toolCall") or {}).get("value") or {}).get("name")
        for m in conv
        for p in (m.get("content") or [])
        if p.get("type") == "toolRequest"
    )
    user_turns = retries = 0
    for m in conv:
        if m["role"] != "user":
            continue
        parts = m.get("content") or []
        if any(p.get("type") in ("toolResponse", "systemNotification") for p in parts):
            continue
        for p in parts:
            if p.get("type") == "text":
                t = p.get("text", "").strip()
                if t and not t.startswith("<turn-context>"):
                    user_turns += 1
                    if re.match(r"retry|continue from where", t.lower()):
                        retries += 1
                break
    errs = entry_errors(conv)
    err_kinds = Counter()
    for msg, n in errs.items():
        low = msg.lower()
        for kind in ("400", "503", "429", "rate limit", "idle timeout", "stream"):
            if kind in low:
                err_kinds[kind] += n
                break
        else:
            err_kinds["other"] += n

    print("=" * 78)
    print(path)
    print(f"  session: {j.get('id')}  name: {j.get('name')!r}")
    print(f"  window: {j.get('created_at')} -> {j.get('last_message_at')}")
    mc = j.get("model_config") or {}
    print(f"  model: {mc.get('model_name')} (provider {j.get('provider_name')})")
    print(f"  entries: {len(conv)}  header messages: {j.get('message_count')}  roles: {dict(roles)}")
    print(f"  part types: {dict(ptypes)}")
    print(f"  tool calls: {sum(tools.values())}  top: {tools.most_common(5)}")
    u = j.get("accumulated_usage") or {}
    print(
        f"  tokens in/out/total: {u.get('input_tokens')} / {u.get('output_tokens')}"
        f" / {u.get('total_tokens')}  cached-read: {u.get('cache_read_input_tokens')}"
    )
    print(f"  substantive user turns: {user_turns}  retry/continue: {retries}"
          f" ({(100 * retries / user_turns if user_turns else 0):.1f}%)")
    print(f"  errors: {sum(errs.values())}  kinds: {dict(err_kinds)}")
    for msg, n in errs.most_common(5):
        print(f"    x{n}  {msg}")


if __name__ == "__main__":
    for p in sys.argv[1:]:
        describe(p)
