#!/usr/bin/env python3
"""Generate admission/guard smoke TBs for the three large controllers.

A full legal session for these modules needs the P10 parent/child and hub
integration records; that is Phase 2-4 work. These TBs are self-checking at the
boundary that a standalone module can prove today: reset state, documented
admission fault code, and the F/K gating of public handshakes. They never
fabricate a PASS for the full cursor flow; DV_STATUS records the open part.

Usage: gen_controller_smoke_tb.py (writes ../../unit/<module>/tb_<module>.v)
"""
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.abspath(os.path.join(HERE, "..", "..", "src", "rtl_canonical"))
OUT = os.path.abspath(os.path.join(HERE, "..", "unit"))
DECL = re.compile(
    r"^(input|output)\s+(?:wire|reg)\s*(?:signed\s*)?(\[[^\]]*\])?\s*(\w+)$")

STIM = {}

STIM["eits_conv_tile_controller"] = r"""
        // idle state after reset
        checks = checks + 1;
        if (obs_W !== 1'b0 || obs_O !== 1'b0 || obs_current_code !== 8'd0 ||
            done_valid !== 1'b0 || out_write_valid !== 1'b0 ||
            num_conv_rq_req_valid !== 1'b0 || weight_retire_valid !== 1'b0) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_TILE_CONTROLLER: MISMATCH idle W=%b O=%b code=%0d",
                obs_W, obs_O, obs_current_code);
        end
        // zero command is intrinsically invalid -> code 1
        @(negedge clk); cmd_valid = 1; cmd_config = 0; cmd_registry_valid = 0;
        @(posedge clk);
        checks = checks + 1;
        if (obs_W !== 1'b1 || obs_current_code !== 8'd1 ||
            obs_record_origin !== 2'd1 || obs_command_valid !== 1'b1) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_TILE_CONTROLLER: MISMATCH cmd fault W=%b code=%0d origin=%0d",
                obs_W, obs_current_code, obs_record_origin);
        end
        @(negedge clk); cmd_valid = 0;
        // PLAN without an accepted COMMAND -> code 4
        rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        @(negedge clk); plan_valid = 1; plan_record = 0; plan_certified = 0;
        @(posedge clk);
        checks = checks + 1;
        if (obs_W !== 1'b1 || obs_current_code !== 8'd4 || obs_plan_valid !== 1'b1) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_TILE_CONTROLLER: MISMATCH plan fault W=%b code=%0d",
                obs_W, obs_current_code);
        end
        @(negedge clk); plan_valid = 0;
        // F gates every public handshake; candidate capacity is not a public grant
        rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        @(negedge clk); guard_failed = 1; cmd_valid = 1; cmd_config = 0;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (done_valid !== 1'b0 || out_write_valid !== 1'b0 ||
            num_conv_rq_req_valid !== 1'b0 || weight_retire_valid !== 1'b0) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_TILE_CONTROLLER: MISMATCH F gating");
        end
        @(negedge clk); guard_failed = 0; cmd_valid = 0;
        @(negedge clk); guard_kill = 1;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (done_valid !== 1'b0 || out_write_valid !== 1'b0 ||
            num_conv_rq_req_valid !== 1'b0) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_TILE_CONTROLLER: MISMATCH K gating");
        end
        @(negedge clk); guard_kill = 0;
"""

STIM["eits_add_pair_controller"] = r"""
        // idle state after reset
        checks = checks + 1;
        if (phase !== 3'd0 || fault !== 1'b0 || numeric_empty !== 1'b1 ||
            producer_join_idle !== 1'b1 || obs_W !== 1'b0 ||
            obs_current_code !== 8'd0 || cmd_ready !== 1'b0) begin
            errors = errors + 1;
            $display("TB_EITS_ADD_PAIR_CONTROLLER: MISMATCH idle phase=%0d fault=%b empty=%b W=%b",
                phase, fault, numeric_empty, obs_W);
        end
        // zero config violates the frozen 24/40, 48/80, 96/160 schema -> code 1
        @(negedge clk); cmd_valid = 1; cmd_config = 0;
        @(posedge clk);
        checks = checks + 1;
        if (obs_W !== 1'b1 || obs_current_code !== 8'd1 || phase !== 3'd0) begin
            errors = errors + 1;
            $display("TB_EITS_ADD_PAIR_CONTROLLER: MISMATCH schema fault W=%b code=%0d phase=%0d",
                obs_W, obs_current_code, phase);
        end
        @(negedge clk); cmd_valid = 0;
        // schema-valid shape with an empty reference set -> code 2
        rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        cmd_config = 1962'd0;
        cmd_config[87:72] = 16'd32;      // channels
        cmd_config[103:88] = 16'd0;      // base
        cmd_config[119:104] = 16'd24;    // h
        cmd_config[135:120] = 16'd40;    // w
        cmd_config[151:136] = 16'd0;     // y
        cmd_config[167:152] = 16'd0;     // x
        cmd_config[183:168] = 16'd8;     // th
        cmd_config[199:184] = 16'd16;    // tw (w-x = 40 -> 16)
        cmd_config[215:200] = 16'd960;   // plane
        cmd_config[224:216] = 9'd128;    // t = tw*8
        cmd_config[238:227] = 12'hfff;   // mask
        @(negedge clk); cmd_valid = 1;
        @(posedge clk);
        checks = checks + 1;
        if (obs_W !== 1'b1 || obs_current_code !== 8'd2) begin
            errors = errors + 1;
            $display("TB_EITS_ADD_PAIR_CONTROLLER: MISMATCH numeric-ref fault W=%b code=%0d",
                obs_W, obs_current_code);
        end
        @(negedge clk); cmd_valid = 0; cmd_config = 0;
        // F blocks the public command grant
        rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        @(negedge clk); guard_failed = 1; cmd_valid = 1; cmd_config = 0;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (cmd_ready !== 1'b0 || done_valid !== 1'b0) begin
            errors = errors + 1;
            $display("TB_EITS_ADD_PAIR_CONTROLLER: MISMATCH F gating ready=%b", cmd_ready);
        end
        @(negedge clk); guard_failed = 0; cmd_valid = 0;
        @(negedge clk); guard_kill = 1;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (cmd_ready !== 1'b0 || done_valid !== 1'b0 || fault !== 1'b1) begin
            errors = errors + 1;
            $display("TB_EITS_ADD_PAIR_CONTROLLER: MISMATCH K gating ready=%b fault=%b",
                cmd_ready, fault);
        end
        @(negedge clk); guard_kill = 0;
"""

STIM["eits_conv_parent_adapter"] = r"""
        // idle state after reset
        checks = checks + 1;
        if (adapter_phase !== 2'd0 || obs_W !== 1'b0 || obs_O !== 1'b0 ||
            obs_current_code !== 8'd0 || setup_ready !== 1'b0 ||
            conv_cmd_valid !== 1'b0) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_PARENT_ADAPTER: MISMATCH idle phase=%0d W=%b code=%0d",
                adapter_phase, obs_W, obs_current_code);
        end
        // PROOF without SETUP in EMPTY is W1 -> code 1 (documented rule)
        @(negedge clk); proof_valid = 1; proof_record = 0;
        @(posedge clk);
        checks = checks + 1;
        if (obs_W !== 1'b1 || obs_current_code !== 8'd1 || adapter_phase !== 2'd0) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_PARENT_ADAPTER: MISMATCH proof-only W=%b code=%0d phase=%0d",
                obs_W, obs_current_code, adapter_phase);
        end
        @(negedge clk); proof_valid = 0;
        // RELEASE in EMPTY -> code 6
        rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        @(negedge clk); release_valid = 1; release_record = 0;
        @(posedge clk);
        checks = checks + 1;
        if (obs_W !== 1'b1 || obs_current_code !== 8'd6) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_PARENT_ADAPTER: MISMATCH release fault W=%b code=%0d",
                obs_W, obs_current_code);
        end
        @(negedge clk); release_valid = 0;
        // F/K gate the public grant even with a setup offer
        rst_n = 0; repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        @(negedge clk); guard_failed = 1; setup_valid = 1; setup_command = 0;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (setup_ready !== 1'b0 || conv_cmd_valid !== 1'b0 ||
            release_ready !== 1'b0) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_PARENT_ADAPTER: MISMATCH F gating ready=%b cmd=%b",
                setup_ready, conv_cmd_valid);
        end
        @(negedge clk); guard_failed = 0; setup_valid = 0;
        @(negedge clk); guard_kill = 1;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (setup_ready !== 1'b0 || release_ready !== 1'b0) begin
            errors = errors + 1;
            $display("TB_EITS_CONV_PARENT_ADAPTER: MISMATCH K gating");
        end
        @(negedge clk); guard_kill = 0;
"""


def parse_ports(path, module):
    text = open(path).read()
    m = re.search(r"module\s+" + re.escape(module) + r"\s*(?:#\s*\([^;]*?\))?\s*\((.*?)\);",
                  text, re.S)
    if not m:
        raise SystemExit("cannot parse module %s" % module)
    ports = []
    for raw in m.group(1).split(","):
        raw = raw.strip()
        if not raw:
            continue
        d = DECL.match(raw)
        if not d:
            raise SystemExit("unparsed port in %s: %r" % (module, raw))
        direction, rng, name = d.groups()
        if rng:
            hi, lo = rng.strip("[]").split(":")
            width = int(hi) - int(lo) + 1
        else:
            width = 1
        ports.append((direction, width, name))
    return ports


def decl(direction, width, name):
    if direction == "input":
        base = "reg"
    else:
        base = "wire"
    if width == 1:
        return "    %s %s = 0;" % (base, name) if base == "reg" else "    wire %s;" % name
    return "    %s [%d:0] %s = 0;" % (base, width - 1, name) if base == "reg" else \
        "    wire [%d:0] %s;" % (width - 1, name)


def gen(module):
    ports = parse_ports(os.path.join(RTL, module + ".v"), module)
    lines = []
    lines.append("// GENERATED by Verification/analysis/gen_controller_smoke_tb.py")
    lines.append("// Admission-fault + F/K smoke; the full cursor flow needs P10 integration.")
    lines.append("`timescale 1ns/1ps")
    lines.append("module tb_%s;" % module)
    lines.append("    reg clk = 0;")
    lines.append("    integer checks = 0, errors = 0;")
    lines.append("    always #5 clk = ~clk;")
    lines.append("")
    for d, w, n in ports:
        if n == "clk":
            continue
        lines.append(decl(d, w, n))
    lines.append("")
    lines.append("    %s u_dut (" % module)
    for d, w, n in ports:
        lines.append("        .%s(%s)," % (n, n))
    lines[-1] = lines[-1].rstrip(",")
    lines.append("    );")
    lines.append("")
    lines.append("    initial begin")
    lines.append("        rst_n = 0;")
    lines.append("        repeat (4) @(posedge clk);")
    lines.append("        @(negedge clk); rst_n = 1;")
    lines.append("        repeat (2) @(posedge clk);")
    lines.append(STIM[module])
    lines.append("        if (errors == 0) $display(\"TB_%s: PASS checks=%%0d errors=0\", checks);"
                 % module.upper())
    lines.append("        else $display(\"TB_%s: FAIL checks=%%0d errors=%%0d\", checks, errors);"
                 % module.upper())
    lines.append("        $finish;")
    lines.append("    end")
    lines.append("    initial begin #2000000;")
    lines.append('        $display("TB_%s: FAIL watchdog"); $fatal(1);' % module.upper())
    lines.append("    end")
    lines.append("endmodule")
    d = os.path.join(OUT, module)
    os.makedirs(d, exist_ok=True)
    path = os.path.join(d, "tb_%s.v" % module)
    open(path, "w").write("\n".join(lines) + "\n")
    print("wrote %s (%d ports)" % (path, len(ports)))


if __name__ == "__main__":
    for m in STIM:
        gen(m)
