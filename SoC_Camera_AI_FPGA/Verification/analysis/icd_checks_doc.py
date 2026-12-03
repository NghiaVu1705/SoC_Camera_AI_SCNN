"""icd_checks_doc.py - ICD-420..429: the machine-read documents against Spec Appendix D.

INTERFACE.md (src/rtl_p10) and Verification/csr_docs/ENGINE_CSR_V0.md are read by other tools
(check_p10_interface.py, check_regs.py); the Spec wins where they differ.  Only the register
tables are compared: names and offsets.
"""
import os
import re
import sys

from icd_common import Hx, Missing, Val, register
from icd_ctx import tri

sys.dont_write_bytecode = True


def _md_rows(path, stop=None):
    """{name: (offset, line)} from '| 0x064 | SCOREBOARD2 |' rows and '- 0x080 `HOST_IDX`' bullets;
    reading stops at the first line matching `stop` (ENGINE_CSR_V0.md continues with the SYS block)."""
    if not os.path.exists(path):
        raise Missing("%s not found" % path)
    out = {}
    for ln, line in enumerate(open(path, encoding="utf-8"), 1):
        if stop and re.match(stop, line):
            break
        m = re.match(r"^\|\s*(0x[0-9A-Fa-f]+)\s*\|\s*([A-Z0-9_]+)\s*\|", line) or \
            re.match(r"^-\s*(0x[0-9A-Fa-f]+)\s*`([A-Z0-9_]+)`", line)
        if m:
            out[m.group(2)] = (int(m.group(1), 16), ln)
    return out


@register(420, "INTERFACE.md lists every ENGINE CSR of Spec D.3 at the same offset", section="doc", ref="Spec D.3, P10-06",
          tags=("AD:DOC_INTERFACE",))
def _c420(ctx):
    def sp():
        return Val("%d registers" % len(ctx.spec.csr), ctx.spec.reg("ID")["where"])

    def rt():
        doc = _md_rows(os.path.join(ctx.fpga, "src", "rtl_p10", "INTERFACE.md"))
        bad = []
        for r in ctx.spec.csr:
            e = doc.get(r["name"])
            if e is None:
                bad.append("%s missing" % r["name"])
            elif e[0] != r["offset"]:
                bad.append("%s at 0x%03X" % (r["name"], e[0]))
        return Val("%d registers" % len(ctx.spec.csr) if not bad else "%d of %d: %s" % (
            len(bad), len(ctx.spec.csr), ", ".join(bad[:5])), "INTERFACE.md")
    return tri(spec=sp, rtl=rt)


@register(421, "csr_docs/ENGINE_CSR_V0.md registers (V0.9 compatibility set) keep the Spec D.3 offsets", section="doc", ref="Spec D.3")
def _c421(ctx):
    def sp():
        names = [r["name"] for r in ctx.spec.csr if r["offset"] <= 0x044]
        return Val("%d registers" % len(names), ctx.spec.reg("ID")["where"])

    def rt():
        doc = _md_rows(os.path.join(ctx.fpga, "Verification", "csr_docs", "ENGINE_CSR_V0.md"), stop=r"^## 3\.")
        bad = []
        n = 0
        for r in ctx.spec.csr:
            if r["offset"] > 0x044:
                continue
            n += 1
            e = doc.get(r["name"])
            if e is None:
                bad.append("%s missing" % r["name"])
            elif e[0] != r["offset"]:
                bad.append("%s at 0x%03X" % (r["name"], e[0]))
        return Val("%d registers" % n if not bad else "%d of %d: %s" % (len(bad), n, ", ".join(bad[:5])),
                   "csr_docs/ENGINE_CSR_V0.md")
    return tri(spec=sp, rtl=rt)
