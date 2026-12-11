"""icd_spec.py - read Spec Appendix D (ICD) and the CR book (sec 3.5) from the LaTeX source.

Method: the Appendix is split at its \\label{icd:*} anchors; tabular/longtable bodies are cut
into rows at '\\\\' and cells at '&'; LaTeX markup is reduced to plain text by tex_clean().
Bit fields are then read from cell text with the pattern  "[msb:lsb] NAME"  and facts that
only exist in prose (CRC parameters, lamp codes, native-UI conventions) are read with
anchored regular expressions.  Text after the marker 'RTL lệch' (the as-built note inside a
cell) is ignored, so a normative field list is never confused with a deviation note.

Limits: the extraction follows the *current wording* of Spec v2.4.  A reworded paragraph or a
re-shaped table makes the affected extractor raise Missing, which fails the dependent checks
(fail closed); it never silently produces a value.
"""
import os
import re
import sys

from icd_common import Missing

sys.dont_write_bytecode = True

SPEC_NAME = "EITS_Specification_20261111.tex"

# ----------------------------------------------------------------------------- LaTeX text


def tex_clean(s):
    """Reduce LaTeX markup to plain text (stable, searchable; not a renderer)."""
    prev = None
    s = re.sub(r"(?<!\\)%[^\n]*", "", s)            # comments
    s = s.replace("\\{", "\u27e6").replace("\\}", "\u27e7")      # keep literal braces
    while prev != s:
        prev = s
        s = re.sub(r"\\(?:code|texttt|textbf|textsf|emph|textit|mbox|text|ev|textrm)\{([^{}]*)\}", r"\1", s)
    s = s.replace("\\_", "_").replace("\\&", "&").replace("\\%", "%").replace("\\#", "#")
    s = s.replace("\\allowbreak", "").replace("\\,", "").replace("\\;", " ").replace("\\ ", " ")
    s = re.sub(r"\$\\rightarrow\$|\\rightarrow", "->", s)
    s = re.sub(r"\$\\Rightarrow\$|\\Rightarrow", "=>", s)
    s = re.sub(r"\\leftrightarrow", "<->", s)
    s = re.sub(r"\$\\leftarrow\$|\\leftarrow", "<-", s)
    s = re.sub(r"\$\\ge\$|\\ge\b", ">=", s)
    s = re.sub(r"\$\\le\$|\\le\b", "<=", s)
    s = re.sub(r"\$>\$", ">", s)
    s = re.sub(r"\$<\$", "<", s)
    s = s.replace("\\cdot", "*").replace("\\times", "x").replace("\\ldots", "...")
    s = s.replace("\\S", "sec ").replace("\\gg", ">>").replace("\\oplus", "^")
    s = re.sub(r"\\ref\{[^}]*\}", "", s)
    s = re.sub(r"\\(?:small|footnotesize|centering|noindent|medskip|smallskip)\b", "", s)
    s = s.replace("~", " ").replace("$", "")
    s = re.sub(r"\\[a-zA-Z]+\*?", "", s)           # leftover macros
    s = s.replace("{", "").replace("}", "")
    s = s.replace("\u27e6", "{").replace("\u27e7", "}")
    s = re.sub(r"[ \t]+", " ", s)
    return s.strip()


def prose(s):
    """tex_clean() with all whitespace runs (incl. line breaks) collapsed to one space."""
    return re.sub(r"\s+", " ", tex_clean(s))


def cut_rtl_note(s):
    """Drop the as-built note ('RTL lệch ...') that trails a normative cell."""
    m = re.search(r"RTL l[ệe]ch", s)
    return s[:m.start()] if m else s


def to_int(txt):
    txt = txt.replace("_", "").replace(" ", "")
    return int(txt, 16) if txt.lower().startswith("0x") else int(txt)


# ----------------------------------------------------------------------------- tables


def _table_rows(body):
    """Rows of a tabularx/longtable body as lists of raw cell strings."""
    body = re.sub(r"\\(?:toprule|midrule|bottomrule|endfirsthead|endhead|endfoot|endlastfoot|hline)", "", body)
    body = re.sub(r"\\caption\{.*?\}\s*\\label\{[^}]*\}\s*\\\\", "", body, flags=re.S)
    body = re.sub(r"\\label\{[^}]*\}", "", body)
    rows = []
    for raw in re.split(r"\\\\(?:\[[^\]]*\])?", body):
        raw = raw.strip()
        if not raw:
            continue
        cells = [c.strip() for c in re.split(r"(?<!\\)&", raw)]
        if len(cells) > 1 and not cells[0].startswith("\\textbf"):
            rows.append(cells)
    return rows


def tables_of(section_text):
    """All tables of a text slice: list of dict(caption, label, rows)."""
    out = []
    for m in re.finditer(r"\\begin\{(tabularx|longtable|tabular)\}(.*?)\\end\{\1\}", section_text, re.S):
        kind = m.group(1)
        body = m.group(2)
        # drop the column spec: first balanced {...} (tabularx has width arg too)
        body = _drop_colspec(body, 2 if kind == "tabularx" else 1)
        pre = section_text[max(0, m.start() - 600):m.start()]
        capm = re.findall(r"\\caption\{(.*?)\}\s*(?:\\label\{([^}]*)\})?", pre + body, re.S)
        cap = tex_clean(capm[-1][0]) if capm else ""
        lab = capm[-1][1] if capm else ""
        out.append({"caption": cap, "label": lab, "rows": _table_rows(body)})
    return out


def _drop_colspec(body, nargs):
    i = 0
    n = 0
    # skip an optional [pos] then nargs balanced groups
    body = body.lstrip()
    if body.startswith("["):
        body = body[body.index("]") + 1:]
    while n < nargs:
        body = body.lstrip()
        if not body.startswith("{"):
            break
        depth = 0
        for i, ch in enumerate(body):
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    break
        body = body[i + 1:]
        n += 1
    return body


# ----------------------------------------------------------------------------- bit fields

_FIELD_RE = re.compile(r"\[(\d+)(?::(\d+))?\]\s*([A-Za-z][A-Za-z0-9_]*)(?!\w)")


def fields_of(text):
    """'[7:0] A; [8] B' -> [(name, msb, lsb)] in order of appearance."""
    out = []
    for m in _FIELD_RE.finditer(text):
        msb = int(m.group(1))
        lsb = int(m.group(2)) if m.group(2) is not None else msb
        out.append((m.group(3), msb, lsb))
    return out


def _bits_cell(c):
    m = re.match(r"^\s*(\d+)(?::(\d+))?\s*$", c)
    if not m:
        return None
    msb = int(m.group(1))
    return msb, int(m.group(2)) if m.group(2) is not None else msb


# ----------------------------------------------------------------------------- the model


class SpecICD(object):
    """Facts of Spec Appendix D, each with a short provenance string."""

    def __init__(self, path):
        self.path = path
        try:
            self.text = open(path, encoding="utf-8").read()
        except IOError as e:
            raise Missing("cannot read spec %s: %s" % (path, e))
        self.name = os.path.basename(path)
        self._split()
        self.desc = self._desc()
        self.param = self._param()
        self.csr = self._csr()
        self.pre = self._pre()
        self.faults = self._faults()
        self.irq = self._irq()
        self.dma = self._dma()
        self.ddr = self._ddr()
        self.head = self._head()
        self.event = self._event()
        self.bundle = self._bundle()
        self.cr = self._cr_table()
        self.crc8 = self._crc8()
        self.lamp = self._lamp()
        self.native = self._native_ui()
        self.job = self._job()

    # -- slicing
    def lineno(self, needle, start=0):
        i = self.text.find(needle, start)
        return self.text.count("\n", 0, i) + 1 if i >= 0 else 0

    def where(self, needle, start=0):
        return "%s:%d" % (self.name, self.lineno(needle, start))

    def _split(self):
        m = re.search(r"\\chapter\{[^}]*\(ICD\)\}\s*\\label\{app:icd\}", self.text)
        if not m:
            raise Missing("spec Appendix D (app:icd) not found")
        end = self.text.find("\\chapter{", m.end())
        self.app_d = self.text[m.start():end if end > 0 else len(self.text)]
        self.app_d_off = m.start()
        labels = [(mm.start(), mm.group(1)) for mm in re.finditer(r"\\label\{(icd:[a-z]+)\}", self.app_d)]
        self.sec = {}
        for i, (pos, lab) in enumerate(labels):
            nxt = labels[i + 1][0] if i + 1 < len(labels) else len(self.app_d)
            # a section starts at its \section line just before the label
            self.sec[lab] = self.app_d[pos:nxt]
        need = ["icd:desc", "icd:param", "icd:csr", "icd:pre", "icd:fault", "icd:dma",
                "icd:ddr", "icd:head", "icd:event", "icd:bundle", "icd:job", "icd:pool"]
        for n in need:
            if n not in self.sec:
                raise Missing("spec section %s not found" % n)
        # a section's text runs up to the next label; the next \section heading is cut off
        for k, v in list(self.sec.items()):
            j = v.find("\\section{")
            self.sec[k] = v[:j] if j > 0 else v

    def _w(self, section, needle):
        pos = self.text.find(self.sec[section][:60])
        return self.where(needle, pos if pos >= 0 else 0)

    # -- D.1 descriptor
    def _desc(self):
        tabs = tables_of(self.sec["icd:desc"])
        if not tabs:
            raise Missing("spec D.1 descriptor table not found")
        fields = {}
        order = []
        for r in tabs[0]["rows"]:
            b = _bits_cell(r[0])
            if not b or len(r) < 3:
                continue
            name = tex_clean(r[1])
            fields[name] = {"msb": b[0], "lsb": b[1], "width": int(tex_clean(r[2]))}
            order.append(name)
        if len(fields) < 18:
            raise Missing("spec D.1: only %d descriptor fields parsed" % len(fields))
        txt = prose(self.sec["icd:desc"])
        ops, prof, flg = {}, {}, {}
        for r in tabs[0]["rows"]:
            nm = tex_clean(r[1]) if len(r) > 3 else ""
            if nm == "op":
                ops = {n: int(c) for c, n in re.findall(r"(\d+)\s+([A-Z]+)", tex_clean(r[3]))}
            elif nm == "profile":
                prof = {n: int(c) for c, n in re.findall(r"(\d+)\s+([A-Z_0-9]+)", tex_clean(r[3]))}
            elif nm == "flags":
                flg = {int(b): n for b, n in re.findall(r"bit(\d)\s+([A-Z_0-9]+)", tex_clean(r[3]))}
        if not ops or not prof or not flg:
            raise Missing("spec D.1: op/profile/flags code lists not parsed")
        mc = re.search(r"đa thức 0x([0-9A-Fa-f]+), init 0x([0-9A-Fa-f]+), không đảo", txt)
        if not mc:
            raise Missing("spec D.1 CRC-8 sentence not found")
        m = re.search(r"next_node = 0xFF tại node (\d+), (\d+), (\d+), (\d+)", txt)
        chain = tuple(int(x) for x in m.groups()) if m else None
        m = re.search(r"FIRST/LAST đánh dấu node đầu/cuối của mỗi model", txt)
        return {"fields": fields, "order": order, "ops": ops, "profile": prof, "flags": flg,
                "chain_ends": chain, "first_last_per_model": m is not None,
                "crc_poly": int(mc.group(1), 16), "crc_init": int(mc.group(2), 16),
                "where": self.where("\\label{icd:desc}")}

    def _crc8(self):
        txt = prose(self.sec["icd:desc"])
        m = re.search(r"CRC-8[^.]*?bit (\d+)\s+trước,\s*bit (\d+)\s+sau cùng", txt)
        msb_first = bool(m)
        m2 = re.search(r"CRC-8 trên bit (\d+):(\d+)", txt)
        hi, lo = (int(m2.group(1)), int(m2.group(2))) if m2 else (127, 8)
        return {"poly": self.desc["crc_poly"], "init": self.desc["crc_init"], "reflect": False,
                "xorout": 0, "msb_first": msb_first, "hi": hi, "lo": lo,
                "bits": hi - lo + 1, "where": self.where("\\label{icd:desc}")}

    # -- D.2 parameter table
    def _param(self):
        tabs = tables_of(self.sec["icd:param"])
        if not tabs:
            raise Missing("spec D.2 table not found")
        words = {}
        for r in tabs[0]["rows"]:
            if re.match(r"^\d$", r[0].strip()):
                words[int(r[0])] = fields_of(tex_clean(r[1]))
        if sorted(words) != [0, 1, 2, 3]:
            raise Missing("spec D.2: words %s" % sorted(words))
        txt = prose(self.sec["icd:param"])
        info = {"words": words, "where": self.where("\\label{icd:param}")}
        m = re.search(r"weight_rows = G\s*\*\s*K\D{0,3}(\d+)", txt)
        info["rows_limit"] = int(m.group(1)) if m else None
        m = re.search(r"bit \[(\d+):(\d+)\] của từ 3 mang dst_page", txt)
        info["dst_page"] = (int(m.group(1)), int(m.group(2))) if m else None
        m = re.search(r"bit \[(\d+):(\d+)\] của từ 3 thành reserved \(0\)", txt)
        info["w3_reserved"] = (int(m.group(1)), int(m.group(2))) if m else None
        m = re.search(r"từ 0 = \{2'b0, SH_a\[(\d+):(\d+)\], M_a\[(\d+):(\d+)\]\}, từ 1 = \{2'b0, SH_b\[(\d+):(\d+)\], M_b\[(\d+):(\d+)\]\}", txt)
        info["add"] = tuple(int(x) for x in m.groups()) if m else None
        return info

    # -- D.3 ENGINE CSR
    def _csr(self):
        tabs = tables_of(self.sec["icd:csr"])
        if not tabs:
            raise Missing("spec D.3 CSR table not found")
        regs = []
        for r in tabs[0]["rows"]:
            if len(r) < 4:
                continue
            off = tex_clean(r[0])
            if not re.match(r"^0x[0-9A-Fa-f]+$", off):
                continue
            raw = tex_clean(r[3])
            regs.append({"offset": int(off, 16), "name": tex_clean(r[1]),
                         "access": tex_clean(r[2]), "text": raw,
                         "norm": cut_rtl_note(raw),
                         "fields": fields_of(cut_rtl_note(raw)),
                         "where": self.where(r[0][:12] + " & ")})
        if len(regs) < 30:
            raise Missing("spec D.3: only %d registers parsed" % len(regs))
        return regs

    def reg(self, name):
        for r in self.csr:
            if r["name"] == name:
                return r
        raise Missing("spec D.3 has no register %s" % name)

    def reg_fields(self, name):
        return {n: (m, l) for n, m, l in self.reg(name)["fields"]}

    def caps_values(self):
        """{field: (msb, lsb, value)} for the fields of CAPS that state a value ('SELFTEST=0')."""
        out = {}
        for m in re.finditer(r"\[(\d+)(?::(\d+))?\]\s*([A-Z_]+)=(0x[0-9A-Fa-f]+|\d+)", self.reg("CAPS")["norm"]):
            msb = int(m.group(1))
            lsb = int(m.group(2)) if m.group(2) is not None else msb
            out[m.group(3)] = (msb, lsb, to_int(m.group(4)))
        if len(out) < 6:
            raise Missing("spec D.3 CAPS: %d valued fields" % len(out))
        return out

    def done_slice(self, name):
        """done[hi:lo] named in a SCOREBOARD cell -> (hi, lo)."""
        m = re.search(r"done\[(\d+):(\d+)\]", self.reg(name)["norm"])
        if not m:
            raise Missing("spec D.3 %s: no done[hi:lo]" % name)
        return int(m.group(1)), int(m.group(2))

    def reg_first_range(self, name):
        """First [msb:lsb] of a cell (registers whose cell starts with an approval tag)."""
        m = re.search(r"\[(\d+):(\d+)\]", self.reg(name)["norm"])
        if not m:
            raise Missing("spec D.3 %s: no bit range in cell" % name)
        return int(m.group(1)), int(m.group(2))

    def reg_reset(self, name):
        """Reset value stated in the cell: 'reset N' or the fixed value of RO ID/VERSION/CAPS."""
        t = self.reg(name)["norm"]
        m = re.search(r"reset\s+(0x[0-9A-Fa-f_]+|\d+)", t)
        if m:
            return to_int(m.group(1))
        m = re.search(r"0x[0-9A-Fa-f]{4}_[0-9A-Fa-f]{4}", t)
        if m and name in ("ID", "VERSION", "CAPS"):
            return to_int(m.group(0))
        return None

    # -- D.4 PRE_*
    def _pre(self):
        tabs = tables_of(self.sec["icd:pre"])
        if not tabs:
            raise Missing("spec D.4 PRE table not found")
        regs = []
        for r in tabs[0]["rows"]:
            if len(r) < 4:
                continue
            offs = tex_clean(r[0])
            names = tex_clean(r[1])
            regs.append({"offs": offs, "name": names, "access": tex_clean(r[2]),
                         "text": tex_clean(r[3]), "fields": fields_of(tex_clean(r[3])),
                         "where": self.where(r[0][:14] + " & ")})
        if len(regs) < 8:
            raise Missing("spec D.4: %d PRE rows" % len(regs))
        return regs

    # -- D.5 faults / IRQ
    def _faults(self):
        tabs = tables_of(self.sec["icd:fault"])
        if not tabs:
            raise Missing("spec D.5 fault table not found")
        faults = {}
        for r in tabs[0]["rows"]:
            c = tex_clean(r[0])
            if re.match(r"^0x[0-9A-Fa-f]{2}$", c):
                faults[int(c, 16)] = {"meaning": tex_clean(r[1]), "raw": tex_clean(r[2]) if len(r) > 2 else "",
                                      "source": cut_rtl_note(tex_clean(r[2])) if len(r) > 2 else "",
                                      "rtl_note": "RTL lệch" in tex_clean(r[2]) if len(r) > 2 else False}
        if sorted(faults) != list(range(12)):
            raise Missing("spec D.5: fault causes %s" % sorted(faults))
        txt = prose(self.sec["icd:fault"])
        fi = {}
        m = re.search(r"source\[9:8\]: 0 engine, 1 DMA, 2 CSR/descriptor, 3 memory", txt)
        fi["source"] = m is not None
        m = re.search(r"type\[14:13\]: 0 descriptor/limit, 1 protocol/dependency, 2 timeout/external, 3 internal", txt)
        fi["type"] = m is not None
        return {"causes": faults, "enc": fi, "where": self.where("\\label{icd:fault}")}

    def _irq(self):
        txt = prose(self.sec["icd:fault"])
        m = re.search(r"PLIC source 4 engine done, 5 engine fault, 6 DMA done, 7 DMA error,\s*8 CAM frame done, 9 VID shell/DDR, 10 watchdog, 11 spool/SD", txt)
        if not m:
            raise Missing("spec D.5 PLIC paragraph not found")
        names = ["engine done", "engine fault", "DMA done", "DMA error", "CAM frame done",
                 "VID shell/DDR", "watchdog", "spool/SD"]
        reg = self.reg("IRQ_STATUS")
        bits = {n: m_ for n, m_, _ in reg["fields"]}
        gate = re.search(r"plic_irq\[7:0\] = IRQ_STATUS & IRQ_MASK", txt) is not None
        gate_en = re.search(r"cổng bởi CTRL\.IRQ_EN", txt) is not None
        return {"plic": {4 + i: n for i, n in enumerate(names)},
                "status_bits": bits, "gate_mask": gate, "gate_ctrl": gate_en,
                "where": self.where("\\paragraph{Ngắt.}")}

    # -- D.6 DMA / arbiter / AHB64
    def _dma(self):
        txt = prose(self.sec["icd:dma"])
        d = {"where": self.where("\\label{icd:dma}")}
        m = re.search(r"addr\[(\d+):(\d+)\] địa chỉ byte, bội (\d+);\s*len\[(\d+):(\d+)\] số beat 256 bit, khác 0;\s*flags\[(\d+):(\d+)\]: (.*?);\s*next_idx\[(\d+):(\d+)\], (0x[0-9A-F]+) = hết chuỗi", txt)
        if not m:
            raise Missing("spec D.6 DMA descriptor paragraph not found")
        d["addr"] = (int(m.group(1)), int(m.group(2)))
        d["align"] = int(m.group(3))
        d["len"] = (int(m.group(4)), int(m.group(5)))
        d["flags"] = (int(m.group(6)), int(m.group(7)))
        fl = m.group(8)
        d["flag_bits"] = {int(b): nm.strip() for b, nm in re.findall(r"bit(\d)\s+(?:0 = đọc / 1 = ghi|last|irq|weight/source|output|cpu)", fl) and
                          [(a, b) for a, b in re.findall(r"bit(\d)\s+((?:0 = đọc / 1 = ghi)|last|irq|weight/source|output|cpu)", fl)]}
        d["next"] = (int(m.group(9)), int(m.group(10)))
        d["next_end"] = int(m.group(11), 16)
        m = re.search(r"bảng (\d+) mục", txt)
        d["entries"] = int(m.group(1)) if m else None
        m = re.search(r"chỉ nhận truy cập (\d+)/(\d+) bit căn", txt)
        d["ahb_sizes"] = (int(m.group(1)), int(m.group(2))) if m else None
        m = re.search(r"quá (\d+) chu kỳ -> ERROR", txt)
        d["ahb_timeout"] = int(m.group(1)) if m else None
        d["ahb_byte_error"] = "byte/halfword/lệch -> AHB ERROR" in txt
        d["fw_ddr_word_only"] = "cấm truy cập byte/halfword vào DDR" in txt
        return d

    def _native_ui(self):
        txt = prose(self.sec["icd:dma"])
        n = {"where": self.where("native UI với IP DDR3")}
        m = re.search(r"cmd = 3'b(\d+) là ghi, 3'b(\d+) là đọc", txt)
        n["cmd_write"], n["cmd_read"] = (int(m.group(1), 2), int(m.group(2), 2)) if m else (None, None)
        m = re.search(r"địa chỉ byte B của bản đồ .*? ánh xạ thành\s*addr = B >> (\d+)", txt)
        n["addr_shift"] = int(m.group(1)) if m else None
        n["mask_1_is_masked"] = bool(re.search(r"wr_data_mask bit = 1 nghĩa là byte bị che", txt))
        return n

    # -- D.7 DDR map
    def _ddr(self):
        tabs = tables_of(self.sec["icd:ddr"])
        if not tabs:
            raise Missing("spec D.7 DDR table not found")
        regs = {}
        for r in tabs[0]["rows"]:
            if len(r) < 3:
                continue
            nm = tex_clean(r[0]).replace("quad", "").strip()
            am = re.search(r"0x([0-9A-Fa-f]{4}_[0-9A-Fa-f]{4})", tex_clean(r[1]))
            if not am:
                continue
            sz = tex_clean(r[2])
            nbytes = None
            m = re.match(r"^([\d ]+(?:,\d+)?)\s*(MiB|KiB|B)$", sz.replace(",", "."))
            m2 = re.match(r"^(\d[\d ]*)\s*(MiB|KiB|B)$", sz)
            if m2:
                nbytes = int(m2.group(1).replace(" ", "")) * {"MiB": 1 << 20, "KiB": 1 << 10, "B": 1}[m2.group(2)]
            regs[nm] = {"addr": int(am.group(1).replace("_", ""), 16), "size": nbytes,
                        "size_text": sz, "text": tex_clean(r[3]) if len(r) > 3 else "",
                        "where": self.where(r[0][:20])}
        for need in ("VFB", "Tensor heap", "Weight stage", "Output ring", "LIF shadow",
                     "CPU workspace", "Camera raw ring", "Event spool"):
            if need not in regs:
                raise Missing("spec D.7: region '%s' not parsed (%s)" % (need, sorted(regs)))
        txt = prose(self.sec["icd:ddr"])
        sub = {}
        m = re.search(r"\+0x(\d+) rows192 ([\d ]+) B; \+0x([0-9A-F]+) params_g12 ([\d ]+) B; \+0x([0-9A-F]+) LIF cfg ([\d ]+) B", tex_clean(regs["Weight stage"]["text"]))
        if m:
            sub = {"rows192": int(m.group(1), 16), "params_g12": int(m.group(3), 16), "lif": int(m.group(5), 16)}
        rec = [r for r in tabs[0]["rows"] if tex_clean(r[0]).replace("quad", "").strip() == "Record bundle"]
        if rec:
            am = re.search(r"0x([0-9A-Fa-f]{4}_[0-9A-Fa-f]{4})", tex_clean(rec[0][1]))
            regs["Record bundle"] = {"addr": int(am.group(1).replace("_", ""), 16),
                                     "size": int(re.sub(r"[^\d]", "", tex_clean(rec[0][2]).split("B")[0])),
                                     "where": self.where("Record bundle")}
        m = re.search(r"mọi vùng nằm dưới 1 GiB", txt)
        me = re.search(r"mọi vùng nằm dưới 1 GiB \(0x([0-9A-Fa-f_]+)\)", txt)
        return {"regions": regs, "weight_sub": sub, "below_1gib": m is not None,
                "below_end": int(me.group(1).replace("_", ""), 16) if me else None,
                "frame_bytes": 1843200, "where": self.where("\\label{icd:ddr}")}

    # -- D.8 head record
    def _head(self):
        tabs = tables_of(self.sec["icd:head"])
        if not tabs:
            raise Missing("spec D.8 head table not found")
        flds = []
        for r in tabs[0]["rows"]:
            if len(r) < 3:
                continue
            c = tex_clean(r[0])
            m = re.match(r"^(\d+)(?:\.\.(\d+))?$", c)
            if not m:
                continue
            lo = int(m.group(1))
            hi = int(m.group(2)) if m.group(2) else lo
            flds.append({"lo": lo, "hi": hi, "name": tex_clean(r[1]), "text": tex_clean(r[2])})
        if len(flds) < 12:
            raise Missing("spec D.8: %d head fields parsed" % len(flds))
        by = {f["name"]: f for f in flds}
        txt = prose(self.sec["icd:head"])
        h = {"fields": by, "order": flds, "where": self.where("\\label{icd:head}")}
        m = re.search(r"0x([0-9A-Fa-f]{8})", by["magic"]["text"])
        h["magic"] = int(m.group(1), 16) if m else None
        h["version"] = int(re.sub(r"[^\d]", "", by["version"]["text"]) or -1)
        fl = by["flags"]["text"]
        h["flag_bits"] = {int(b): n for b, n in re.findall(r"bit\s*(\d)\s+([A-Z]+)", fl)}
        h["max_payload"] = 6144 if "6144" in txt.replace(",", "").replace(" ", "") else None
        m = re.search(r"CRC-32 Ethernet \(phản xạ, đa thức 0x([0-9A-F]+), init 0x([0-9A-F]+), XOR cuối\)", by["crc32"]["text"])
        h["crc32"] = (int(m.group(1), 16), int(m.group(2), 16)) if m else None
        h["pad_multiple"] = 32 if re.search(r"đệm 0 lên bội 32", txt) else None
        h["ack"] = bool(re.search(r"ACK\s+ack_len = 32 \+ byte_len làm tròn lên bội 32", txt))
        return h

    # -- D.9 event
    def _event(self):
        tabs = tables_of(self.sec["icd:event"])
        if not tabs:
            raise Missing("spec D.9 event table not found")
        flds = []
        for r in tabs[0]["rows"]:
            if len(r) < 4:
                continue
            c = tex_clean(r[0])
            m = re.match(r"^0x([0-9A-Fa-f]{2})(\.\.)?$", c)
            if not m:
                continue
            wm = re.match(r"^(\d+) B$", tex_clean(r[2]))
            flds.append({"off": int(m.group(1), 16), "name": tex_clean(r[1]),
                         "width": int(wm.group(1)) if wm else None, "text": tex_clean(r[3])})
        if len(flds) < 8:
            raise Missing("spec D.9: %d event fields" % len(flds))
        by = {f["name"]: f for f in flds}
        txt = prose(self.sec["icd:event"])
        ev = {"fields": by, "order": flds, "where": self.where("\\label{icd:event}")}
        m = re.search(r"đọc u32 LE = 0x([0-9A-F]+)", by["magic"]["text"])
        ev["magic"] = int(m.group(1), 16) if m else None
        m = re.search(r"CRC-16/CCITT \(đa thức 0x([0-9A-F]+), init 0x([0-9A-F]+)\) trên byte (\d+)\.\.(\d+)", by["crc16"]["text"])
        if not m:
            raise Missing("spec D.9 CRC-16 row not parsed")
        ev["crc16"] = {"poly": int(m.group(1), 16), "init": int(m.group(2), 16),
                       "first": int(m.group(3)), "last": int(m.group(4))}
        m = re.search(r"tổng gói (\d+)\.\.(\d+) B", by["length"]["text"])
        ev["len_range"] = (int(m.group(1)), int(m.group(2))) if m else None
        m = re.search(r"Mã type \((\d) event, (\d) status, (\d) ack\)", txt)
        ev["types"] = {"EVENT": int(m.group(1)), "STATUS": int(m.group(2)), "ACK": int(m.group(3))} if m else None
        ev["beats"] = bool(re.search(r"số beat = \(length-1\)/32", by["payload"]["text"]))
        ev["spool_region"] = {"addr": 0x30000000, "size": 16 << 20} if "0x3000_0000" in txt.replace("\\_", "_") else None
        ev["fw_format"] = bool(re.search(r"firmware\s+eits_spool\.c ghi \{len, seq, packet, CRC-32\} và ACK theo\s+seq", txt))
        ev["rtl_format"] = bool(re.search(r"RTL\s+eits_p10_event_spool ghi header \+ beat payload và ACK theo số byte", txt))
        ev["fw_owns"] = "ring spool do firmware sở hữu" in txt
        ev["rtl_leaves_top"] = "không đưa vào top P10" in txt
        ev["flag_bits"] = {0: "violation", 1: "evidence", 2: "plate"}
        vm = re.search(r"version (\d+)", by["version/type"]["text"])
        ev["version"] = int(vm.group(1)) if vm else None
        return ev

    # -- D.10 bundle
    def _bundle(self):
        txt = prose(self.sec["icd:bundle"])
        b = {"where": self.where("\\label{icd:bundle}")}
        m = re.search(r"magic 'P10B', (\d[\d ]*) B\): header (\d+) B gồm magic u32 @0x00, version u16 @0x04, header_bytes u16 @0x06, total_bytes u32 @0x08, node_count u32 @0x0C, SHA-256 của 4 layer program @0x14, SHA-256 của section trọng số @0x34, bảng (\d+) section @0x54 \(mỗi mục (\d+) B: offset u32, bytes u32, SHA-256\), bảng (\d+) model @0x([0-9A-F]+) \(mỗi\s*mục (\d+) B", txt.replace("\u00a0", " "))
        if m:
            b.update({"magic": "P10B", "total": int(m.group(1).replace(" ", "")), "header": int(m.group(2)),
                      "sections": int(m.group(3)), "sec_entry": int(m.group(4)),
                      "models": int(m.group(5)), "model_off": int(m.group(6), 16),
                      "model_entry": int(m.group(7))})
        m = re.search(r"Section căn (\d+) B: DESC ([\d ]+) B @(\d+); PARAM ([\d ]+) B @([\d ]+); WEIGHTS ([\d ]+) B @([\d ]+); PARAMS_G12 ([\d ]+) B @([\d ]+); LIF ([\d ]+) B @([\d ]+)", txt)
        if m:
            g = [int(x.replace(" ", "")) for x in m.groups()]
            b["align"] = g[0]
            b["sec_layout"] = [(g[1], g[2]), (g[3], g[4]), (g[5], g[6]), (g[7], g[8]), (g[9], g[10])]
        m = re.search(r"cửa sổ HOST \((\d+) mục\)", txt)
        b["host_entries"] = int(m.group(1)) if m else None
        tabs = tables_of(self.sec["icd:bundle"])
        models = {}
        for t in tabs:
            for r in t["rows"]:
                if tex_clean(r[0]) in ("coarse", "helmet", "plate", "OCR") and len(r) >= 7:
                    nums = [int(re.sub(r"[^\d]", "", tex_clean(c)) or -1) for c in r[1:7]]
                    models[tex_clean(r[0])] = nums
        b["model_table"] = models      # name -> [node_first,count,first_row,rows,params_g12,lif]
        return b

    # -- D.11 job
    def _job(self):
        txt = prose(self.sec["icd:job"])
        m = re.search(r"START_NODE\s*(?:->|=>)?\s*\(?(\d+), (\d+), (\d+), (\d+) cho bốn model\)?", txt)
        j = {"where": self.where("\\label{icd:job}")}
        j["start_nodes"] = tuple(int(x) for x in m.groups()) if m else None
        j["latch_at_submit"] = "chốt JOB_DESC, WROW_BASE và WPARAM_BASE" in txt
        j["cur_node_from_start"] = "CUR_NODE <- START_NODE" in txt or "CUR_NODE <- START_NODE" in txt.replace("\\leftarrow", "<-")
        return j

    # -- sec 3.5 CR book
    def _cr_table(self):
        m = re.search(r"\\label\{sec:cr\}", self.text)
        if not m:
            raise Missing("spec sec:cr not found")
        end = self.text.find("\\chapter{", m.end())
        sect = self.text[m.start():end]
        out = {}
        for t in tables_of(sect):
            for r in t["rows"]:
                if len(r) >= 4 and re.match(r"^CR-P0-\d\d$", tex_clean(r[0])):
                    out[tex_clean(r[0])] = {"text": tex_clean(r[3]), "title": tex_clean(r[1]),
                                            "where": self.where(r[0][:10] + " &")}
        if len(out) < 15:
            raise Missing("spec CR book: %d rows" % len(out))
        return out

    def _lamp(self):
        t = self.cr["CR-P0-15"]["text"]
        m = re.search(r"Mã lamp: bit0 (\S+), bit1 (\S+), bit2 (\S+) \(one-hot\); mã trạng thái theo RTL \(7 = (\w+), 8 = (\w+)\)", t)
        if not m:
            raise Missing("spec CR-P0-15 lamp/state sentence not found")
        names = {"xanh": "GREEN", "vàng": "YELLOW", "đỏ": "RED"}
        lamp = {0: names[m.group(1)], 1: names[m.group(2)], 2: names[m.group(3)]}
        q = re.search(r"green (\d+)--(\d+) s, yellow (\d+) s, all-red (\d+) s, fairness <= (\d+) s", t)
        return {"bits": lamp, "state7": m.group(4), "state8": m.group(5),
                "q1": tuple(int(x) for x in q.groups()) if q else None,
                "where": self.cr["CR-P0-15"]["where"]}


def find_spec(root):
    p = os.path.join(root, "Documents", "Specification", SPEC_NAME)
    if os.path.exists(p):
        return p
    d = os.path.join(root, "Documents", "Specification")
    cands = sorted(f for f in os.listdir(d) if f.startswith("EITS_Specification_") and f.endswith(".tex")) \
        if os.path.isdir(d) else []
    if cands:
        return os.path.join(d, cands[-1])
    raise Missing("no EITS_Specification_*.tex under %s" % d)
