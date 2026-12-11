// eits_p10_ddr_h_guard - AHB-Lite window guard / default slave in front of the DDR_H CPU bridge (P10 contract S3.3, S2.7, D-07).
//
// The AE350 DDR_H master port reaches the 1 GiB DDR3 through eits_p10_ddr_hub (client 4).  The hub arbiter drops
// byte-address bit 31 and passes bit 30 to mi_addr[28], which a 1 GiB DDR3 does not decode, so every transfer with
// haddr[31:30] != 0 must never reach the bridge.  This module sits between the AE350 and the bridge (hclk = ddr_hclk):
//
//   AE350 haddr, htrans ---> guard ---> b_htrans ---> bridge      (all other AHB inputs go straight to the bridge,
//   AE350 hrdata/hready/hresp <--- guard <--- b_hrdata/b_hready/b_hresp     hsel is tied 1 and hprot 0 by the top)
//
// Behaviour
//   * The address phase of a transfer is taken in a cycle in which htrans[1] = 1 and the (muxed) hready seen by the master
//     is 1.  If haddr[31:30] != 0 the transfer is NOT forwarded (b_htrans = 0) and the guard answers it with the AHB
//     two-cycle ERROR response itself (E1: hready 0 / hresp 1, E2: hready 1 / hresp 1).  In E2 the next address phase is
//     taken, so a bad transfer directly followed by another bad (or a good) one is handled without a gap (pipelined AHB).
//   * b_htrans is gated by the muxed hready as well, so an address that the master keeps on the bus during an error
//     cycle (hready = 0 in E1) is not accepted twice by the bridge, which is idle (hready_r = 1) during E1.
//   * Good transfers see the bridge unchanged: hrdata/hready/hresp are the bridge's while the guard is not answering.
//   * st_window_err is a registered one-cycle event: exactly one pulse per rejected transfer (one cycle after the
//     address phase was taken).  The top counts it in an 8-bit wrapping counter in the hclk domain and carries the
//     counter through eits_vid_snap (S2.6 row 14); no pulse ever crosses a clock domain.
//
// Reset: synchronous to hclk (hresetn is the 2-FF async-assert / sync-release reset of the ddr_hclk domain).
// Size: 3 flip-flops (st[1:0], st_window_err), about a dozen LUT.  Combinational paths: haddr[31:30]/htrans/b_hready ->
// b_htrans (2 LUT levels), st/b_hready -> hready (1 LUT level).
module eits_p10_ddr_h_guard (
    input  wire         hclk,
    input  wire         hresetn,

    // ---------------- from the AE350 DDR_H master
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0]  haddr,            // only haddr[31:30] is looked at; the bridge takes the full address directly
    input  wire [1:0]   htrans,           // only htrans[1] (NONSEQ / SEQ vs IDLE / BUSY) matters
    /* verilator lint_on UNUSEDSIGNAL */

    // ---------------- to the AE350
    output wire [63:0]  hrdata,
    output wire         hready,
    output wire         hresp,

    // ---------------- to / from the bridge
    output wire [1:0]   b_htrans,
    input  wire [63:0]  b_hrdata,
    input  wire         b_hready,
    input  wire         b_hresp,

    // ---------------- status event
    output reg          st_window_err     // one hclk pulse per rejected transfer
);
    localparam [1:0] S_OK = 2'd0, S_E1 = 2'd1, S_E2 = 2'd2;

    reg  [1:0] st;
    wire       e_active   = (st != S_OK);
    wire       hready_mux = e_active ? (st == S_E2) : b_hready;   // the ready the master sees
    wire       addr_bad   = (haddr[31:30] != 2'b00);
    wire       take       = htrans[1] & hready_mux;               // an address phase is taken in this cycle
    wire       take_bad   = take & addr_bad;

    assign b_htrans = (take & ~addr_bad) ? htrans : 2'b00;
    assign hready   = hready_mux;
    assign hresp    = e_active ? 1'b1 : b_hresp;
    assign hrdata   = b_hrdata;

    always @(posedge hclk) begin
        if (!hresetn) begin
            st            <= S_OK;
            st_window_err <= 1'b0;
        end else begin
            st_window_err <= take_bad;
            case (st)
                S_OK:    if (take_bad) st <= S_E1;
                S_E1:    st <= S_E2;
                S_E2:    st <= take_bad ? S_E1 : S_OK;
                default: st <= S_OK;
            endcase
        end
    end
endmodule
