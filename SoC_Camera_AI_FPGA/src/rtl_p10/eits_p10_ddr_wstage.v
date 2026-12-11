// eits_p10_ddr_wstage - write-data staging buffer of the DDR arbiter (DEPTH = 1 or 2 beats).
//
// One instance per write-capable arbiter client (VFB camera write, engine ODMA,
// CPU).  The client side is a plain valid/ready stream; `wr_ready` is
// pop-aware (a full buffer still accepts a beat in the cycle its head is
// consumed), so a client that streams one beat per cycle is never throttled
// with DEPTH = 2.  DEPTH = 1 is enough for a client that issues single beats
// (the CPU bridge): it halves the area but sustains only one beat every two cycles.
//
// `pop` consumes the head and must only be asserted while `count != 0`.  The
// consume strobe is a registered signal of the arbiter (the beat was granted
// in the previous cycle), which keeps every handshake path short.
module eits_p10_ddr_wstage #(
    parameter integer W        = 288,
    parameter integer DEPTH    = 2,
    parameter integer SPLIT_CE = 1,
    parameter integer VFB_CAPTURE = 0
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         wr_valid,
    output wire         wr_ready,
    input  wire [W-1:0] wr_data,
    input  wire [3:0]   pop_q,
    output wire [W-1:0] head,
    output wire [1:0]   count
);
    reg [W-1:0] e0;
    reg [1:0]   cnt;
    assign count = cnt;

    localparam integer Q0 = W / 4;
    localparam integer Q1 = W / 4;
    localparam integer Q2 = W / 4;

    generate
        if (DEPTH == 2 && VFB_CAPTURE != 0) begin : g_vfb
            // The free bank captures speculatively even when wr_valid is late.
            // With a full ring a pop consumes the old head on the replacement edge.
            // Split wr_bank/cnt into 4 <=72-bit quarter replicas so CE fanout stays low
            // and the capture banks can pack close to the VFB write data pins.
            reg rd_bank, wr_bank;
            (* syn_preserve = 1 *) reg       wr_bank_1_q, wr_bank_2_q, wr_bank_3_q;
            (* syn_preserve = 1 *) reg [1:0] cnt_1_q, cnt_2_q, cnt_3_q;
            reg [W-1:0] bank1;
            assign wr_ready = (cnt != 2'd2) || pop_q[0];
            wire push = wr_valid && wr_ready;

            always @(posedge clk) begin
                if (!rst_n) begin
                    rd_bank     <= 1'b0;
                    wr_bank     <= 1'b0;
                    wr_bank_1_q <= 1'b0;
                    wr_bank_2_q <= 1'b0;
                    wr_bank_3_q <= 1'b0;
                    cnt         <= 2'd0;
                    cnt_1_q     <= 2'd0;
                    cnt_2_q     <= 2'd0;
                    cnt_3_q     <= 2'd0;
                end else begin
                    if (pop_q[1]) rd_bank <= !rd_bank;
                    if (push) begin
                        wr_bank     <= !wr_bank;
                        wr_bank_1_q <= !wr_bank_1_q;
                        wr_bank_2_q <= !wr_bank_2_q;
                        wr_bank_3_q <= !wr_bank_3_q;
                    end
                    case ({push, pop_q[0]})
                        2'b10: begin cnt <= cnt + 1'b1; cnt_1_q <= cnt_1_q + 1'b1; cnt_2_q <= cnt_2_q + 1'b1; cnt_3_q <= cnt_3_q + 1'b1; end
                        2'b01: begin cnt <= cnt - 1'b1; cnt_1_q <= cnt_1_q - 1'b1; cnt_2_q <= cnt_2_q - 1'b1; cnt_3_q <= cnt_3_q - 1'b1; end
                        default: ;
                    endcase
                end
            end

            always @(posedge clk) begin
                if (((cnt != 2'd2) || pop_q[0]) && !wr_bank)     e0[Q0-1:0]              <= wr_data[Q0-1:0];
                if (((cnt != 2'd2) || pop_q[0]) &&  wr_bank)     bank1[Q0-1:0]           <= wr_data[Q0-1:0];
                if (((cnt_1_q != 2'd2) || pop_q[1]) && !wr_bank_1_q) e0[Q0+Q1-1:Q0]      <= wr_data[Q0+Q1-1:Q0];
                if (((cnt_1_q != 2'd2) || pop_q[1]) &&  wr_bank_1_q) bank1[Q0+Q1-1:Q0]   <= wr_data[Q0+Q1-1:Q0];
                if (((cnt_2_q != 2'd2) || pop_q[2]) && !wr_bank_2_q) e0[Q0+Q1+Q2-1:Q0+Q1]    <= wr_data[Q0+Q1+Q2-1:Q0+Q1];
                if (((cnt_2_q != 2'd2) || pop_q[2]) &&  wr_bank_2_q) bank1[Q0+Q1+Q2-1:Q0+Q1] <= wr_data[Q0+Q1+Q2-1:Q0+Q1];
                if (((cnt_3_q != 2'd2) || pop_q[3]) && !wr_bank_3_q) e0[W-1:Q0+Q1+Q2]    <= wr_data[W-1:Q0+Q1+Q2];
                if (((cnt_3_q != 2'd2) || pop_q[3]) &&  wr_bank_3_q) bank1[W-1:Q0+Q1+Q2] <= wr_data[W-1:Q0+Q1+Q2];
            end
            assign head = rd_bank ? bank1 : e0;
        end else if (DEPTH == 1) begin : g_d1
            assign head = e0;
            if (SPLIT_CE != 0) begin : g_split
                (* syn_preserve = 1 *) reg [1:0] cnt_d1_q, cnt_d2_q, cnt_d3_q;
                assign wr_ready = (cnt == 2'd0) || pop_q[0];
                wire do_wr   = wr_valid && wr_ready;
                wire do_wr_1 = wr_valid && ((cnt_d1_q == 2'd0) || pop_q[1]);
                wire do_wr_2 = wr_valid && ((cnt_d2_q == 2'd0) || pop_q[2]);
                wire do_wr_3 = wr_valid && ((cnt_d3_q == 2'd0) || pop_q[3]);
                always @(posedge clk) begin
                    if (!rst_n) cnt <= 2'd0;
                    else        cnt <= do_wr ? 2'd1 : (pop_q[0] ? 2'd0 : cnt);
                    if (!rst_n) cnt_d1_q <= 2'd0;
                    else        cnt_d1_q <= do_wr_1 ? 2'd1 : (pop_q[1] ? 2'd0 : cnt_d1_q);
                    if (!rst_n) cnt_d2_q <= 2'd0;
                    else        cnt_d2_q <= do_wr_2 ? 2'd1 : (pop_q[2] ? 2'd0 : cnt_d2_q);
                    if (!rst_n) cnt_d3_q <= 2'd0;
                    else        cnt_d3_q <= do_wr_3 ? 2'd1 : (pop_q[3] ? 2'd0 : cnt_d3_q);
                end
                // data register carries no reset: it is only observed while cnt != 0
                always @(posedge clk) begin
                    if (do_wr)   e0[Q0-1:0]            <= wr_data[Q0-1:0];
                    if (do_wr_1) e0[Q0+Q1-1:Q0]        <= wr_data[Q0+Q1-1:Q0];
                    if (do_wr_2) e0[Q0+Q1+Q2-1:Q0+Q1]  <= wr_data[Q0+Q1+Q2-1:Q0+Q1];
                    if (do_wr_3) e0[W-1:Q0+Q1+Q2]      <= wr_data[W-1:Q0+Q1+Q2];
                end
            end else begin : g_plain
                assign wr_ready = (cnt == 2'd0) || pop_q[0];
                wire do_wr = wr_valid && wr_ready;
                always @(posedge clk) begin
                    if (!rst_n) cnt <= 2'd0;
                    else        cnt <= do_wr ? 2'd1 : (pop_q[0] ? 2'd0 : cnt);
                end
                always @(posedge clk) begin
                    if (do_wr) e0 <= wr_data;
                end
            end
        end else begin : g_d2
            assign head = e0;
            reg [W-1:0] e1;
            (* syn_preserve = 1 *) reg [1:0] cnt_d1_q, cnt_d2_q, cnt_d3_q;
            assign wr_ready = (cnt != 2'd2) || pop_q[0];
            wire do_wr   = wr_valid && wr_ready;
            wire do_wr_1 = wr_valid && ((cnt_d1_q != 2'd2) || pop_q[1]);
            wire do_wr_2 = wr_valid && ((cnt_d2_q != 2'd2) || pop_q[2]);
            wire do_wr_3 = wr_valid && ((cnt_d3_q != 2'd2) || pop_q[3]);
            always @(posedge clk) begin
                if (!rst_n) begin
                    cnt <= 2'd0;
                end else begin
                    case ({do_wr, pop_q[0]})
                        2'b10:   cnt <= cnt + 2'd1;
                        2'b01:   cnt <= cnt - 2'd1;
                        default: ;
                    endcase
                end
                if (!rst_n) begin
                    cnt_d1_q <= 2'd0;
                end else begin
                    case ({do_wr_1, pop_q[1]})
                        2'b10:   cnt_d1_q <= cnt_d1_q + 2'd1;
                        2'b01:   cnt_d1_q <= cnt_d1_q - 2'd1;
                        default: ;
                    endcase
                end
                if (!rst_n) begin
                    cnt_d2_q <= 2'd0;
                end else begin
                    case ({do_wr_2, pop_q[2]})
                        2'b10:   cnt_d2_q <= cnt_d2_q + 2'd1;
                        2'b01:   cnt_d2_q <= cnt_d2_q - 2'd1;
                        default: ;
                    endcase
                end
                if (!rst_n) begin
                    cnt_d3_q <= 2'd0;
                end else begin
                    case ({do_wr_3, pop_q[3]})
                        2'b10:   cnt_d3_q <= cnt_d3_q + 2'd1;
                        2'b01:   cnt_d3_q <= cnt_d3_q - 2'd1;
                        default: ;
                    endcase
                end
            end
            // Split 288-bit datapath into 4 <=72-bit quarters with isolated cnt + pop_q[3:0]
            // so Gowin cannot fuse 288-FF write enables or cross-couple the arbiter grant cone.
            always @(posedge clk) begin
                case ({do_wr, pop_q[0]})
                    2'b10: if (cnt == 2'd0) e0[Q0-1:0] <= wr_data[Q0-1:0]; else e1[Q0-1:0] <= wr_data[Q0-1:0];
                    2'b01: e0[Q0-1:0] <= e1[Q0-1:0];
                    2'b11: if (cnt == 2'd1) e0[Q0-1:0] <= wr_data[Q0-1:0]; else begin e0[Q0-1:0] <= e1[Q0-1:0]; e1[Q0-1:0] <= wr_data[Q0-1:0]; end
                    default: ;
                endcase
                case ({do_wr_1, pop_q[1]})
                    2'b10: if (cnt_d1_q == 2'd0) e0[Q0+Q1-1:Q0] <= wr_data[Q0+Q1-1:Q0]; else e1[Q0+Q1-1:Q0] <= wr_data[Q0+Q1-1:Q0];
                    2'b01: e0[Q0+Q1-1:Q0] <= e1[Q0+Q1-1:Q0];
                    2'b11: if (cnt_d1_q == 2'd1) e0[Q0+Q1-1:Q0] <= wr_data[Q0+Q1-1:Q0]; else begin e0[Q0+Q1-1:Q0] <= e1[Q0+Q1-1:Q0]; e1[Q0+Q1-1:Q0] <= wr_data[Q0+Q1-1:Q0]; end
                    default: ;
                endcase
                case ({do_wr_2, pop_q[2]})
                    2'b10: if (cnt_d2_q == 2'd0) e0[Q0+Q1+Q2-1:Q0+Q1] <= wr_data[Q0+Q1+Q2-1:Q0+Q1]; else e1[Q0+Q1+Q2-1:Q0+Q1] <= wr_data[Q0+Q1+Q2-1:Q0+Q1];
                    2'b01: e0[Q0+Q1+Q2-1:Q0+Q1] <= e1[Q0+Q1+Q2-1:Q0+Q1];
                    2'b11: if (cnt_d2_q == 2'd1) e0[Q0+Q1+Q2-1:Q0+Q1] <= wr_data[Q0+Q1+Q2-1:Q0+Q1]; else begin e0[Q0+Q1+Q2-1:Q0+Q1] <= e1[Q0+Q1+Q2-1:Q0+Q1]; e1[Q0+Q1+Q2-1:Q0+Q1] <= wr_data[Q0+Q1+Q2-1:Q0+Q1]; end
                    default: ;
                endcase
                case ({do_wr_3, pop_q[3]})
                    2'b10: if (cnt_d3_q == 2'd0) e0[W-1:Q0+Q1+Q2] <= wr_data[W-1:Q0+Q1+Q2]; else e1[W-1:Q0+Q1+Q2] <= wr_data[W-1:Q0+Q1+Q2];
                    2'b01: e0[W-1:Q0+Q1+Q2] <= e1[W-1:Q0+Q1+Q2];
                    2'b11: if (cnt_d3_q == 2'd1) e0[W-1:Q0+Q1+Q2] <= wr_data[W-1:Q0+Q1+Q2]; else begin e0[W-1:Q0+Q1+Q2] <= e1[W-1:Q0+Q1+Q2]; e1[W-1:Q0+Q1+Q2] <= wr_data[W-1:Q0+Q1+Q2]; end
                    default: ;
                endcase
            end
        end
    endgenerate
endmodule
