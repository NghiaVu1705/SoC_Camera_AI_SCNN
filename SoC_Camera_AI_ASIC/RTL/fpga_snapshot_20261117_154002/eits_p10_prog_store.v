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
    output reg  [127:0]  desc_data,

    // parameter read port
    input  wire          param_req,
    output wire          param_ready,
    input  wire [6:0]    param_idx,
    output reg           param_valid,
    output reg  [127:0]  param_data
);
    (* syn_ramstyle = "block_ram" *) reg [127:0] desc_mem [0:83];
    (* syn_ramstyle = "block_ram" *) reg [127:0] param_mem [0:83];
    /* verilator lint_off UNUSEDSIGNAL */
    reg [83:0]  desc_wr_q;
    reg [83:0]  param_wr_q;
    /* verilator lint_on UNUSEDSIGNAL */

    assign desc_ready  = 1'b1;
    assign param_ready = 1'b1;
    assign desc_written  = desc_wr_q;
    assign param_written = param_wr_q;
    assign param_all_valid = &param_wr_q;

    always @(posedge clk) begin
        if (!rst_n) begin
            desc_wr_q  <= 84'd0;
            param_wr_q <= 84'd0;
        end else begin
            if (host_valid) begin
                if (host_is_param) begin
                    param_mem[host_index] <= host_wdata;
                    param_wr_q[host_index] <= 1'b1;
                end else begin
                    desc_mem[host_index] <= host_wdata;
                    desc_wr_q[host_index] <= 1'b1;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            desc_valid <= 1'b0;
            desc_data  <= 128'd0;
            param_valid <= 1'b0;
            param_data  <= 128'd0;
        end else begin
            desc_valid  <= desc_req;
            param_valid <= param_req;
            if (desc_req)  desc_data  <= desc_mem[desc_idx];
            if (param_req) param_data <= param_mem[param_idx];
        end
    end
endmodule
