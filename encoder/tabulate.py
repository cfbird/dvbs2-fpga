# SPDX-License-Identifier: CERN-OHL-W-2.0
def tabulate(rows, headers=()):
    r=[[str(c) for c in x] for x in [list(headers)]+[["%g"%c if isinstance(c,float) else c for c in x] for x in rows]]
    w=[max(len(x[i]) for x in r) for i in range(len(r[0]))]
    return "\n".join("  ".join(c.ljust(n) for c,n in zip(x,w)).rstrip() for x in r)
