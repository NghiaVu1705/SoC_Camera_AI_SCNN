// Formal SVA wrapper for eits_p10_apb_dec: proves one-hot/zero decode, exact granule map, and ACCESS return muxing.
module formal_apb_dec (
    input wire        clk,
    input wire        rst_n,
    input wire        psel,
    input wire        penable,
    input wire [11:0] paddr,
    input wire [31:0] csr_prdata,  input wire csr_pready,  input wire csr_pslverr,
    input wire [31:0] pre_prdata,  input wire pre_pready,  input wire pre_pslverr,
    input wire [31:0] camr_prdata, input wire camr_pready, input wire camr_pslverr,
    input wire [31:0] outr_prdata, input wire outr_pready, input wire outr_pslverr,
    input wire [31:0] traf_prdata, input wire traf_pready, input wire traf_pslverr,
    input wire [31:0] ddrx_prdata, input wire ddrx_pready, input wire ddrx_pslverr,
    input wire [31:0] irqx_prdata, input wire irqx_pready, input wire irqx_pslverr
);
    wire [31:0] prdata;
    wire        pready, pslverr;
    wire        csr_psel, pre_psel, camr_psel, outr_psel, traf_psel, ddrx_psel, irqx_psel;

    eits_p10_apb_dec dut (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .paddr(paddr),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .csr_psel(csr_psel), .pre_psel(pre_psel), .camr_psel(camr_psel), .outr_psel(outr_psel),
        .traf_psel(traf_psel), .ddrx_psel(ddrx_psel), .irqx_psel(irqx_psel),
        .csr_prdata(csr_prdata), .csr_pready(csr_pready), .csr_pslverr(csr_pslverr),
        .pre_prdata(pre_prdata), .pre_pready(pre_pready), .pre_pslverr(pre_pslverr),
        .camr_prdata(camr_prdata), .camr_pready(camr_pready), .camr_pslverr(camr_pslverr),
        .outr_prdata(outr_prdata), .outr_pready(outr_pready), .outr_pslverr(outr_pslverr),
        .traf_prdata(traf_prdata), .traf_pready(traf_pready), .traf_pslverr(traf_pslverr),
        .ddrx_prdata(ddrx_prdata), .ddrx_pready(ddrx_pready), .ddrx_pslverr(ddrx_pslverr),
        .irqx_prdata(irqx_prdata), .irqx_pready(irqx_pready), .irqx_pslverr(irqx_pslverr)
    );

    reg f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    wire [6:0] psels = {irqx_psel, ddrx_psel, traf_psel, outr_psel, camr_psel, pre_psel, csr_psel};
    wire [5:0] gran  = paddr[11:6];

    always @(*) begin
        if (!f_past_valid) assume (!rst_n);
        // Combinational decode mutual exclusion
        assert ($onehot0(psels));
        if (!psel) begin
            assert (psels == 7'd0);
        end else begin
            assert (csr_psel  == (paddr[11:8] == 4'h0));
            assert (pre_psel  == (paddr[11:8] == 4'h1));
            assert (camr_psel == (gran == 6'd9));
            assert (outr_psel == (gran == 6'd10));
            assert (traf_psel == (gran == 6'd11));
            assert (ddrx_psel == (gran == 6'd12));
            assert (irqx_psel == (gran == 6'd13));
            if (gran == 6'd8 || gran >= 6'd14)
                assert (psels == 7'd0);
        end
    end

    always @(posedge clk) begin
        if (f_past_valid && rst_n && $past(rst_n && psel && !penable)) begin
            if ($past(paddr[11:8] == 4'h0)) begin
                assert (prdata == csr_prdata && pready == csr_pready && pslverr == csr_pslverr);
            end else if ($past(paddr[11:8] == 4'h1)) begin
                assert (prdata == pre_prdata && pready == pre_pready && pslverr == pre_pslverr);
            end else if ($past(paddr[11:6] == 6'd9)) begin
                assert (prdata == camr_prdata && pready == camr_pready && pslverr == camr_pslverr);
            end else if ($past(paddr[11:6] == 6'd10)) begin
                assert (prdata == outr_prdata && pready == outr_pready && pslverr == outr_pslverr);
            end else if ($past(paddr[11:6] == 6'd11)) begin
                assert (prdata == traf_prdata && pready == traf_pready && pslverr == traf_pslverr);
            end else if ($past(paddr[11:6] == 6'd12)) begin
                assert (prdata == ddrx_prdata && pready == ddrx_pready && pslverr == ddrx_pslverr);
            end else if ($past(paddr[11:6] == 6'd13)) begin
                assert (prdata == irqx_prdata && pready == irqx_pready && pslverr == irqx_pslverr);
            end else begin
                assert (prdata == 32'd0 && pready == 1'b1 && pslverr == 1'b0);
            end
        end
    end
endmodule
