// mem_cases.v - fixtures of mem_style_lint.py (read by p10_lint_selftest.py; not part of any RTL list).
// Syntax of the p10lint-case / p10lint-mutate lines: see cdc_cases.v.  Extra case keys of this file:
//   args=<extra tool arguments, e.g. --top mem_gen_style --param mem_gen_style.STYLE=0>   warn=<rule ids that must appear as WARN>
//   inst=1  (the rules are looked up in the instance table instead of the inventory)
//
// ---------------------------------------------------------------------------------------------------------------
// base 1: BSRAM array, synchronous write, read through an output register (clocked read): the accepted style
module mem_bram_clk #(
    parameter integer W = 36,
    parameter integer D = 512
) (
    input  wire         clk,
    input  wire         we,
    input  wire [8:0]   wa,
    input  wire [W-1:0] wd,
    input  wire [8:0]   ra,
    input  wire         clr,
    output reg  [W-1:0] q
);
    (* syn_ramstyle = "block_ram" *)
    reg [W-1:0] mem [0:D-1];
    always @(posedge clk) begin
        if (we) mem[wa] <= wd;
        q <= mem[ra];
    end
endmodule

// p10lint-case: id=mem_clean_block_clocked_read tool=mem top=mem_bram_clk expect=PASS
//
// p10lint-case: id=mem_mut_distributed_attr tool=mem top=mem_bram_clk expect=FAIL rules=MR-a
// p10lint-mutate: (* syn_ramstyle = "block_ram" *) ==> (* syn_ramstyle = "distributed_ram" *)
//
// p10lint-case: id=mem_mut_distributed_synthesis_comment tool=mem top=mem_bram_clk expect=FAIL rules=MR-a
// p10lint-mutate: (* syn_ramstyle = "block_ram" *) ==> (* syn_preserve = 1 *)
// p10lint-mutate: reg [W-1:0] mem [0:D-1]; ==> reg [W-1:0] mem [0:D-1] /* synthesis syn_ramstyle="distributed_ram" */;
//
// p10lint-case: id=mem_mut_missing_attribute tool=mem top=mem_bram_clk expect=FAIL rules=MR-b
// p10lint-mutate: (* syn_ramstyle = "block_ram" *) ==> (* syn_preserve = 1 *)
//
// p10lint-case: id=mem_mut_foreign_spelling tool=mem top=mem_bram_clk expect=FAIL rules=MR-b
// p10lint-mutate: (* syn_ramstyle = "block_ram" *) ==> (* ram_style = "block" *)
//
// p10lint-case: id=mem_mut_foreign_distributed tool=mem top=mem_bram_clk expect=FAIL rules=MR-a,MR-b
// p10lint-mutate: (* syn_ramstyle = "block_ram" *) ==> (* ram_style = "distributed" *)
//
// p10lint-case: id=mem_mut_loop_write tool=mem top=mem_bram_clk expect=FAIL rules=MR-c2
// p10lint-mutate: reg [W-1:0] mem [0:D-1]; ==> reg [W-1:0] mem [0:D-1]; integer i;
// p10lint-mutate: q <= mem[ra]; ==> q <= mem[ra]; if (clr) for (i = 0; i < D; i = i + 1) mem[i] <= {W{1'b0}};
//
// p10lint-case: id=mem_warn_registers_above_threshold tool=mem top=mem_bram_clk expect=PASS warn=MR-d
// p10lint-mutate: (* syn_ramstyle = "block_ram" *) ==> (* syn_ramstyle = "registers" *)
//
// ---------------------------------------------------------------------------------------------------------------
// base 2: BSRAM array read through a registered address in a continuous assign (SUG550 5.16 example 3)
module mem_bram_regaddr (
    input  wire        clk,
    input  wire        we,
    input  wire [8:0]  wa,
    input  wire [35:0] wd,
    input  wire [8:0]  ra_next,
    output wire [35:0] q
);
    (* syn_ramstyle = "block_ram" *) reg [35:0] mem [0:511];
    reg [8:0] ra_q;
    always @(posedge clk) begin
        if (we) mem[wa] <= wd;
        ra_q <= ra_next;
    end
    assign q = mem[ra_q];
endmodule

// p10lint-case: id=mem_clean_block_registered_address tool=mem top=mem_bram_regaddr expect=PASS
//
// p10lint-case: id=mem_mut_async_read_port_address tool=mem top=mem_bram_regaddr expect=FAIL rules=MR-c
// p10lint-mutate: assign q = mem[ra_q]; ==> assign q = mem[ra_next];
//
// p10lint-case: id=mem_mut_async_read_logic_after_register tool=mem top=mem_bram_regaddr expect=FAIL rules=MR-c
// p10lint-mutate: assign q = mem[ra_q]; ==> assign q = mem[ra_q + 9'd1];
//
// p10lint-case: id=mem_mut_async_read_comb_always tool=mem top=mem_bram_regaddr expect=FAIL rules=MR-c
// p10lint-mutate: output wire [35:0] q ==> output reg [35:0] q
// p10lint-mutate: assign q = mem[ra_q]; ==> always @(*) q = mem[ra_next];
//
// p10lint-case: id=mem_clean_block_alias_registered_address tool=mem top=mem_bram_regaddr expect=PASS
// p10lint-mutate: assign q = mem[ra_q]; ==> wire [8:0] ra_w = ra_q; assign q = mem[ra_w];
//
// p10lint-case: id=mem_mut_block_alias_of_port_address tool=mem top=mem_bram_regaddr expect=FAIL rules=MR-c
// p10lint-mutate: assign q = mem[ra_q]; ==> wire [8:0] ra_w = ra_next; assign q = mem[ra_w];
//
// ---------------------------------------------------------------------------------------------------------------
// base 3: small array in flip-flops (style registers, asynchronous read is fine for flip-flops)
module mem_small_regs (
    input  wire       clk,
    input  wire       we,
    input  wire [1:0] wa,
    input  wire [7:0] wd,
    input  wire [1:0] ra,
    output wire [7:0] q
);
    (* syn_ramstyle = "registers" *) reg [7:0] t [0:3];
    always @(posedge clk) if (we) t[wa] <= wd;
    assign q = t[ra];
endmodule

// p10lint-case: id=mem_clean_registers_async_read tool=mem top=mem_small_regs expect=PASS
//
// p10lint-case: id=mem_warn_block_ram_below_threshold tool=mem top=mem_small_regs expect=PASS warn=MR-d
// p10lint-mutate: (* syn_ramstyle = "registers" *) ==> (* syn_ramstyle = "block_ram" *)
// p10lint-mutate: assign q = t[ra]; ==> reg [7:0] qr; always @(posedge clk) qr <= t[ra]; assign q = qr;
//
// p10lint-case: id=mem_mut_missing_attribute_small tool=mem top=mem_small_regs expect=FAIL rules=MR-b
// p10lint-mutate: (* syn_ramstyle = "registers" *) ==> (* syn_preserve = 1 *)
//
// ---------------------------------------------------------------------------------------------------------------
// base 4: ROM written only by an initial block / $readmemh, read through an output register
module mem_rom_bram (
    input  wire        clk,
    input  wire [9:0]  a,
    output reg  [10:0] q
);
    (* syn_romstyle = "block_rom" *) reg [10:0] rom [0:1023];
    initial $readmemh("rom.hex", rom);
    always @(posedge clk) q <= rom[a];
endmodule

// p10lint-case: id=mem_clean_rom_block tool=mem top=mem_rom_bram expect=PASS
//
// p10lint-case: id=mem_mut_rom_distributed tool=mem top=mem_rom_bram expect=FAIL rules=MR-a
// p10lint-mutate: (* syn_romstyle = "block_rom" *) ==> (* syn_romstyle = "distributed_rom" *)
//
// p10lint-case: id=mem_mut_rom_unattributed tool=mem top=mem_rom_bram expect=FAIL rules=MR-b
// p10lint-mutate: (* syn_romstyle = "block_rom" *) ==> (* syn_preserve = 1 *)
//
// ---------------------------------------------------------------------------------------------------------------
// base 5: style selected by a generate-if, each arm carries its own attribute (the shape of WP-MEM)
module mem_gen_style #(
    parameter integer STYLE = 1,
    parameter integer W     = 40,
    parameter integer D     = 64
) (
    input  wire         clk,
    input  wire         we,
    input  wire [5:0]   wa,
    input  wire [W-1:0] wd,
    input  wire [5:0]   ra,
    output reg  [W-1:0] q
);
    generate
        if (STYLE == 1) begin : g_bram
            (* syn_ramstyle = "block_ram" *) reg [W-1:0] mem [0:D-1];
            always @(posedge clk) begin
                if (we) mem[wa] <= wd;
                q <= mem[ra];
            end
        end else begin : g_ff
            (* syn_ramstyle = "registers" *) reg [W-1:0] mem [0:D-1];
            always @(posedge clk) begin
                if (we) mem[wa] <= wd;
                q <= mem[ra];
            end
        end
    endgenerate
endmodule

// p10lint-case: id=mem_clean_generate_styles tool=mem top=mem_gen_style expect=PASS args=--top mem_gen_style
//
// p10lint-case: id=mem_inst_warn_style_contradicts_mr3 tool=mem top=mem_gen_style expect=PASS warn=MR-d inst=1 args=--top mem_gen_style --param mem_gen_style.STYLE=0
//
// p10lint-case: id=mem_mut_generate_arm_unattributed tool=mem top=mem_gen_style expect=FAIL rules=MR-b
// p10lint-mutate: (* syn_ramstyle = "registers" *) reg [W-1:0] mem [0:D-1]; ==> reg [W-1:0] mem [0:D-1];
//
// ---------------------------------------------------------------------------------------------------------------
// base 6: no false positive on words in comments / strings, net arrays, depth-1 arrays, module-level style only
module mem_text_only (
    input  wire       clk,
    input  wire       we,
    input  wire [1:0] wa,
    input  wire [7:0] wd,
    output reg  [7:0] q
);
    // this memory is NOT in distributed_ram: syn_ramstyle = "distributed_ram" is invalid on GW5AST-138B
    /* a plain block comment (no synthesis keyword) that says syn_ramstyle="distributed_ram" and ram_style="distributed" */
    wire [7:0] n_arr [0:3];
    reg  [7:0] one [0:0];
    (* syn_ramstyle = "registers" *) reg [7:0] t [0:3];
    initial $display("distributed_ram is a string here");
    assign n_arr[0] = wd;
    assign n_arr[1] = wd;
    assign n_arr[2] = wd;
    assign n_arr[3] = wd;
    always @(posedge clk) begin
        if (we) t[wa] <= n_arr[wa];
        one[0] <= wd;
        q <= t[wa] ^ one[0];
    end
endmodule

// p10lint-case: id=mem_clean_text_net_depth1 tool=mem top=mem_text_only expect=PASS
//
// ---------------------------------------------------------------------------------------------------------------
// base 7: style on the module header only
module mem_module_style (
    input  wire       clk,
    input  wire       we,
    input  wire [4:0] wa,
    input  wire [7:0] wd,
    input  wire [4:0] ra,
    output reg  [7:0] q
) /* synthesis syn_ramstyle="registers" */;
    reg [7:0] t [0:31];
    always @(posedge clk) begin
        if (we) t[wa] <= wd;
        q <= t[ra];
    end
endmodule

// p10lint-case: id=mem_warn_module_level_style tool=mem top=mem_module_style expect=PASS warn=MR-b
//
// p10lint-case: id=mem_mut_module_level_distributed tool=mem top=mem_module_style expect=FAIL rules=MR-a
// p10lint-mutate: /* synthesis syn_ramstyle="registers" */; ==> /* synthesis syn_ramstyle="distributed_ram" */;
