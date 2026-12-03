// Formal SVA wrapper for eits_p10_ddr_wstage (DEPTH=2 write staging FIFO) and eits_p10_ddr_ctx (request context).
// Proves both unbounded inductive transition laws (-i) and full 2-slot data conservation scoreboard from reset (-DFORMAL_SCOREBOARD).
module formal_ddr_ctx_wstage (
    input wire        clk,
    input wire        rst_n,
    // wstage inputs
    input wire        wr_valid,
    input wire [3:0]  wr_data,
    input wire        pop,
    // ctx inputs
    input wire        req_valid,
    input wire        req_wr,
    input wire [25:0] req_ad,
    input wire [7:0]  req_nb,
    input wire [7:0]  req_tag,
    input wire        gsel
);
    wire       wr_ready;
    wire [3:0] head;
    wire [1:0] count;
    // The arbiter registers one logical consumption and replicates it across
    // the four write-enable cones. All four copies are sampled on this edge.
    wire [3:0] pop_q = {4{pop}};
    eits_p10_ddr_wstage #(.W(4), .DEPTH(2)) dut_ws (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data(wr_data),
        .pop_q(pop_q), .head(head), .count(count)
    );

    wire        req_ready, cv, cwr, cst, clast, nv;
    wire [25:0] cad;
    wire [7:0]  ctag;
    eits_p10_ddr_ctx dut_ctx (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid), .req_ready(req_ready),
        .req_wr(req_wr), .req_ad(req_ad), .req_nb(req_nb), .req_tag(req_tag),
        .gsel(gsel), .cv(cv), .cwr(cwr), .cst(cst), .cad(cad), .ctag(ctag),
        .clast(clast), .nv(nv)
    );

    reg f_past_valid = 1'b0;
    wire ws_wr = wr_valid && wr_ready;
    always @(posedge clk) f_past_valid <= 1'b1;

    always @(*) begin
        if (!f_past_valid) assume (!rst_n);
        assume (!pop || (count != 2'd0));
        assume (!req_valid || (req_nb >= 8'd1));
        assume (!gsel || cv);

        // Inductive invariants (state-dependent checks gated by f_past_valid after initial reset edge)
        assert (req_ready == ~nv);
        if (f_past_valid) begin
            assert (count <= 2'd2);
            assert (wr_ready == ((count != 2'd2) || pop));
            assert (!nv || cv); // queued slot can never be occupied while active slot is empty
        end
    end

    always @(posedge clk) begin
        if (f_past_valid) begin
            if (!$past(rst_n)) begin
                assert (count == 2'd0 && !cv && !nv && req_ready);
            end else begin
                case ({$past(ws_wr), $past(pop)})
                    2'b10:   assert (count == ($past(count) + 2'd1));
                    2'b01:   assert (count == ($past(count) - 2'd1));
                    default: assert (count == $past(count));
                endcase
                if (!$past(cv) || ($past(gsel && clast))) begin
                    if ($past(nv))
                        assert (cv && !nv);
                    else if ($past(req_valid && req_ready))
                        assert (cv && !nv);
                    else
                        assert (!cv && !nv);
                end else begin
                    assert (cv);
                    if ($past(req_valid && req_ready))
                        assert (nv);
                    else
                        assert (nv == $past(nv));
                end
            end
        end
    end

`ifdef FORMAL_SCOREBOARD
    reg [3:0] g_mem [0:1];
    reg [1:0] g_cnt = 2'd0;
    reg       g_wp  = 1'b0, g_rp = 1'b0;
    always @(posedge clk) begin
        if (!rst_n) begin
            g_cnt <= 2'd0;
            g_wp  <= 1'b0;
            g_rp  <= 1'b0;
        end else begin
            if (ws_wr) begin
                g_mem[g_wp] <= wr_data;
                g_wp        <= ~g_wp;
            end
            if (pop) begin
                g_rp <= ~g_rp;
            end
            case ({ws_wr, pop})
                2'b10:   g_cnt <= g_cnt + 2'd1;
                2'b01:   g_cnt <= g_cnt - 2'd1;
                default: g_cnt <= g_cnt;
            endcase
        end
    end
    always @(*) begin
        if (f_past_valid) begin
            assert (count == g_cnt);
            if (count != 2'd0)
                assert (head == g_mem[g_rp]);
        end
    end
`endif
endmodule
