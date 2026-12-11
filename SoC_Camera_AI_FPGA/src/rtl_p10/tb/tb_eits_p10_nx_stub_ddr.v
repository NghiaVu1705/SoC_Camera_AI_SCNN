`timescale 1ns/1ps
// tb_eits_p10_nx_stub_ddr - read-only DDR model behind the REAL eits_p10_record_loader in the node_exec TB
// (+VECDIR/bundle.hex256 = the record bundle as 256-bit beats at RECORD_BASE).  One request at a time (the real
// loader issues one section request and consumes all its beats before the next one): after the request is
// accepted the beats come LAT cycles later, one per cycle, held with valid until dma_rdata_ready; dma_rdata_last
// marks the last beat of the request; no errors.  beat_evt is the one-cycle pulse of every transferred beat (the
// DDR beat events the top ORs into engine_progress).
module tb_eits_p10_nx_stub_ddr #(
    parameter [31:0] RECORD_BASE = 32'h1028_0000
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         dma_req_valid,
    output wire         dma_req_ready,
    input  wire [31:0]  dma_req_addr,
    input  wire [15:0]  dma_req_beats,
    output wire         dma_rdata_valid,
    input  wire         dma_rdata_ready,
    output wire [255:0] dma_rdata,
    output wire         dma_rdata_last,
    output wire         dma_rdata_error,
    input  wire [15:0]  k_lat,
    output wire         beat_evt,
    output reg  [31:0]  n_req,
    output reg  [31:0]  n_beats,
    output reg          bad_req
);
    reg [255:0] mem [0:3459];
    string vecdir;
    initial begin
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_NODE_EXEC: FAIL missing +VECDIR (record DDR model)");
            $fatal(1, "TB_P10_NODE_EXEC: FAIL vector files");
        end
        $readmemh({vecdir, "/bundle.hex256"}, mem);
        if ((^mem[0] === 1'bx) || (^mem[3459] === 1'bx)) begin
            $display("TB_P10_NODE_EXEC: FAIL bundle.hex256 missing or short in %0s", vecdir);
            $fatal(1, "TB_P10_NODE_EXEC: FAIL vector files");
        end
    end

    reg [1:0]  st_q;               // 0 idle, 1 latency, 2 beats
    reg [31:0] addr_q;
    reg [15:0] left_q;
    reg [15:0] lat_q;
    reg        v_q;
    wire [31:0] idx_w = (addr_q - RECORD_BASE) >> 5;
    assign dma_req_ready   = rst_n && (st_q == 2'd0);
    assign dma_rdata_valid = v_q;
    assign dma_rdata       = mem[idx_w[11:0]];
    assign dma_rdata_last  = v_q && (left_q == 16'd1);
    assign dma_rdata_error = 1'b0;
    assign beat_evt        = v_q && dma_rdata_ready;
    always @(posedge clk) begin
        if (!rst_n) begin
            st_q    <= 2'd0;
            v_q     <= 1'b0;
            n_req   <= 32'd0;
            n_beats <= 32'd0;
            bad_req <= 1'b0;
        end else begin
            case (st_q)
                2'd0: if (dma_req_valid) begin
                    addr_q <= dma_req_addr;
                    left_q <= dma_req_beats;
                    lat_q  <= k_lat;
                    n_req  <= n_req + 32'd1;
                    if ((dma_req_addr < RECORD_BASE) || (dma_req_addr[4:0] != 5'd0) || (dma_req_beats == 16'd0) ||
                        (((dma_req_addr - RECORD_BASE) >> 5) + dma_req_beats > 32'd3460)) bad_req <= 1'b1;
                    st_q   <= 2'd1;
                end
                2'd1: begin
                    if (lat_q > 16'd1) lat_q <= lat_q - 16'd1;
                    else begin v_q <= 1'b1; st_q <= 2'd2; end
                end
                2'd2: if (v_q && dma_rdata_ready) begin
                    n_beats <= n_beats + 32'd1;
                    addr_q  <= addr_q + 32'd32;
                    left_q  <= left_q - 16'd1;
                    if (left_q == 16'd1) begin v_q <= 1'b0; st_q <= 2'd0; end
                end
                default: st_q <= 2'd0;
            endcase
        end
    end
endmodule
