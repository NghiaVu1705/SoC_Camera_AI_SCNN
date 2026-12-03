// TMDS public wrapper: independent 50 -> 100 -> 371.25/74.25 MHz cascade.
// Generated profiles: GowinIDE 1.9.12.03, PLL_ADV 1.0, exact GW5AST-138 B.
// Child source SHA256 a06585b9111396d7a5d31f197dc1baf8abbbf290dabee48ec90fa0a105f0b19a.
// Child generated outer wiring is retained below; its input is the pre-PLL.
// UG306-1.0.9E Table 5-2 pp39-40 requires stable input before reset/restart
// and continuous >=2 ms LOCK qualification. Neither PLL depends on DDR.
module TMDS_PLL(
    clkin,
    init_clk,
    clkout0,
    clkout1,
    lock
);
input clkin;
input init_clk;
output clkout0;
output clkout1;
output lock;

wire pre_clk_100;
wire pre_lock;
wire video_lock;
wire video_init_lock;
wire [5:0] icpsel;
wire [2:0] lpfres;
wire pll_rst;
localparam [16:0] LOCK_STABLE_LAST = 17'd99999;

// Configuration-time initial values match the vendor PLL_INIT power-on style.
(* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *)
reg [1:0] pre_lock_sync = 2'b00;
reg [16:0] pre_lock_count = 17'd0;
reg pre_qualified = 1'b0;

always @(posedge init_clk or negedge pre_lock) begin
    if (!pre_lock)
        pre_lock_sync <= 2'b00;
    else
        pre_lock_sync <= {pre_lock_sync[0], 1'b1};
end
always @(posedge init_clk or negedge pre_lock) begin
    if (!pre_lock) begin
        pre_lock_count <= 17'd0;
        pre_qualified <= 1'b0;
    end else if (!pre_lock_sync[1]) begin
        pre_lock_count <= 17'd0;
        pre_qualified <= 1'b0;
    end else if (!pre_qualified) begin
        if (pre_lock_count == LOCK_STABLE_LAST)
            pre_qualified <= 1'b1;
        else
            pre_lock_count <= pre_lock_count + 17'd1;
    end
end

// Any upstream loss restarts child initialization after upstream recovery.
wire video_init_reset = !pre_qualified;
wire video_qual_resetn = pre_qualified && video_init_lock;
(* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *)
reg [1:0] video_lock_sync = 2'b00;
reg [16:0] video_lock_count = 17'd0;
reg video_qualified = 1'b0;
always @(posedge init_clk or negedge video_qual_resetn) begin
    if (!video_qual_resetn)
        video_lock_sync <= 2'b00;
    else
        video_lock_sync <= {video_lock_sync[0], 1'b1};
end
always @(posedge init_clk or negedge video_qual_resetn) begin
    if (!video_qual_resetn) begin
        video_lock_count <= 17'd0;
        video_qualified <= 1'b0;
    end else if (!video_lock_sync[1]) begin
        video_lock_count <= 17'd0;
        video_qualified <= 1'b0;
    end else if (!video_qualified) begin
        if (video_lock_count == LOCK_STABLE_LAST)
            video_qualified <= 1'b1;
        else
            video_lock_count <= video_lock_count + 17'd1;
    end
end
assign lock = pre_qualified && video_qualified && pre_lock && video_init_lock;

TMDS_PREF_100 u_pre (
    .clkin(clkin), .init_clk(init_clk),
    .clkout0(pre_clk_100), .lock(pre_lock)
);

// Same child MOD/PLL_INIT connections and parameters as generated TMDS_VIDEO_742.
TMDS_PLL_MOD u_pll (
    .clkout1(clkout1), .clkout0(clkout0), .lock(video_lock),
    .clkin(pre_clk_100), .reset(pll_rst),
    .icpsel(icpsel), .lpfres(lpfres), .lpfcap(2'b00)
);
PLL_INIT u_pll_init (
    .CLKIN(init_clk), .I_RST(video_init_reset), .O_RST(pll_rst),
    .PLLLOCK(video_lock), .O_LOCK(video_init_lock),
    .ICPSEL(icpsel), .LPFRES(lpfres)
);
defparam u_pll_init.CLK_PERIOD = 20;
defparam u_pll_init.MULTI_FAC = 37;
endmodule

// Exact generated pre-PLL outer wrapper; SHA256
// 809c85869908d84f73d72445f6bd56ad75a10f826c1ef297a8fa9a61f9d31db7.
module TMDS_PREF_100(
    clkin,
    init_clk,
    clkout0,
    lock
);


input clkin;
input init_clk;
output clkout0;
output lock;
wire [5:0] icpsel;
wire [2:0] lpfres;
wire pll_lock;
wire pll_rst;


    TMDS_PREF_100_MOD u_pll(
        .clkout0(clkout0),
        .lock(pll_lock),
        .clkin(clkin),
        .reset(pll_rst),
        .icpsel(icpsel),
        .lpfres(lpfres),
        .lpfcap(2'b00)
    );


    PLL_INIT u_pll_init(
        .CLKIN(init_clk),
        .I_RST(1'b0),
        .O_RST(pll_rst),
        .PLLLOCK(pll_lock),
        .O_LOCK(lock),
        .ICPSEL(icpsel),
        .LPFRES(lpfres)
    );
    defparam u_pll_init.CLK_PERIOD = 20;
    defparam u_pll_init.MULTI_FAC = 16;


endmodule
