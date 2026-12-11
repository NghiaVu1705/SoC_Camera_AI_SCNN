"""icd_sim.py - simulation probes of the RTL with iverilog (second view next to the static extraction).

A probe is a small testbench *generated at run time* (never stored in the package): the DUT's port
list is read from its source, every port becomes a TB signal of the same name, inputs default to 0
(a few documented defaults are applied only when the port exists), and a short program drives the
APB window or the arbiter request channels and prints result lines that the Python side parses.
The file list is the instantiation closure of the DUT over src/rtl_p10, src/rtl_soc, src/rtl_canonical.
Build products go to a temporary directory; nothing is written into the package.

Why it exists: the static extractor identifies signals by name and cannot follow a re-structured
design (the DDR arbiter was re-written during the campaign).  The probes observe behaviour at the
interface the Spec defines: APB read-back values, SCOREBOARD2 bits, HOST_CTRL read-modify-write,
the dependency fault, and the arbiter's native-UI command/address/mask encoding.

Limits: probes use the interface protocols as documented (APB zero-wait CSR, arbiter request/data
channels); a port renamed by another lane makes the TB fail to compile -> the check FAILs with the
compiler message (it is never silently skipped).  Only the behaviours listed in icd_checks_sim.py are
probed; numerics, throughput and full data paths belong to the DV testbenches.
"""
import atexit
import os
import re
import shutil
import subprocess
import sys
import tempfile

from icd_common import Blocked, Missing

sys.dont_write_bytecode = True


class SimEnv(object):
    def __init__(self, rtl):
        self.rtl = rtl
        self.iverilog = shutil.which("iverilog")
        self.vvp = shutil.which("vvp")
        self.tmp = None
        self.cache = {}

    def need_tools(self):
        if not self.iverilog or not self.vvp:
            raise Blocked("iverilog/vvp not found")

    def workdir(self):
        if self.tmp is None:
            self.tmp = tempfile.mkdtemp(prefix="icd_sim_")
            atexit.register(shutil.rmtree, self.tmp, True)
        return self.tmp

    # ------------------------------------------------------------------ DUT plumbing
    def files_for(self, module):
        g, where = self.rtl.graph()
        if module not in where:
            raise Missing("module %s not found in rtl_p10/rtl_soc/rtl_canonical" % module)
        seen, stack = set(), [module]
        while stack:
            n = stack.pop()
            if n in seen:
                continue
            seen.add(n)
            stack.extend(x for x in g.get(n, ()) if x in where)
        return sorted(set(where[n] for n in seen))

    def ports_of(self, module):
        import icd_vlog as V
        g, where = self.rtl.graph()
        mods = V.parse_file(where[module])
        return mods[module].ports

    def dut(self, module, inst="u_dut", defaults=None):
        """(declarations, instantiation, port-name set) for a module; inputs default to 0."""
        ports = self.ports_of(module)
        defaults = dict(defaults or {})
        decl, conn, names = [], [], set()
        for name, direction, width in ports:
            w = width or 1
            rng = "" if w == 1 else "[%d:0] " % (w - 1)
            names.add(name)
            if direction == "input":
                init = defaults.get(name, 0)
                decl.append("reg %s%s = %s;" % (rng, name, ("%d'h%x" % (w, init)) if not isinstance(init, str) else init))
            else:
                decl.append("wire %s%s;" % (rng, name))
            conn.append(".%s(%s)" % (name, name))
        inst_txt = "%s %s (%s);" % (module, inst, ", ".join(conn))
        return "\n".join(decl), inst_txt, names

    def run(self, name, tb_text, module, timeout=120):
        """Compile tb + the closure of `module`; run; -> stdout lines.  Cached per probe name."""
        if name in self.cache:
            r = self.cache[name]
            if isinstance(r, Exception):
                raise r
            return r
        self.need_tools()
        wd = self.workdir()
        tb = os.path.join(wd, name + ".v")
        vvp = os.path.join(wd, name + ".vvp")
        open(tb, "w").write(tb_text)
        files = self.files_for(module)
        try:
            p = subprocess.run([self.iverilog, "-g2012", "-s", "icd_tb", "-o", vvp, tb] + files,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
        except subprocess.TimeoutExpired:
            err = Missing("sim %s: compile timeout" % name)
            self.cache[name] = err
            raise err
        if p.returncode != 0:
            msg = [l for l in p.stderr.decode("utf-8", "replace").splitlines() if "error" in l.lower()]
            err = Missing("sim %s did not compile: %s" % (name, (msg or ["?"])[0][-150:]))
            self.cache[name] = err
            raise err
        try:
            r = subprocess.run([self.vvp, vvp], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
        except subprocess.TimeoutExpired:
            err = Missing("sim %s: run timeout" % name)
            self.cache[name] = err
            raise err
        out = r.stdout.decode("utf-8", "replace").splitlines()
        if r.returncode != 0 or not any(l.startswith("PROBE-DONE") for l in out):
            tail = [l for l in out if l.strip()][-1:] or ["no output"]
            err = Missing("sim %s did not finish: %s" % (name, tail[0][:120]))
            self.cache[name] = err
            raise err
        self.cache[name] = out
        return out


# ----------------------------------------------------------------------------- probe programs

APB_TASKS = r'''
reg [31:0] rd;
task apb_wr(input [11:0] a, input [31:0] d);
begin
    @(posedge clk); #1; psel = 1; pwrite = 1; paddr = a; pwdata = d; penable = 0;
    @(posedge clk); #1; penable = 1;
    @(posedge clk); #1; psel = 0; penable = 0; pwrite = 0;
end
endtask
task apb_rd(input [11:0] a);
begin
    @(posedge clk); #1; psel = 1; pwrite = 0; paddr = a; penable = 0;
    @(posedge clk); #1; penable = 1;
    @(negedge clk); rd = prdata;
    @(posedge clk); #1; psel = 0; penable = 0;
    $display("RD %03h %08h", a, rd);
end
endtask
task load_entry(input is_param, input [6:0] idx, input [127:0] v);
begin
    apb_wr(12'h080, {24'd0, 1'b0, is_param, idx});
    apb_wr(12'h084, v[31:0]);
    apb_wr(12'h084, v[63:32]);
    apb_wr(12'h084, v[95:64]);
    apb_wr(12'h084, v[127:96]);
end
endtask
'''


def csr_probe_tb(sim, desc_ok, desc_dep, param_row, wdt=500):
    """Sequencer probe (CSR + store): reset reads, HOST_CTRL read-modify-write, a job with
    dispatch/busy/fault (SCOREBOARD2), and a job whose dependency is never satisfied."""
    decl, inst, names = sim.dut("eits_p10_sequencer", defaults={"disp_ready": 1, "owner_grant": 1, "quiescent": 1})
    return """`timescale 1ns/1ps
module icd_tb;
%(decl)s
always #5 clk = ~clk;
%(inst)s
%(apb)s
always @(posedge clk) begin
    wload_done <= 1'b0;
    if (wload_req) begin
        repeat (3) @(posedge clk);
        wload_done <= 1'b1;
    end
end
integer t;
initial begin
    #20000000; $display("PROBE-TIMEOUT"); $finish;
end
initial begin
    rst_n = 0;
    repeat (8) @(posedge clk);
    #1 rst_n = 1;
    repeat (4) @(posedge clk);
    // A: reset values
    apb_rd(12'h000); apb_rd(12'h004); apb_rd(12'h008); apb_rd(12'h00C); apb_rd(12'h010); apb_rd(12'h024);
    apb_rd(12'h028); apb_rd(12'h054); apb_rd(12'h06C); apb_rd(12'h074); apb_rd(12'h07C); apb_rd(12'h08C);
    // B: HOST_CTRL read-back and a firmware-style read-modify-write of irq_en
    load_entry(1'b0, 7'd5, 128'hA5A5A5A5_5A5A5A5A_0F0F0F0F_F0F0F0F0);
    apb_rd(12'h088);
    apb_wr(12'h08C, 32'h2);
    apb_rd(12'h08C);
    apb_wr(12'h08C, rd | 32'h2);
    apb_rd(12'h08C);
    apb_rd(12'h088);
    // C: a job: descriptor 0 + parameter row 0, dispatch, busy, then a node fault
    apb_wr(12'h08C, 32'h4);
    load_entry(1'b0, 7'd0, 128'h%(desc_ok)032x);
    load_entry(1'b1, 7'd0, 128'h%(param)032x);
    apb_wr(12'h004, 32'h1);
    apb_wr(12'h014, 32'h1);
    t = 0;
    while (!disp_valid && t < 3000) begin @(posedge clk); t = t + 1; end
    $display("DISP %%0d %%0d", disp_valid, t);
    repeat (12) @(posedge clk);
    apb_rd(12'h064); apb_rd(12'h01C); apb_rd(12'h008);
    #1 ext_fault_code = 8'h09; node_fault = 1;
    @(posedge clk); #1 node_fault = 0;
    repeat (12) @(posedge clk);
    apb_rd(12'h064); apb_rd(12'h01C); apb_rd(12'h068);
    // D: dependency on a node that is never done
    apb_wr(12'h004, 32'h3);
    repeat (6) @(posedge clk);
    apb_wr(12'h004, 32'h1);
    apb_wr(12'h06C, 32'd%(wdt)d);
    load_entry(1'b0, 7'd0, 128'h%(desc_dep)032x);
    apb_wr(12'h014, 32'h2);
    repeat (3500) @(posedge clk);
    apb_rd(12'h01C); apb_rd(12'h008); apb_rd(12'h058);
    $display("PROBE-DONE");
    $finish;
end
endmodule
""" % {"decl": decl, "inst": inst, "apb": APB_TASKS, "desc_ok": desc_ok, "desc_dep": desc_dep,
       "param": param_row, "wdt": wdt}


def parse_rd(lines):
    """-> list of (addr, value) in order, plus DISP info."""
    rds = []
    disp = None
    for l in lines:
        m = re.match(r"RD ([0-9a-fA-F]{3}) ([0-9a-fA-F]{8})", l)
        if m:
            rds.append((int(m.group(1), 16), int(m.group(2), 16)))
        m = re.match(r"DISP (\d+) (\d+)", l)
        if m:
            disp = (int(m.group(1)), int(m.group(2)))
    return rds, disp


def arb_probe_tb(sim):
    decl, inst, names = sim.dut("eits_p10_ddr_arb", defaults={"mi_cmd_ready": 1, "mi_wr_data_rdy": 1,
                                                              "rdata_ready": 0x1F})
    have_rdy = "rdata_ready" in names
    return """`timescale 1ns/1ps
module icd_tb;
%(decl)s
always #5 clk = ~clk;
%(inst)s
reg [31:0] w_cmd, w_addr, w_mask, r_cmd, r_addr;
integer n_cmd = 0, n_mask = 0, t;
reg cmd_q = 0, mask_q = 0;
always @(posedge clk) begin
    cmd_q <= mi_cmd_en;
    mask_q <= mi_wr_data_en;
    if (mi_cmd_en && !cmd_q) begin
        if (n_cmd == 0) begin w_cmd = mi_cmd; w_addr = mi_addr; end
        if (n_cmd == 1) begin r_cmd = mi_cmd; r_addr = mi_addr; end
        n_cmd = n_cmd + 1;
    end
    if (mi_wr_data_en && !mask_q) begin
        if (n_mask == 0) w_mask = mi_wr_data_mask;
        n_mask = n_mask + 1;
    end
end
// answer reads: one data beat three cycles after a read command
always @(posedge clk) begin
    mi_rd_data_valid <= 1'b0;
    if (mi_cmd_en && !cmd_q && n_cmd == 1) begin
        repeat (3) @(posedge clk);
        mi_rd_data <= {8{32'hC3C3C3C3}};
        mi_rd_data_valid <= 1'b1;
        mi_rd_data_end <= 1'b1;
        @(posedge clk);
        mi_rd_data_valid <= 1'b0;
        mi_rd_data_end <= 1'b0;
    end
end
initial begin
    #5000000; $display("PROBE-TIMEOUT"); $finish;
end
initial begin
    rst_n = 0;
    repeat (8) @(posedge clk);
    #1 rst_n = 1;
    repeat (4) @(posedge clk);
    // client 3 (engine write): byte address 0x1020_0040, all bytes written (byte enable = all ones)
    req_addr[3*32 +: 32] = 32'h10200040;
    req_beats[3*8 +: 8] = 8'd1;
    req_tag[3*8 +: 8] = 8'h11;
    req_write[3] = 1'b1;
    wdata[3*256 +: 256] = {8{32'hA5A5A5A5}};
    wmask[3*32 +: 32] = 32'hFFFFFFFF;
    wdata_valid[3] = 1'b1;
    req_valid[3] = 1'b1;
    t = 0;
    while (!req_ready[3] && t < 400) begin @(posedge clk); t = t + 1; end
    @(posedge clk); #1 req_valid[3] = 1'b0;
    t = 0;
    while (n_cmd < 1 && t < 600) begin @(posedge clk); t = t + 1; end
    repeat (20) @(posedge clk);
    #1 wdata_valid[3] = 1'b0;
    // client 2 (engine read): byte address 0x1020_0080
    req_addr[2*32 +: 32] = 32'h10200080;
    req_beats[2*8 +: 8] = 8'd1;
    req_tag[2*8 +: 8] = 8'h22;
    req_write[2] = 1'b0;
    req_valid[2] = 1'b1;
    t = 0;
    while (!req_ready[2] && t < 400) begin @(posedge clk); t = t + 1; end
    @(posedge clk); #1 req_valid[2] = 1'b0;
    t = 0;
    while (n_cmd < 2 && t < 600) begin @(posedge clk); t = t + 1; end
    repeat (30) @(posedge clk);
    $display("ARB n_cmd=%%0d n_mask=%%0d", n_cmd, n_mask);
    if (n_cmd >= 1) $display("ARBW cmd=%%0d addr=%%h", w_cmd, w_addr);
    if (n_cmd >= 2) $display("ARBR cmd=%%0d addr=%%h", r_cmd, r_addr);
    if (n_mask >= 1) $display("ARBM mask=%%h", w_mask);
    $display("PROBE-DONE");
    $finish;
end
endmodule
""" % {"decl": decl, "inst": inst}


def event_probe_tb(sim):
    """eits_p10_event_spool: one header-only event (length 32); the first DDR write is the header beat."""
    decl, inst, names = sim.dut("eits_p10_event_spool", defaults={"wr_ready": 1, "ring_base": 0x30000000})
    return """`timescale 1ns/1ps
module icd_tb;
%(decl)s
always #5 clk = ~clk;
%(inst)s
integer t;
reg got = 0;
always @(posedge clk) begin
    if (wr_valid && wr_ready && !got) begin
        got <= 1;
        $display("EVT addr=%%h data=%%h", wr_addr, wr_data);
    end
end
initial begin
    #2000000; $display("PROBE-TIMEOUT"); $finish;
end
initial begin
    rst_n = 0;
    repeat (8) @(posedge clk);
    #1 rst_n = 1;
    repeat (4) @(posedge clk);
    ev_version = 8'd1; ev_type = 8'd1; ev_len = 16'd32;
    ev_timestamp = 64'h1112131415161718; ev_site = 32'h21222324; ev_track = 32'h31323334; ev_flags = 16'h0005;
    event_valid = 1'b1;
    t = 0;
    while (!event_ready && t < 100) begin @(posedge clk); t = t + 1; end
    @(posedge clk); #1 event_valid = 1'b0;
    repeat (200) @(posedge clk);
    $display("PROBE-DONE");
    $finish;
end
endmodule
""" % {"decl": decl, "inst": inst}


def parse_event(lines):
    for l in lines:
        m = re.match(r"EVT addr=([0-9a-fA-F]+) data=([0-9a-fA-F]+)", l)
        if m:
            return int(m.group(1), 16), bytes.fromhex(m.group(2).zfill(64))[::-1]
    return None


def parse_arb(lines):
    out = {}
    for l in lines:
        m = re.match(r"ARB n_cmd=(\d+) n_mask=(\d+)", l)
        if m:
            out["n_cmd"], out["n_mask"] = int(m.group(1)), int(m.group(2))
        m = re.match(r"ARBW cmd=(\d+) addr=([0-9a-fA-F]+)", l)
        if m:
            out["w_cmd"], out["w_addr"] = int(m.group(1)), int(m.group(2), 16)
        m = re.match(r"ARBR cmd=(\d+) addr=([0-9a-fA-F]+)", l)
        if m:
            out["r_cmd"], out["r_addr"] = int(m.group(1)), int(m.group(2), 16)
        m = re.match(r"ARBM mask=([0-9a-fA-F]+)", l)
        if m:
            out["w_mask"] = int(m.group(1), 16)
    return out
