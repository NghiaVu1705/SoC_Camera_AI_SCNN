// eits_p10_ddr_hub - DDR3 native-UI hub of the P10 SoC glue (contract S3.1 item 1, S3.3, S3.6, decisions D-02, D-06, D-20).
//
// = the text of eits_p10_ddr_subsys minus the descriptor DMA (u_dma, not instantiated: D-01), plus RAW client-2 / client-3
// ports, with the CPU bridge replaced by the read-combining eits_p10_ahb64_bridge_rc.  The arbiter (eits_p10_ddr_arb, owned by
// lane D), its parameters (RSP2_AW 5, RSP4_AW 1, RQ_AW 6, WST4_DEPTH 1) and the VFB mapping are unchanged.
//
// Collects five clients into one Gowin DDR3 native UI on the UI clock `clk` (= dma_clk, 100 MHz):
//   client 0: VFB display read    (VFB native command port, cmd = 3'b001)
//   client 1: VFB camera write    (VFB native command port, cmd = 3'b000)
//   client 2: engine / preprocess read            (raw port c2_*, from eits_p10_eng_xing)
//   client 3: engine / preprocess / camera write  (raw port c3_*, from eits_p10_eng_xing and the camera ring-DMA, tag bit 0 = camera)
//   client 4: CPU AHB64 window    (eits_p10_ahb64_bridge_rc, hclk -> clk crossing inside)
//
// The VFB side is the standard native UI of the Gowin VFB seen from the slave end: vfb_cmd 3'b000 write / 3'b001 read,
// vfb_addr = byte address >> 2, mask bit 1 = byte not written, command and write data are independent handshakes (data may
// precede, coincide with, or follow the command), read data returns in command order with one valid pulse per read command
// (vfb_rd_data_end = vfb_rd_data_valid).  The mi_* side is the same native UI towards the DDR3 IP (this module is its master);
// mi_burst is held 1 (every command is one 256-bit beat).  Commands other than 3'b000 / 3'b001 from the VFB are swallowed and
// reported in err[4].
//
// Raw client ports (arbiter client roles are fixed: 2 reads, 3 writes; the arbiter fixes the direction):
//   c2_req_valid/ready, c2_req_addr[31:0] (byte address, bits [4:0] ignored, bit 31 dropped), c2_req_beats[7:0] (1..255, 0 = 1);
//   c2_rdata_valid/ready, c2_rdata[255:0]: beats of a request in order (the arbiter reserves a response slot per beat at grant);
//   c3_req_*: as c2 plus c3_req_tag[7:0]; c3_wdata_valid/ready, c3_wdata[255:0], c3_wmask[31:0] (BYTE ENABLE, 1 = write; the
//   arbiter inverts once for the native mask); c3_rsp_done/c3_rsp_tag[7:0]: one pulse per request after command and data of its
//   last beat were accepted by the IP.  c2/c3 have no restriction on the order of request and data.
//
// CPU window (hclk = ddr_hclk): the AHB signals are those of eits_p10_ahb64_bridge_rc (haddr bits [30:5] = beat, bit 31 dropped);
// the guard eits_p10_ddr_h_guard in front of it makes bits [31:30] != 0 an AHB error.  rc_en / rd_ahead are quasi-static levels
// of the neural_clk register DDRX_CTRL[2] / [0] (default 1 / 0); they are synchronised into hclk here (2-FF, asynchronous
// preset / clear by hresetn, so the flops come out of reset with rc_en = 1 and rd_ahead = 0).
//
// Status (all registered in clk: single flop outputs, one cycle after the arbiter, for the dma_clk -> neural 2-FF of S2.6 row 13):
//   client_busy[4:0]   request pending or transaction outstanding per client
//   err[4:0]           [3:0] arbiter sticky flags (no clear input: they stay set until the DDR reset), [4] VFB command other than 000/001
//   client_credit[39:0] free response slots as reported by the arbiter (combinational, not for the 2-FF; the top may leave it open)
//
// `rst_n` is synchronous to `clk` (a registered replica of the dma reset root, see eits_p10_rst_rep); `hresetn` to `hclk`.
// Each reset may be asserted alone: the CPU bridge flushes itself and answers AHB ERROR until the DDR side is back.
module eits_p10_ddr_hub (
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

    // ---------------- client 2 (read) / client 3 (write) raw arbiter ports (engine path through eits_p10_eng_xing, camera ring-DMA tag 1)
    input  wire         c2_req_valid,
    output wire         c2_req_ready,
    input  wire [31:0]  c2_req_addr,
    input  wire [7:0]   c2_req_beats,
    output wire         c2_rdata_valid,
    input  wire         c2_rdata_ready,
    output wire [255:0] c2_rdata,
    input  wire         c3_req_valid,
    output wire         c3_req_ready,
    input  wire [31:0]  c3_req_addr,
    input  wire [7:0]   c3_req_beats,
    input  wire [7:0]   c3_req_tag,
    input  wire         c3_wdata_valid,
    output wire         c3_wdata_ready,
    input  wire [255:0] c3_wdata,
    input  wire [31:0]  c3_wmask,
    output wire         c3_rsp_done,
    output wire [7:0]   c3_rsp_tag,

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

    // ---------------- read-combining controls (neural_clk register DDRX_CTRL[2] / [0]; quasi-static, synchronised into hclk here)
    input  wire         rc_en,
    input  wire         rd_ahead,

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

    // ---------------- raw clients 2 / 3
    assign c2_req_ready   = a_req_ready[2];
    assign c3_req_ready   = a_req_ready[3];
    assign c2_rdata_valid = a_rdata_valid[2];
    assign c2_rdata       = a_rdata[2*256 +: 256];
    assign c3_wdata_ready = a_wdata_ready[3];
    assign c3_rsp_done    = a_rsp_done[3];
    assign c3_rsp_tag     = a_rsp_tag[3*8 +: 8];

    // ---------------- read-combining controls into hclk: 2-FF synchronisers, asynchronous preset / clear by hresetn
    // (defaults rc_en = 1, rd_ahead = 0 straight out of reset; no logic between the source flop and the first stage)
    /* verilator lint_off SYNCASYNCNET */
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg rc_en_s1,    rc_en_s2;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg rd_ahead_s1, rd_ahead_s2;
    always @(posedge hclk or negedge hresetn) begin
        if (!hresetn) begin
            rc_en_s1    <= 1'b1;
            rc_en_s2    <= 1'b1;
            rd_ahead_s1 <= 1'b0;
            rd_ahead_s2 <= 1'b0;
        end else begin
            rc_en_s1    <= rc_en;
            rc_en_s2    <= rc_en_s1;
            rd_ahead_s1 <= rd_ahead;
            rd_ahead_s2 <= rd_ahead_s1;
        end
    end
    /* verilator lint_on SYNCASYNCNET */

    // ---------------- local dma_clk reset replicas (S2.3: keep port rst_n <= 300 loads per rep)
    /* verilator lint_off SYNCASYNCNET */
    (* syn_keep = 1, syn_preserve = 1 *) reg hub_rst_cpu_q;
    (* syn_keep = 1, syn_preserve = 1 *) reg hub_rst_arb_q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            hub_rst_cpu_q <= 1'b0;
            hub_rst_arb_q <= 1'b0;
        end else begin
            hub_rst_cpu_q <= 1'b1;
            hub_rst_arb_q <= 1'b1;
        end
    end
    /* verilator lint_on SYNCASYNCNET */

    // ---------------- CPU AHB bridge (client 4)
    wire         c_req_valid, c_req_write;
    wire [31:0]  c_req_addr;
    wire [7:0]   c_req_beats, c_req_tag;
    wire         c_rdata_ready, c_wdata_valid;
    wire [255:0] c_wdata;
    wire [31:0]  c_wmask;

    eits_p10_ahb64_bridge_rc u_cpu (
        .hclk(hclk), .hresetn(hresetn),
        .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite),
        .hsize(hsize), .hburst(hburst), .hprot(hprot), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .rc_en(rc_en_s2), .rd_ahead(rd_ahead_s2),
        .dclk(clk), .drst_n(hub_rst_cpu_q),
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

    // ---------------- VFB: 2-entry registered command skid (breaks VFB <-> u_arb/g_ctx[0] ready/valid loop)
    wire vfb_is_wr = (vfb_cmd == 3'b000);
    wire vfb_is_rd = (vfb_cmd == 3'b001);
    wire vfb_good  = vfb_is_wr | vfb_is_rd;
    wire vfb_bad   = vfb_cmd_en & ~vfb_good;

    reg         sk0_v, sk1_v;
    (* syn_preserve = 1, syn_keep = 1 *) reg vfb_cmd_rdy_q;
    reg         sk0_wr, sk1_wr;
    reg  [28:0] sk0_ad, sk1_ad;
    assign vfb_cmd_ready = vfb_cmd_rdy_q;
    wire vfb_push = vfb_cmd_en & vfb_cmd_ready & vfb_good;
    wire sk_pop   = sk0_v & (sk0_wr ? a_req_ready[1] : a_req_ready[0]);

    always @(posedge clk) begin
        if (!hub_rst_arb_q) begin
            sk0_v         <= 1'b0;
            sk1_v         <= 1'b0;
            vfb_cmd_rdy_q <= 1'b1;
            sk0_wr        <= 1'b0;
            sk1_wr        <= 1'b0;
        end else begin
            case ({vfb_push, sk_pop})
                2'b10: begin
                    if (!sk0_v) begin
                        sk0_v  <= 1'b1;
                        sk0_wr <= vfb_is_wr;
                    end else begin
                        sk1_v         <= 1'b1;
                        vfb_cmd_rdy_q <= 1'b0;
                        sk1_wr        <= vfb_is_wr;
                    end
                end
                2'b01: begin
                    if (sk1_v) begin
                        sk0_v         <= 1'b1;
                        sk0_wr        <= sk1_wr;
                        sk1_v         <= 1'b0;
                        vfb_cmd_rdy_q <= 1'b1;
                    end else begin
                        sk0_v         <= 1'b0;
                    end
                end
                2'b11: begin
                    if (sk1_v) begin
                        sk0_v         <= 1'b1;
                        sk0_wr        <= sk1_wr;
                        sk1_v         <= 1'b1;
                        vfb_cmd_rdy_q <= 1'b0;
                        sk1_wr        <= vfb_is_wr;
                    end else begin
                        sk0_v         <= 1'b1;
                        sk0_wr        <= vfb_is_wr;
                    end
                end
                default: ;
            endcase
        end
    end
    always @(posedge clk) begin
        case ({vfb_push, sk_pop})
            2'b10: begin
                if (!sk0_v) sk0_ad <= vfb_addr;
                else        sk1_ad <= vfb_addr;
            end
            2'b01: begin
                if (sk1_v)  sk0_ad <= sk1_ad;
            end
            2'b11: begin
                if (sk1_v) begin
                    sk0_ad <= sk1_ad;
                    sk1_ad <= vfb_addr;
                end else begin
                    sk0_ad <= vfb_addr;
                end
            end
            default: ;
        endcase
    end

    wire [31:0] vfb_baddr = {1'b0, sk0_ad, 2'b00};            // native word address -> byte address

    assign a_req_valid = {c_req_valid, c3_req_valid, c2_req_valid,
                          sk0_v &  sk0_wr,
                          sk0_v & ~sk0_wr};
    assign a_req_write = {c_req_write, 1'b1, 1'b0, 1'b1, 1'b0};
    assign a_req_addr  = {c_req_addr, c3_req_addr, c2_req_addr, vfb_baddr, vfb_baddr};
    assign a_req_beats = {c_req_beats, c3_req_beats, c2_req_beats, 8'd1, 8'd1};
    assign a_req_tag   = {c_req_tag, c3_req_tag, 8'd0, 8'd1, 8'd0};

    // write data: VFB mask is native (1 = masked); the arbiter takes byte enables (1 = write)
    assign a_wdata_valid = {c_wdata_valid, c3_wdata_valid, 1'b0, vfb_wr_data_en, 1'b0};
    assign a_wdata       = {c_wdata, c3_wdata, 256'd0, vfb_wr_data, 256'd0};
    assign a_wmask       = {c_wmask, c3_wmask, 32'd0, ~vfb_wr_data_mask, 32'd0};
    assign vfb_wr_data_rdy = a_wdata_ready[1];

    // read data: client 0 has no ready (the VFB accepts every beat in its cycle); client 2 backpressure comes from the xing;
    // client 3 has no read data; client 4 pops under control of the bridge (it holds a beat at the FIFO head until hclk has taken it)
    assign a_rdata_ready = {c_rdata_ready, 1'b1, c2_rdata_ready, 1'b1, 1'b1};
    assign vfb_rd_data_valid = a_rdata_valid[0];
    assign vfb_rd_data       = a_rdata[255:0];
    assign vfb_rd_data_end   = a_rdata_valid[0];

    reg vfb_bad_q;
    always @(posedge clk) begin
        if (!hub_rst_cpu_q) vfb_bad_q <= 1'b0;
        else if (vfb_bad)   vfb_bad_q <= 1'b1;
    end

    // ---------------- status: registered in clk (the arbiter busy flags are combinational functions of several flops)
    wire [4:0]  ab_busy;
    wire [39:0] ab_credit;
    reg  [4:0]  busy_q, err_q;
    wire        sk_busy_rd = (sk0_v & ~sk0_wr) | (sk1_v & ~sk1_wr);
    wire        sk_busy_wr = (sk0_v &  sk0_wr) | (sk1_v &  sk1_wr);
    always @(posedge clk) begin
        if (!hub_rst_cpu_q) begin
            busy_q <= 5'd0;
            err_q  <= 5'd0;
        end else begin
            busy_q <= ab_busy | {3'd0, sk_busy_wr, sk_busy_rd};
            err_q  <= {vfb_bad_q, a_err};
        end
    end
    assign client_busy   = busy_q;
    assign client_credit = ab_credit;
    assign err           = err_q;

    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_ddr_arb #(.RSP2_AW(5), .RSP4_AW(1), .RSP4_DEPTH(1), .RQ_AW(6), .WST3_DEPTH(1), .WST4_DEPTH(1)) u_arb (
        .clk(clk), .rst_n(hub_rst_arb_q),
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
