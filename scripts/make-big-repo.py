#!/usr/bin/env python3
"""Builds a repo with N commits (default 50k) for performance checks: mainline plus a side branch merged every 10 commits."""
import subprocess, sys, os

def main():
    path = sys.argv[1]
    n = int(sys.argv[2]) if len(sys.argv) > 2 else 50_000
    subprocess.run(["git", "init", "-q", "-b", "main", path], check=True)
    p = subprocess.Popen(["git", "fast-import", "--quiet"], cwd=path, stdin=subprocess.PIPE)
    w = p.stdin.write
    t = 1_600_000_000
    mark = 0
    def commit(ref, msg, parents, content):
        nonlocal mark, t
        mark += 1; t += 60
        data = msg.encode()
        blob = content.encode()
        w(f"commit {ref}\nmark :{mark}\nauthor Dev {mark % 7} <dev{mark % 7}@example.com> {t} +0000\n"
          f"committer Dev <dev@example.com> {t} +0000\ndata {len(data)}\n".encode() + data + b"\n")
        if parents:
            w(f"from :{parents[0]}\n".encode())
            for extra in parents[1:]:
                w(f"merge :{extra}\n".encode())
        w(f"M 644 inline file{mark % 50}.txt\ndata {len(blob)}\n".encode() + blob + b"\n\n")
        return mark
    head = commit("refs/heads/main", "chore: initial commit", [], "0")
    i = 1
    while i < n:
        if i % 10 == 0:
            side = commit("refs/heads/side", f"feat(side): change {i}", [head], str(i))
            head = commit("refs/heads/main", f"Merge branch 'side' ({i})", [head, side], str(i))
            i += 2
        else:
            head = commit("refs/heads/main", f"fix(core): change number {i}", [head], str(i))
            i += 1
    p.stdin.close()
    p.wait()
    subprocess.run(["git", "reset", "-q", "--hard", "main"], cwd=path, check=True)

main()
