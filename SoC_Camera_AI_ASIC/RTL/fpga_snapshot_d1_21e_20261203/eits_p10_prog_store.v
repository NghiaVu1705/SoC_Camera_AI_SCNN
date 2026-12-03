// eits_p10_prog_store - 84 x 128-bit descriptor store + 84 x 128-bit parameter store.
//
// P0 freezes both tables at 84 entries x 16 bytes.  The host port is used by
// the DMA/P10 loader (one 128-bit word per cycle); the sequencer reads one
// descriptor and one parameter word per node.  Reads are pipelined with one
// cycle of latency and no back-pressure: `*_req` is honoured when the
// corresponding `*_ready` is high (it is always high), and `*_valid` pulses
// exactly one cycle later.
//
// The memories carry the Gowin block-RAM attribute so the 128-bit words map
// to BSRAM instead of flops.  Payload contents are not reset; the written
// bitmaps are control state and are reset.
module eits_p10_prog_store (
    input  wire          clk,
    input  wire          rst_n,

    // host / DMA load port (one 128-bit word per cycle)
    input  wire          host_valid,
    input  wire          host_is_param,
    input  wire [6:0]    host_index,
    input  wire [127:0]  host_wdata,

    output wire [83:0]   desc_written,
    output wire [83:0]   param_written,
    output wire          param_all_valid,

    // descriptor read port
    input  wire          desc_req,
    output wire          desc_ready,
    input  wire [6:0]    desc_idx,
    output reg           desc_valid,
    output wire [127:0]  desc_data,

    // parameter read port
    input  wire          param_req,
    output wire          param_ready,
    input  wire [6:0]    param_idx,
    output reg           param_valid,
    output wire [127:0]  param_data
);
    (* syn_ramstyle = "block_ram" *) reg [127:0] desc_mem [0:83];
    (* syn_ramstyle = "block_ram" *) reg [127:0] param_mem [0:83];
    /* verilator lint_off UNUSEDSIGNAL */
    reg [83:0]  desc_wr_q;
    reg [83:0]  param_wr_q;
    /* verilator lint_on UNUSEDSIGNAL */

    wire        desc_we   = host_valid && !host_is_param;
    wire        param_we  = host_valid &&  host_is_param;
    assign desc_ready     = !desc_we;
    assign param_ready    = !param_we;
    assign desc_written   = desc_wr_q;
    assign param_written  = param_wr_q;
    assign param_all_valid = &param_wr_q;

    reg  [6:0]   desc_idx_q, param_idx_q;
    reg          desc_zero_q, param_zero_q;
    reg  [127:0] desc_rdata_q, param_rdata_q;
    wire [6:0]   desc_addr  = desc_we  ? host_index : (desc_req  ? desc_idx  : desc_idx_q);
    wire [6:0]   param_addr = param_we ? host_index : (param_req ? param_idx : param_idx_q);

    always @(posedge clk) begin
        if (desc_we) desc_mem[desc_addr] <= host_wdata;
        else         desc_rdata_q        <= desc_mem[desc_addr];
    end
    always @(posedge clk) begin
        if (param_we) param_mem[param_addr] <= host_wdata;
        else          param_rdata_q         <= param_mem[param_addr];
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            desc_wr_q    <= 84'd0;
            param_wr_q   <= 84'd0;
            desc_valid   <= 1'b0;
            param_valid  <= 1'b0;
            desc_idx_q   <= 7'd0;
            param_idx_q  <= 7'd0;
            desc_zero_q  <= 1'b1;
            param_zero_q <= 1'b1;
        end else begin
            if (desc_we)  desc_wr_q[host_index]  <= 1'b1;
            if (param_we) param_wr_q[host_index] <= 1'b1;
            desc_valid  <= desc_req && desc_ready;
            param_valid <= param_req && param_ready;
            if (desc_req && desc_ready) begin
                desc_idx_q  <= desc_idx;
                desc_zero_q <= 1'b0;
            end
            if (param_req && param_ready) begin
                param_idx_q  <= param_idx;
                param_zero_q <= 1'b0;
            end
        end
    end

    assign desc_data  = desc_zero_q  ? 128'd0 : desc_rdata_q;
    assign param_data = param_zero_q ? 128'd0 : param_rdata_q;
endmodule
