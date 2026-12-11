// eits_exts_ahb_slave - AHB-Lite slave for the AE350 Extended AHB Slave port (EXTS_*).
// Region 0xE800_0000..0xEFFF_FFFF is split in 64 KiB slots:
//   0xE800  ENGINE  -> register access through eits_apb_cdc into clk_neural (12-bit offsets)
//   0xE801  SYS     -> local registers in this (AHB) clock domain (8-bit offsets)
//   0xE802  CAM     -> V1 camera front-end, 16-bit offsets (registers + buffer window); HAS_CAM=0 => ERROR
//   0xE803  VID     -> V2 video block (DDR3 / VFB / HDMI control and status), 16-bit offsets, same handshake as CAM;
//                      HAS_VID=0 (default) => ERROR, and then the module behaves exactly as before the VID slot existed
//   others / illegal format => AHB ERROR (two cycles). Never hangs: bounded wait, then ERROR.
//
// Accepted transfers: HTRANS NONSEQ/SEQ, HSIZE = word, HADDR[1:0] = 0. Any HBURST/HPROT is
// accepted (each beat handled as an independent single word access).
// Timing: address phase accepted when HSEL && HTRANS[1] && hready (own output). Data phase: wait
// states are inserted by holding hready low, the response is registered, so hrdata/hready/hresp
// come straight from flip-flops.
module eits_exts_ahb_slave #(
    parameter [15:0] ENGINE_SLOT = 16'hE800,
    parameter [15:0] SYS_SLOT    = 16'hE801,
    parameter [15:0] CAM_SLOT    = 16'hE802,
    parameter [15:0] VID_SLOT    = 16'hE803,
    parameter        HAS_CAM     = 1'b0,
    parameter        HAS_VID     = 1'b0,
    parameter integer TIMEOUT    = 1024
) (
    input  wire        hclk,
    input  wire        hresetn,

    input  wire        hsel,
    input  wire [31:0] haddr,
    input  wire [1:0]  htrans,
    input  wire        hwrite,
    input  wire [2:0]  hsize,
    input  wire [2:0]  hburst,
    input  wire [3:0]  hprot,
    input  wire [31:0] hwdata,
    output wire [31:0] hrdata,
    output wire        hready,
    output wire        hresp,

    // engine register path (through eits_apb_cdc)
    input  wire        eng_alive,     // neural domain out of reset and PLL locked
    output reg         eng_req,
    output reg         eng_write,
    output reg  [11:0] eng_addr,
    output reg  [31:0] eng_wdata,
    input  wire        eng_busy,
    input  wire        eng_done,
    input  wire [31:0] eng_rdata,
    input  wire        eng_err,

    // SYS local registers (AHB domain, combinational read, synchronous write on sys_wr)
    output reg         sys_wr,
    output reg  [7:0]  sys_addr,
    output reg  [31:0] sys_wdata,
    input  wire [31:0] sys_rdata,
    input  wire        sys_err,

    // CAM/DMA slot (V1)
    output reg         cam_wr,
    output reg         cam_rd,
    output reg  [15:0] cam_addr,
    output reg  [31:0] cam_wdata,
    input  wire [31:0] cam_rdata,
    input  wire        cam_ready,
    input  wire        cam_err,

    // VID slot (V2), same handshake as the CAM group: vid_wr / vid_rd are one-cycle pulses with vid_addr / vid_wdata
    // registered in the same cycle; the slot answers with vid_ready (or the bounded wait ends in an ERROR) and vid_err.
    // HAS_VID = 0: the group is never used (inputs ignored, outputs constant 0); leave the inputs tied to 0 / 1 / 0 (vid_rdata = 0, vid_ready = 1, vid_err = 0), as eits_soc_top.v and eits_soc_top_v1.v do.
    output reg         vid_wr,
    output reg         vid_rd,
    output reg  [15:0] vid_addr,
    output reg  [31:0] vid_wdata,
    input  wire [31:0] vid_rdata,
    input  wire        vid_ready,
    input  wire        vid_err
);
    localparam [2:0] S_IDLE = 3'd0, S_DATA1 = 3'd1, S_WAIT = 3'd2, S_ERR2 = 3'd3, S_ERR3 = 3'd4;
    localparam [1:0] T_ENG = 2'd0, T_SYS = 2'd1, T_CAM = 2'd2, T_VID = 2'd3;

    reg [2:0]  st;
    reg        hready_q, hresp_q;
    (* syn_preserve = 1 *) reg hready_ae_q;
    reg [31:0] rdata_q;
    reg [31:0] addr_q;
    reg        write_q;
    reg [1:0]  tgt_q;
    reg [11:0] to_cnt;

    wire        accept   = hsel & htrans[1] & hready_q & ~hresp_q & (st == S_IDLE);
    wire        fmt_ok   = (hsize == 3'b010) && (haddr[1:0] == 2'b00);
    wire        in_eng   = (haddr[31:16] == ENGINE_SLOT) && (haddr[15:12] == 4'h0);
    wire        in_sys   = (haddr[31:16] == SYS_SLOT)    && (haddr[15:8]  == 8'h00);
    wire        in_cam   = HAS_CAM && (haddr[31:16] == CAM_SLOT);          // whole 64 KiB slot (registers + buffer window)
    wire        in_vid   = HAS_VID && (haddr[31:16] == VID_SLOT);          // whole 64 KiB slot (unmapped offsets read 0 inside the block)
    wire        mapped   = in_eng | in_sys | in_cam | in_vid;
    // tgt_q == T_VID can only be reached with HAS_VID = 1; is_vid is a constant 0 otherwise, so every VID leg below
    // disappears at elaboration and the netlist is the pre-VID one (tgt_q == 3 then never occurs).
    wire        is_vid   = HAS_VID && (tgt_q == T_VID);

    assign hrdata = rdata_q;
    assign hready = hready_ae_q;
    assign hresp  = hresp_q;

    always @(posedge hclk) begin
        if (!hresetn) begin
            st          <= S_IDLE;
            hready_q    <= 1'b1;
            hready_ae_q <= 1'b1;
            hresp_q  <= 1'b0;
            rdata_q  <= 32'd0;
            addr_q   <= 32'd0;
            write_q  <= 1'b0;
            tgt_q    <= T_ENG;
            to_cnt   <= 12'd0;
            eng_req  <= 1'b0;
            eng_write<= 1'b0;
            eng_addr <= 12'd0;
            eng_wdata<= 32'd0;
            sys_wr   <= 1'b0;
            sys_addr <= 8'd0;
            sys_wdata<= 32'd0;
            cam_wr   <= 1'b0;
            cam_rd   <= 1'b0;
            cam_addr <= 16'd0;
            cam_wdata<= 32'd0;
            vid_wr   <= 1'b0;
            vid_rd   <= 1'b0;
            vid_addr <= 16'd0;
            vid_wdata<= 32'd0;
        end else begin
            eng_req <= 1'b0;
            sys_wr  <= 1'b0;
            cam_wr  <= 1'b0;
            cam_rd  <= 1'b0;
            vid_wr  <= 1'b0;
            vid_rd  <= 1'b0;
            case (st)
                S_IDLE: begin
                    // while idle, hready_q = 1 and hrdata holds the previous response;
                    // capture address/target/timeout speculatively every idle cycle so accept only gates st/hready/hresp
                    addr_q  <= haddr;
                    write_q <= hwrite;
                    tgt_q   <= in_eng ? T_ENG : (in_sys ? T_SYS : (in_vid ? T_VID : T_CAM));
                    to_cnt  <= 12'd0;
                    if (accept) begin
                        hready_q    <= 1'b0;
                        hready_ae_q <= 1'b0;
                        if (fmt_ok && mapped) begin
                            st <= S_DATA1;
                        end else begin
                            hresp_q <= 1'b1;
                            st      <= S_ERR2;
                        end
                    end
                end
                S_DATA1: begin
                    // first data-phase cycle: HWDATA is valid now (the master holds it through wait states)
                    case (tgt_q)
                        T_ENG: begin
                            // The 4-phase CDC needs a few clocks after a response before it accepts the next
                            // request (handshake tail, longest at 25 MHz): wait for it instead of failing,
                            // bounded by TIMEOUT so a dead neural clock still ends in an ERROR.
                            if (!eng_alive) begin
                                hresp_q <= 1'b1;
                                st      <= S_ERR2;
                            end else if (eng_busy) begin
                                to_cnt <= to_cnt + 12'd1;
                                if (to_cnt >= TIMEOUT) begin
                                    hresp_q <= 1'b1;
                                    st      <= S_ERR2;
                                end
                            end else begin
                                to_cnt <= 12'd0;
                                eng_req   <= 1'b1;
                                eng_write <= write_q;
                                eng_addr  <= addr_q[11:0];
                                eng_wdata <= hwdata;
                                st        <= S_WAIT;
                            end
                        end
                        T_SYS: begin
                            sys_wr    <= write_q;
                            sys_addr  <= addr_q[7:0];
                            sys_wdata <= hwdata;
                            st        <= S_WAIT;
                        end
                        default: begin
                            if (is_vid) begin
                                vid_wr    <= write_q;
                                vid_rd    <= ~write_q;
                                vid_addr  <= addr_q[15:0];
                                vid_wdata <= hwdata;
                            end else begin
                                cam_wr    <= write_q;
                                cam_rd    <= ~write_q;
                                cam_addr  <= addr_q[15:0];
                                cam_wdata <= hwdata;
                            end
                            st        <= S_WAIT;
                        end
                    endcase
                end
                S_WAIT: begin
                    to_cnt <= to_cnt + 12'd1;
                    case (tgt_q)
                        T_ENG: begin
                            if (eng_done) begin
                                rdata_q <= eng_rdata;
                                if (eng_err) begin hresp_q <= 1'b1; st <= S_ERR2; end
                                else begin hready_q <= 1'b1; hready_ae_q <= 1'b1; st <= S_IDLE; end
                            end else if (to_cnt >= TIMEOUT) begin
                                hresp_q <= 1'b1; st <= S_ERR2;
                            end
                        end
                        T_SYS: begin
                            // SYS registers answer combinationally in this cycle
                            rdata_q <= sys_rdata;
                            if (sys_err) begin hresp_q <= 1'b1; st <= S_ERR2; end
                            else begin hready_q <= 1'b1; hready_ae_q <= 1'b1; st <= S_IDLE; end
                        end
                        default: begin
                            if (is_vid ? vid_ready : cam_ready) begin
                                rdata_q <= is_vid ? vid_rdata : cam_rdata;
                                if (is_vid ? vid_err : cam_err) begin hresp_q <= 1'b1; st <= S_ERR2; end
                                else begin hready_q <= 1'b1; hready_ae_q <= 1'b1; st <= S_IDLE; end
                            end else if (to_cnt >= TIMEOUT) begin
                                hresp_q <= 1'b1; st <= S_ERR2;
                            end
                        end
                    endcase
                end
                S_ERR2: begin
                    // end of error cycle 1 (hready=0, hresp=1): open cycle 2 (hready=1, hresp=1)
                    hready_q    <= 1'b1;
                    hready_ae_q <= 1'b1;
                    st          <= S_ERR3;
                end
                S_ERR3: begin
                    // end of error cycle 2: back to OKAY
                    hresp_q <= 1'b0;
                    st      <= S_IDLE;
                end
                default: begin
                    st <= S_IDLE; hready_q <= 1'b1; hready_ae_q <= 1'b1; hresp_q <= 1'b0;
                end
            endcase
        end
    end
endmodule
