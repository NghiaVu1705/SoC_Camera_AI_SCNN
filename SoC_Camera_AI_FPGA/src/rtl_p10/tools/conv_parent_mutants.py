#!/usr/bin/env python3
"""conv_parent_mutants.py - negative controls for tb_eits_p10_conv_parent.

Writes deliberately broken copies of src/rtl_p10/eits_p10_conv_parent.v into
an output directory (one file per mutant, module name unchanged).  Every
mutation is an exact text replacement that must match exactly once, so a
change of the RTL that makes an anchor disappear fails loudly instead of
silently producing an unmutated "mutant".

  conv_parent_mutants.py --src eits_p10_conv_parent.v --out DIR
  conv_parent_mutants.py --list

Groups: plan stream (cursor, tail, selector, pool word, plane_words derived from
the command), handshake / phase behaviour (including the events the parent must
ignore: done, release, setup/proof and ready out of phase), fault behaviour, and
independence from the proof record.  Nothing is written inside the package
unless --out points there.
"""

import argparse
import os
import sys

sys.dont_write_bytecode = True

IDX_CLR = ("                        idx_q   <= 10'd0;\n"
           "                        pw_q    <= 12'd0;\n"
           "                        wa_q    <= 12'd0;\n"
           "                        phase_q <= P_CMD;\n")

LATCH_LINE = "                        cmd_q   <= setup_command;\n"
PLANE_LOAD = "                    plane_q <= plane_c;\n"
P_DONE_BLOCK = ("                    if (conv_done_valid)\n"
                "                        phase_q <= P_RET;\n")
P_RET_BLOCK = ("                    if (release_valid)\n"
               "                        phase_q <= P_IDLE;\n")
P_CMD_BLOCK = ("                    if (conv_cmd_ready)\n"
               "                        phase_q <= P_PLAN;\n")
WORDS_ROW = ("    wire [3:0]  words_row = s1 ? 4'd1 : "
             "(tile_w[4:1] + {3'd0, tile_w[0]});\n")

# (name, description, [(old, new), ...])
MUTANTS = [
    # ---- plan stream
    ("s1_stuck_0",
     "s1 hard-wired to 0 (the pre-M1 behaviour)",
     [("    wire        s1        = cmd_q[1898];",
       "    wire        s1        = 1'b0;")]),
    ("tail_never_last_mask",
     "tail is always 16'hFFFF (last_k_mask never applied)",
     [("    wire [15:0] plan_tail = last_k ? last_mask : 16'hFFFF;",
       "    wire [15:0] plan_tail = 16'hFFFF;")]),
    ("tail_on_first_k_block",
     "last_k_mask applied on the first K block instead of the last",
     [("    wire [15:0] plan_tail = last_k ? last_mask : 16'hFFFF;",
       "    wire [15:0] plan_tail = (k_q == 3'd0) ? last_mask : 16'hFFFF;")]),
    ("index_starts_at_1",
     "off-by-one: the PLAN index starts at 1",
     [(IDX_CLR,
       IDX_CLR.replace("idx_q   <= 10'd0;", "idx_q   <= 10'd1;"))]),
    ("index_step_2",
     "off-by-one: the PLAN index advances by 2",
     [("                        idx_q <= idx_q + 10'd1;",
       "                        idx_q <= idx_q + 10'd2;")]),
    ("index_not_cleared",
     "the PLAN index is not cleared when a new command is latched",
     [(IDX_CLR, IDX_CLR.replace("                        idx_q   <= 10'd0;\n", ""))]),
    ("pixel_word_not_cleared",
     "the pool word cursors are not cleared when a new command is latched",
     [(IDX_CLR,
       IDX_CLR.replace("                        pw_q    <= 12'd0;\n", "")
              .replace("                        wa_q    <= 12'd0;\n", ""))]),
    ("selector_full_px",
     "selector = px[3:0] also without S1 (breaks the controller w3 rule)",
     [("    wire [3:0]  selector  = s1 ? px_q : {3'd0, px_q[0]};",
       "    wire [3:0]  selector  = px_q;")]),
    ("row_b_not_gated",
     "row_b/depth_b not zeroed when tail[15:8] == 0",
     [("    wire        use_b     = |plan_tail[15:8];",
       "    wire        use_b     = 1'b1;")]),
    ("word_boundary_s1_wrong",
     "S1 word boundary taken from px[0] instead of px==15",
     [("    wire word_boundary = s1 ? (px_q == 4'd15) : px_q[0];",
       "    wire word_boundary = px_q[0];")]),
    ("row_end_no_word_step",
     "the pool word does not step at the end of a tile row",
     [("    wire [11:0] pw_next   = pw_q + {11'd0, (last_px | word_boundary)};",
       "    wire [11:0] pw_next   = pw_q + {11'd0, word_boundary};")]),
    ("k_step_plane_not_doubled",
     "word_a advances by plane_words instead of 2*plane_words per K block",
     [("    wire [11:0] wa_next_k = wa_q + {4'd0, plane_q, 1'b0};",
       "    wire [11:0] wa_next_k = wa_q + {5'd0, plane_q};")]),
    ("word_b_offset",
     "word_b = word_a + plane_words + 1",
     [("    wire [11:0] word_b    = wa_q + {5'd0, plane_q};",
       "    wire [11:0] word_b    = wa_q + {5'd0, plane_q} + 12'd1;")]),
    ("stops_after_first_row",
     "the plan ends after the first tile row (too few records)",
     [("                            if (last_px && last_py)\n"
       "                                phase_q <= P_DONE;",
       "                            if (last_px)\n"
       "                                phase_q <= P_DONE;")]),
    ("px_wraps_one_late",
     "the pixel column wraps one pixel late (too many pixels per row)",
     [("    wire last_px = ({1'b0, px_q} + 5'd1 == tile_w);",
       "    wire last_px = ({1'b0, px_q} + 5'd2 == tile_w);")]),
    ("advance_without_ready",
     "the cursor advances on conv_plan_valid alone (record changes while stalled)",
     [("    wire plan_fire = plan_v && conv_plan_ready;",
       "    wire plan_fire = plan_v;")]),
    ("cmd_record_live",
     "conv_cmd_record follows the live setup_command instead of the latch",
     [("    assign conv_cmd_record      = cmd_q;",
       "    assign conv_cmd_record      = setup_command;")]),
    ("certified_low",
     "conv_plan_certified stuck 0 (controller w5)",
     [("    assign conv_plan_certified  = plan_v;",
       "    assign conv_plan_certified  = 1'b0;")]),
    ("plan_valid_all_kinds",
     "conv_plan_valid also for non-DENSE commands",
     [("    wire plan_v    = (phase_q == P_PLAN) && dense;",
       "    wire plan_v    = (phase_q == P_PLAN);")]),
    ("lease_generation_swapped",
     "source_lease and source_generation fields swapped",
     [("                                   cmd_q[1575:1512],   // source lease\n"
       "                                   cmd_q[1827:1764],   // source generation\n",
       "                                   cmd_q[1827:1764],   // source lease\n"
       "                                   cmd_q[1575:1512],   // source generation\n")]),
    # ---- plane_words derived from the command (IF-A: the proof is never read)
    ("plane_from_proof",
     "plane_words taken from proof_record[1709:1698] at the latch edge (the pre-fix behaviour)",
     [(LATCH_LINE, LATCH_LINE + "                        plane_q <= proof_record[1704:1698];\n"),
      (PLANE_LOAD, "")]),
    ("plane_xor_proof_bits",
     "plane_words derived from the command but XORed with proof_record[6:0]",
     [(PLANE_LOAD, "                    plane_q <= plane_c ^ proof_record[6:0];\n")]),
    ("plane_not_loaded",
     "plane_words never loaded (stuck 0)",
     [(PLANE_LOAD, "")]),
    ("plane_s1_uses_s8_words_row",
     "words_row of a DENSE S1 command computed with the S8 formula ceil(tw/2)",
     [(WORDS_ROW,
       "    wire [3:0]  words_row = (tile_w[4:1] + {3'd0, tile_w[0]});\n")]),
    ("plane_floor_words_row",
     "words_row = floor(tw/2) instead of ceil(tw/2) (wrong for odd tile_w)",
     [(WORDS_ROW,
       "    wire [3:0]  words_row = s1 ? 4'd1 : tile_w[4:1];\n")]),
    ("plane_uses_tile_w",
     "plane_words = tile_w * words_row instead of tile_h * words_row",
     [("    wire [6:0]  plane_c   = tile_h * words_row;",
       "    wire [6:0]  plane_c   = tile_w * words_row;")]),
    ("proof_gates_latch",
     "the latch additionally needs a non-zero proof_record[7:0]",
     [("    wire latch_cmd = (phase_q == P_IDLE) && setup_valid && proof_valid;",
       "    wire latch_cmd = (phase_q == P_IDLE) && setup_valid && proof_valid &&\n"
       "                     (proof_record[7:0] != 8'd0);")]),
    # ---- handshake: behaviour the review found unpinned
    ("done_accepted_in_plan",
     "conv_done_valid also accepted in P_PLAN (early done ends the command)",
     [("                P_PLAN: begin\n"
       "                    if (!dense) begin\n",
       "                P_PLAN: begin\n"
       "                    if (conv_done_valid) begin\n"
       "                        phase_q <= P_RET;\n"
       "                    end else if (!dense) begin\n")]),
    ("done_needs_registry_level",
     "conv_done_valid ignored while release_valid is high",
     [(P_DONE_BLOCK,
       "                    if (conv_done_valid && !release_valid)\n"
       "                        phase_q <= P_RET;\n")]),
    ("fault_clears_at_latch",
     "the sticky fault is cleared when the next command is latched",
     [(LATCH_LINE, LATCH_LINE + "                        fault_q <= 1'b0;\n")]),
    ("release_accepted_in_done",
     "release_valid accepted in P_DONE (skips the done handshake)",
     [(P_DONE_BLOCK,
       P_DONE_BLOCK + "                    else if (release_valid)\n"
                      "                        phase_q <= P_IDLE;\n")]),
    ("latch_in_ret",
     "setup+proof latched in P_RET together with the release",
     [(P_RET_BLOCK,
       "                    if (release_valid) begin\n"
       "                        phase_q <= P_IDLE;\n"
       "                        if (setup_valid && proof_valid) begin\n"
       "                            cmd_q   <= setup_command;\n"
       "                            px_q    <= 4'd0;\n"
       "                            py_q    <= 3'd0;\n"
       "                            k_q     <= 3'd0;\n"
       "                            idx_q   <= 10'd0;\n"
       "                            pw_q    <= 12'd0;\n"
       "                            wa_q    <= 12'd0;\n"
       "                            phase_q <= P_CMD;\n"
       "                        end\n"
       "                    end\n")]),
    ("plan_fire_in_cmd",
     "the PLAN index advances on conv_plan_ready while the parent is still in P_CMD",
     [(P_CMD_BLOCK,
       "                    if (conv_plan_ready)\n"
       "                        idx_q <= idx_q + 10'd1;\n" + P_CMD_BLOCK)]),
    ("setup_ready_in_ret",
     "setup_ready also high in P_RET (the pre-F9 behaviour)",
     [("    assign setup_ready          = (phase_q == P_IDLE);",
       "    assign setup_ready          = (phase_q == P_IDLE) || (phase_q == P_RET);")]),
    ("setup_ready_in_cmd",
     "setup_ready also high in P_CMD",
     [("    assign setup_ready          = (phase_q == P_IDLE);",
       "    assign setup_ready          = (phase_q == P_IDLE) || (phase_q == P_CMD);")]),
    ("registry_low_in_ret",
     "conv_cmd_registry_valid drops in P_RET (controller w6 would fault)",
     [("    assign conv_cmd_registry_valid = (phase_q != P_IDLE);",
       "    assign conv_cmd_registry_valid = (phase_q != P_IDLE) && (phase_q != P_RET);")]),
    ("release_ready_in_done",
     "release_ready already high in P_DONE",
     [("    assign release_ready        = (phase_q == P_RET);",
       "    assign release_ready        = (phase_q == P_RET) || (phase_q == P_DONE);")]),
    ("accepted_in_cmd",
     "command_accepted already high in P_CMD",
     [("    assign command_accepted     = (phase_q == P_PLAN) ||",
       "    assign command_accepted     = (phase_q == P_CMD) || (phase_q == P_PLAN) ||")]),
    ("cmd_valid_in_plan_nondense",
     "conv_cmd_valid also high in the P_PLAN cycle of a non-DENSE command",
     [("    assign conv_cmd_valid       = (phase_q == P_CMD);",
       "    assign conv_cmd_valid       = (phase_q == P_CMD) || ((phase_q == P_PLAN) && !dense);")]),
    ("plan_valid_in_done",
     "conv_plan_valid stays high in P_DONE of a DENSE command",
     [("    assign conv_plan_valid      = plan_v;",
       "    assign conv_plan_valid      = plan_v || ((phase_q == P_DONE) && dense);")]),
    # ---- fault behaviour
    ("fault_never_set",
     "setup without proof does not raise the fault",
     [("                        fault_q <= 1'b1;",
       "                        fault_q <= fault_q;")]),
    ("fault_not_cleared_by_reset",
     "the sticky fault survives a reset",
     [("            cmd_q   <= 3312'd0;\n"
       "            fault_q <= 1'b0;\n",
       "            cmd_q   <= 3312'd0;\n")]),
    ("latch_on_setup_only",
     "the latch needs setup_valid only (proof_valid ignored)",
     [("    wire latch_cmd = (phase_q == P_IDLE) && setup_valid && proof_valid;",
       "    wire latch_cmd = (phase_q == P_IDLE) && setup_valid;")]),
    ("latch_on_proof_only",
     "the latch needs proof_valid only (setup_valid ignored)",
     [("    wire latch_cmd = (phase_q == P_IDLE) && setup_valid && proof_valid;",
       "    wire latch_cmd = (phase_q == P_IDLE) && proof_valid;")]),
    ("fault_on_setup_while_busy",
     "setup+proof offered while busy raises the fault (review item R2(a), refused: breaks valid/ready sources)",
     [("            case (phase_q)\n"
       "                P_IDLE: begin\n",
       "            if (phase_q != P_IDLE && setup_valid && proof_valid)\n"
       "                fault_q <= 1'b1;\n"
       "            case (phase_q)\n"
       "                P_IDLE: begin\n")]),
    ("fault_on_early_done",
     "conv_done_valid in CMD or DENSE PLAN raises the fault (review item R2(b), deferred)",
     [("            case (phase_q)\n"
       "                P_IDLE: begin\n",
       "            if (conv_done_valid && (phase_q == P_CMD || (phase_q == P_PLAN && dense)))\n"
       "                fault_q <= 1'b1;\n"
       "            case (phase_q)\n"
       "                P_IDLE: begin\n")]),
    # ---- hangs
    ("done_ignored",
     "conv_done_valid ignored (hang)",
     [(P_DONE_BLOCK,
       "                    if (1'b0)\n"
       "                        phase_q <= P_RET;\n")]),
    ("release_ignored",
     "release_valid ignored (hang)",
     [(P_RET_BLOCK,
       "                    if (1'b0)\n"
       "                        phase_q <= P_IDLE;\n")]),
]


def apply(src, repls, name):
    out = src
    for old, new in repls:
        n = out.count(old)
        if n != 1:
            raise SystemExit("conv_parent_mutants: mutant %s: anchor matches %d times "
                             "(expected 1):\n%s" % (name, n, old))
        out = out.replace(old, new)
    if out == src:
        raise SystemExit("conv_parent_mutants: mutant %s did not change the source" % name)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src")
    ap.add_argument("--out")
    ap.add_argument("--list", action="store_true")
    args = ap.parse_args()
    if args.list:
        for name, desc, _ in MUTANTS:
            print("%-30s %s" % (name, desc))
        return 0
    if not args.src or not args.out:
        ap.error("--src and --out are required")
    with open(args.src, "r", encoding="utf-8") as f:
        src = f.read()
    os.makedirs(args.out, exist_ok=True)
    for name, desc, repls in MUTANTS:
        text = apply(src, repls, name)
        path = os.path.join(args.out, "mut_%s.v" % name)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        print("%s  %s" % (path, desc))
    print("conv_parent_mutants: %d mutants written" % len(MUTANTS))
    return 0


if __name__ == "__main__":
    sys.exit(main())
