// eits_p10_ddr_subsys - P10 DDR native-UI subsystem (CR-P0-12, P8-03b/c/d/e).
//
// Collects the five clients into one Gowin DDR3 native UI on the UI clock `clk`
// (= dma_clk, 100 MHz):
//   client 0: VFB display read    (VFB native command port, cmd = 3'b001)
//   client 1: VFB camera write    (VFB native command port, cmd = 3'b000)
//   client 2: engine read         (eits_p10_dma channel 0)
//   client 3: engine write        (eits_p10_dma channel 1)
//   client 4: CPU AHB64 window    (eits_p10_ahb64_bridge, hclk -> clk crossing inside)
//
// The VFB side is the standard native UI of the Gowin VFB, seen from the slave
// end: vfb_cmd 3'b000 write / 3'b001 read, vfb_addr = byte address >> 2, mask
// bit 1 = byte not written, command and write data are independent handshakes
// (data may precede, coincide with, or follow the command), read data returns in
// command order with one valid pulse per read command (vfb_rd_data_end =
// vfb_rd_data_valid).  The `mi_*` side is the same native UI towards the DDR3 IP
// (this module is its master); mi_burst is held 1 (every command is one 256-bit
// beat).  Commands other than 3'b000 / 3'b001 from the VFB are swallowed and
// reported in `err[4]`.
//
// `rst_n` is synchronous to `clk`; `hresetn` to `hclk`.  Each reset may be
// asserted alone: the CPU bridge flushes itself and answers AHB ERROR until the
// DDR side is back.
module eits_p10_ddr_subsys (
    input  wire         clk,
    input  wire         rst_n,

    // ---------------- VFB command/data (native UI, VFB = master)
    input  wire         vfb_cmd_en,
    output wire         vfb_cmd_ready,
    input  wire [2:0]   vfb_cmd,
    input  wire [28:0]  vfb_addr,
    input  wire         vfb_wr_data_en,
    output wire         vfb_wr_data_rdy,
    input  wire [255:0] vfb_wr_data,
    input  wire [31:0]  vfb_wr_data_mask,
    output wire         vfb_rd_data_valid,
    output wire [255:0] vfb_rd_data,
    output wire         vfb_rd_data_end,

    // ---------------- engine DMA descriptor table and streams
    input  wire         dma_desc_we,
    input  wire [7:0]   dma_desc_idx,
    input  wire [63:0]  dma_desc_data,
    input  wire         dma_start_valid,
    input  wire         dma_start_ch,
    input  wire [7:0]   dma_start_idx,
    output wire         dma_ld_valid,
    input  wire         dma_ld_ready,
    output wire [255:0] dma_ld_data,
    output wire         dma_ld_last,
    input  wire         dma_st_valid,
    output wire         dma_st_ready,
    input  wire [255:0] dma_st_data,
    output wire         dma_ch2_busy,
    output wire         dma_ch2_done,
    output wire         dma_ch2_error,
    output wire         dma_ch3_busy,
    output wire         dma_ch3_done,
    output wire         dma_ch3_error,
    output wire         dma_irq_done,
    output wire         dma_irq_error,
    output wire [31:0]  dma_status,

    // ---------------- CPU AHB-Lite 64-bit window (ddr_hclk domain)
    input  wire         hclk,
    input  wire         hresetn,
    input  wire         hsel,
    input  wire [31:0]  haddr,
    input  wire [1:0]   htrans,
    input  wire         hwrite,
    input  wire [2:0]   hsize,
    input  wire [2:0]   hburst,
    input  wire [3:0]   hprot,
    input  wire [63:0]  hwdata,
    output wire [63:0]  hrdata,
    output wire         hready,
    output wire         hresp,

    // ---------------- native UI towards the DDR3 IP
    output wire [2:0]   mi_cmd,
    output wire         mi_cmd_en,
    output wire [28:0]  mi_addr,
    input  wire         mi_cmd_ready,
    input  wire         mi_wr_data_rdy,
    output wire [255:0] mi_wr_data,
    output wire         mi_wr_data_en,
    output wire         mi_wr_data_end,
    output wire [31:0]  mi_wr_data_mask,
    input  wire [255:0] mi_rd_data,
    input  wire         mi_rd_data_valid,
    input  wire         mi_rd_data_end,
    output wire         mi_burst,

    // ---------------- status
    output wire [4:0]   client_busy,
    output wire [39:0]  client_credit,
    output wire [4:0]   err              // [3:0] arbiter sticky flags, [4] VFB command other than 000/001
);
    // ---------------- arbiter client buses (slices of the clients without that channel are unused)
    /* verilator lint_off UNUSEDSIGNAL */
    wire [4:0]    a_req_valid, a_req_ready, a_req_write;
    wire [159:0]  a_req_addr;
    wire [39:0]   a_req_beats, a_req_tag;
    wire [4:0]    a_wdata_valid, a_wdata_ready;
    wire [1279:0] a_wdata;
    wire [159:0]  a_wmask;
    wire [4:0]    a_rdata_valid, a_rdata_ready, a_rdata_last, a_rsp_done;
    wire [1279:0] a_rdata;
    wire [39:0]   a_rdata_tag, a_rsp_tag;
    wire [3:0]    a_err;
    /* verilator lint_on UNUSEDSIGNAL */

    // ---------------- DMA (clients 2 / 3)
    /* verilator lint_off UNUSEDSIGNAL */
    wire         d_req2_valid, d_req2_write;       // *_write: the arbiter fixes the direction of clients 2 / 3
    wire [31:0]  d_req2_addr;
    wire [7:0]   d_req2_beats, d_req2_tag;
    wire         d_req3_valid, d_req3_write;
    wire [31:0]  d_req3_addr;
    wire [7:0]   d_req3_beats, d_req3_tag;
    /* verilator lint_on UNUSEDSIGNAL */
    wire         d_rdata2_ready, d_wdata3_valid;
    wire [255:0] d_wdata3;
    wire [31:0]  d_wmask3;

    eits_p10_dma u_dma (
        .clk(clk), .rst_n(rst_n),
        .desc_we(dma_desc_we), .desc_idx(dma_desc_idx), .desc_data(dma_desc_data),
        .start_valid(dma_start_valid), .start_ch(dma_start_ch), .start_idx(dma_start_idx),
        .ld_valid(dma_ld_valid), .ld_ready(dma_ld_ready),
        .ld_data(dma_ld_data), .ld_last(dma_ld_last),
        .st_valid(dma_st_valid), .st_ready(dma_st_ready), .st_data(dma_st_data),
        .req2_valid(d_req2_valid), .req2_ready(a_req_ready[2]),
        .req2_write(d_req2_write), .req2_addr(d_req2_addr),
        .req2_beats(d_req2_beats), .req2_tag(d_req2_tag),
        .rsp_done2(a_rsp_done[2]),
        .req3_valid(d_req3_valid), .req3_ready(a_req_ready[3]),
        .req3_write(d_req3_write), .req3_addr(d_req3_addr),
        .req3_beats(d_req3_beats), .req3_tag(d_req3_tag),
        .rsp_done3(a_rsp_done[3]), .rsp_tag3(a_rsp_tag[3*8 +: 8]),
        .rdata2_valid(a_rdata_valid[2]), .rdata2_ready(d_rdata2_ready),
        .rdata2(a_rdata[2*256 +: 256]), .rdata2_last(a_rdata_last[2]),
        .rdata2_tag(a_rdata_tag[2*8 +: 8]),
        .wdata3_ready(a_wdata_ready[3]), .wdata3_valid(d_wdata3_valid),
        .wdata3(d_wdata3), .wmask3(d_wmask3),
        .ch2_busy(dma_ch2_busy), .ch2_done(dma_ch2_done), .ch2_error(dma_ch2_error),
        .ch3_busy(dma_ch3_busy), .ch3_done(dma_ch3_done), .ch3_error(dma_ch3_error),
        .irq_done(dma_irq_done), .irq_error(dma_irq_error),
        .dma_status(dma_status)
    );

    // ---------------- CPU AHB bridge (client 4)
    wire         c_req_valid, c_req_write;
    wire [31:0]  c_req_addr;
    wire [7:0]   c_req_beats, c_req_tag;
    wire         c_rdata_ready, c_wdata_valid;
    wire [255:0] c_wdata;
    wire [31:0]  c_wmask;

    eits_p10_ahb64_bridge u_cpu (
        .hclk(hclk), .hresetn(hresetn),
        .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite),
        .hsize(hsize), .hburst(hburst), .hprot(hprot), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .dclk(clk), .drst_n(rst_n),
        .req_valid(c_req_valid), .req_ready(a_req_ready[4]),
        .req_write(c_req_write), .req_addr(c_req_addr),
        .req_beats(c_req_beats), .req_tag(c_req_tag),
        .rdata_valid(a_rdata_valid[4]), .rdata_ready(c_rdata_ready),
        .rdata(a_rdata[4*256 +: 256]), .rdata_last(a_rdata_last[4]),
        .rdata_tag(a_rdata_tag[4*8 +: 8]),
        .rsp_done(a_rsp_done[4]), .rsp_tag(a_rsp_tag[4*8 +: 8]),
        .wdata_valid(c_wdata_valid), .wdata_ready(a_wdata_ready[4]),
        .wdata(c_wdata), .wmask(c_wmask)
    );

    // ---------------- VFB: native commands to the two isochronous clients
    wire vfb_is_wr = (vfb_cmd == 3'b000);
    wire vfb_is_rd = (vfb_cmd == 3'b001);
    wire vfb_bad   = vfb_cmd_en & ~vfb_is_wr & ~vfb_is_rd;

    wire [31:0] vfb_baddr = {1'b0, vfb_addr, 2'b00};          // native word address -> byte address

    assign a_req_valid = {c_req_valid, d_req3_valid, d_req2_valid,
                          vfb_cmd_en & vfb_is_wr & a_req_ready[0],
                          vfb_cmd_en & vfb_is_rd & a_req_ready[1]};
    assign a_req_write = {c_req_write, 1'b1, 1'b0, 1'b1, 1'b0};
    assign a_req_addr  = {c_req_addr, d_req3_addr, d_req2_addr, vfb_baddr, vfb_baddr};
    assign a_req_beats = {c_req_beats, d_req3_beats, d_req2_beats, 8'd1, 8'd1};
    assign a_req_tag   = {c_req_tag, d_req3_tag, d_req2_tag, 8'd1, 8'd0};

    assign vfb_cmd_ready = a_req_ready[0] & a_req_ready[1];

    // write data: VFB mask is native (1 = masked); the arbiter takes byte enables (1 = write)
    assign a_wdata_valid = {c_wdata_valid, d_wdata3_valid, 1'b0, vfb_wr_data_en, 1'b0};
    assign a_wdata       = {c_wdata, d_wdata3, 256'd0, vfb_wr_data, 256'd0};
    assign a_wmask       = {c_wmask, d_wmask3, 32'd0, ~vfb_wr_data_mask, 32'd0};
    assign vfb_wr_data_rdy = a_wdata_ready[1];

    // read data: client 0 has no ready (the VFB accepts every beat in its cycle)
    assign a_rdata_ready = {c_rdata_ready, 1'b1, d_rdata2_ready, 1'b1, 1'b1};
    assign vfb_rd_data_valid = a_rdata_valid[0];
    assign vfb_rd_data       = a_rdata[255:0];
    assign vfb_rd_data_end   = a_rdata_valid[0];

    reg vfb_bad_q;
    always @(posedge clk) begin
        if (!rst_n)        vfb_bad_q <= 1'b0;
        else if (vfb_bad)  vfb_bad_q <= 1'b1;
    end
    assign err = {vfb_bad_q, a_err};

    wire [4:0]  ab_busy;
    wire [39:0] ab_credit;
    assign client_busy   = ab_busy;
    assign client_credit = ab_credit;

    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_ddr_arb #(.RSP2_AW(5), .RSP4_AW(1), .RQ_AW(6), .WST4_DEPTH(1)) u_arb (
        .clk(clk), .rst_n(rst_n),
        .req_valid(a_req_valid), .req_ready(a_req_ready), .req_write(a_req_write),
        .req_addr(a_req_addr), .req_beats(a_req_beats), .req_tag(a_req_tag),
        .wdata_valid(a_wdata_valid), .wdata_ready(a_wdata_ready),
        .wdata(a_wdata), .wmask(a_wmask),
        .rdata_valid(a_rdata_valid), .rdata_ready(a_rdata_ready), .rdata(a_rdata),
        .rdata_last(a_rdata_last), .rdata_tag(a_rdata_tag),
        .rsp_done(a_rsp_done), .rsp_tag(a_rsp_tag),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr),
        .mi_cmd_ready(mi_cmd_ready), .mi_wr_data_rdy(mi_wr_data_rdy),
        .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid),
        .mi_rd_data_end(mi_rd_data_end), .mi_burst(mi_burst),
        .busy(ab_busy), .grant(/* open */), .credits(ab_credit), .err(a_err));
    /* verilator lint_on PINCONNECTEMPTY */
endmodule
