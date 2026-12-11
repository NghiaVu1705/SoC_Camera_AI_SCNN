// Formal SVA wrapper for eits_p10_ddr_h_guard (black-box I/O + ghost state, Yosys + yosys-smtbmc -s z3).
module formal_ddr_h_guard (
    input wire        hclk,
    input wire        hresetn,
    input wire [31:0] haddr,
    input wire [1:0]  htrans,
    input wire [63:0] b_hrdata,
    input wire        b_hready,
    input wire        b_hresp
);
    wire [63:0] hrdata;
    wire        hready, hresp;
    wire [1:0]  b_htrans;
    wire        st_window_err;

    eits_p10_ddr_h_guard dut (
        .hclk(hclk), .hresetn(hresetn),
        .haddr(haddr), .htrans(htrans),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .b_htrans(b_htrans), .b_hrdata(b_hrdata), .b_hready(b_hready), .b_hresp(b_hresp),
        .st_window_err(st_window_err)
    );

    reg f_past_valid = 1'b0;
    reg [1:0] g_st = 2'd0; // 0=OK, 1=E1, 2=E2
    wire g_bad = (haddr[31:30] != 2'b00);
    wire g_take_bad = htrans[1] && hready && g_bad;

    always @(posedge hclk) begin
        f_past_valid <= 1'b1;
        if (!hresetn) begin
            g_st <= 2'd0;
        end else begin
            case (g_st)
                2'd0: if (g_take_bad) g_st <= 2'd1;
                2'd1: g_st <= 2'd2;
                2'd2: g_st <= g_take_bad ? 2'd1 : 2'd0;
                default: g_st <= 2'd0;
            endcase
        end
    end

    always @(*) begin
        if (!f_past_valid) assume (!hresetn);
        // Restrict induction state space to reachable 2-bit FSM encodings
        assert (g_st != 2'd3);

        // Safety: OOB address NEVER leaks onto downstream b_htrans (even before reset)
        if (haddr[31:30] != 2'b00)
            assert (b_htrans == 2'b00);

        // Exact AHB error response phasing and valid-address pass-through after reset
        if (f_past_valid) begin
            if (!htrans[1] || !hready)
                assert (b_htrans == 2'b00);
            if (hready && htrans[1] && haddr[31:30] == 2'b00)
                assert (b_htrans == htrans);
            if (g_st == 2'd1) begin
                assert (hready == 1'b0 && hresp == 1'b1);
            end else if (g_st == 2'd2) begin
                assert (hready == 1'b1 && hresp == 1'b1);
            end else begin
                assert (hready == b_hready && hresp == b_hresp);
            end
        end
        assert (hrdata == b_hrdata);
    end

    always @(posedge hclk) begin
        if (f_past_valid) begin
            if (!$past(hresetn)) begin
                assert (g_st == 2'd0 && !st_window_err);
            end else begin
                assert (st_window_err == $past(htrans[1] && hready && (haddr[31:30] != 2'b00)));
                if ($past(g_st == 2'd1))
                    assert (g_st == 2'd2 && hready == 1'b1 && hresp == 1'b1);
            end
        end
    end
endmodule
