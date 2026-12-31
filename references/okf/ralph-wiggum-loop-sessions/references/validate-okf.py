#!/usr/bin/env python3
"""Validate this OKF bundle: frontmatter parses, required keys present, links and
footnote attributions resolve to declared source ids, reserved filenames respected.
Usage: python validate-okf.py <bundle-root>"""
import os, re, sys, urllib.parse
import yaml

bundle = os.path.abspath(sys.argv[1])
issues = []
concepts = {}

for root, dirs, files in os.walk(bundle):
    dirs[:] = [d for d in dirs if not d.startswith('.')]
    for fn in files:
        if not fn.endswith('.md'):
            continue
        p = os.path.join(root, fn)
        rel = os.path.relpath(p, bundle).replace('\\', '/')
        raw = open(p, encoding='utf-8').read()
        lines = raw.split('\n')
        # OKF §3.1/§8/§9: log.md and subdirectory index.md carry no frontmatter;
        # bundle-root index.md MAY have frontmatter (okf_version etc.).
        is_reserved = fn in ('index.md', 'log.md')
        if is_reserved and rel != 'index.md' and lines[0].strip() != '---':
            continue  # reserved file without frontmatter: spec-conformant, skip
        if lines[0].strip() != '---':
            issues.append(f"{rel}: does not start with '---' frontmatter fence")
            continue
        try:
            end = lines[1:].index('---') + 1
        except ValueError:
            issues.append(f"{rel}: no closing '---'")
            continue
        try:
            fm = yaml.safe_load('\n'.join(lines[1:end])) or {}
        except Exception as e:
            issues.append(f"{rel}: YAML parse error: {e}")
            continue
        # OKF §3.1/§8/§9: log.md and subdirectory index.md carry no frontmatter;
        # bundle-root index.md MAY have frontmatter (okf_version etc.).
        is_reserved = fn in ('index.md', 'log.md')
        if is_reserved:
            # Reserved files: no frontmatter expected; only root index.md has one.
            if rel == 'index.md':
                if 'okf_version' not in fm:
                    issues.append(f"{rel}: bundle-root index.md SHOULD declare okf_version")
            continue
        if not fm.get('type'):
            issues.append(f"{rel}: no 'type' in frontmatter (not a concept, but unexpected)")
            continue
        if not is_reserved:
            concepts[rel] = fm
            for key in ('title', 'description', 'tags'):
                if key not in fm:
                    issues.append(f"{rel}: optional key '{key}' missing (informational)")
            if not fm.get('description'):
                issues.append(f"{rel}: missing description (index generators use it)")
            gen = fm.get('generated') or {}
            if not gen.get('by') or not gen.get('at'):
                issues.append(f"{rel}: 'generated' requires both by and at")
            srcs = fm.get('sources') or []
            for s in srcs:
                if not s.get('resource'):
                    issues.append(f"{rel}: sources entry missing 'resource'")
        body = '\n'.join(lines[end+1:])
        # links resolve
        for m in re.finditer(r'\[[^\]]*\]\(([^)]+)\)', body):
            target = m.group(1).split('#')[0]
            if not target or re.match(r'^[a-z][a-z0-9+.-]*:', target) or target.startswith('http'):
                continue
            t = urllib.parse.unquote(target)
            if t.startswith('/'):
                resolved = os.path.normpath(os.path.join(bundle, t.lstrip('/')))
            else:
                resolved = os.path.normpath(os.path.join(root, t))
            if not os.path.exists(resolved):
                issues.append(f"{rel}: broken link target '{target}'")
        # footnotes attribute to declared source ids
        declared = {s.get('id') for s in (fm.get('sources') or []) if s.get('id')}
        for m in re.finditer(r'\[\^([^\]]+)\]', body):
            if m.group(1) not in declared:
                issues.append(f"{rel}: footnote [^{m.group(1)}] has no matching sources[].id")

print(f"bundle: {bundle}")
print(f"concepts found: {len(concepts)} -> {', '.join(sorted(concepts))}")
if issues:
    print(f"\n{len(issues)} issue(s):")
    for i in issues:
        print(f"  - {i}")
else:
    print("\nno issues found")
