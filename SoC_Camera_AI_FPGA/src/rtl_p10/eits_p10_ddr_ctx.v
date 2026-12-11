// eits_p10_ddr_ctx - per-client request context of the DDR arbiter.
//
// Holds one active request (cv/cwr/cad/crem/ctag) and one queued request (nv).
// `req_ready` is a registered signal (the queued slot is free), yet a client
// that issues single-beat requests back to back is accepted every cycle: when
// the active request retires in the same cycle (`gsel` of its last beat) the
// incoming request is loaded straight into the active slot.
//
// `gsel` is the arbiter's grant of one beat of the active request in this
// cycle: the beat address advances by one 32-byte beat and the remaining
// count drops by one.  The request retires with its last beat.
module eits_p10_ddr_ctx (
    input  wire        clk,
    input  wire        rst_n,

    // client side
    input  wire        req_valid,
    output wire        req_ready,
    input  wire        req_wr,
    input  wire [25:0] req_ad,      // beat index = byte address[30:5]
    input  wire [7:0]  req_nb,      // beats, >= 1
    input  wire [7:0]  req_tag,

    // arbiter side
    input  wire        gsel,        // one beat of the active request granted now
    output reg         cv,          // active request valid
    output reg         cwr,         // active request is a write
    output reg         cst,         // at least one beat of the active request granted
    output reg  [25:0] cad,         // beat index of the next beat
    output reg  [7:0]  ctag,
    output wire        clast,       // exactly one beat left
    output reg         nv           // queued request valid
);
    reg [7:0]  crem;
    reg        nwr;
    reg [25:0] nad;
    reg [7:0]  nrem;
    reg [7:0]  ntag;
    reg        clast_q, nlast_q;

    assign req_ready = ~nv;
    assign clast     = clast_q;

    wire inc       = req_valid & ~nv;
    wire free      = ~cv | (gsel & clast_q);
    wire clast_dec = (crem == 8'd2);
    wire req_last  = (req_nb == 8'd1);
    // Precompute increment/decrement outside the nested conditionals so Gowin maps
    // the 26-bit beat address counter to a dedicated carry ALU rather than a LUT tree.
    (* syn_keep = 1 *) wire [25:0] cad_inc  = cad + 26'd1;
    (* syn_keep = 1 *) wire [7:0]  crem_dec = crem - 8'd1;

    // Control state only resets on rst_n; payload fields (cad/crem/ctag/nad/nrem/ntag)
    // are overwritten when cv/nv are loaded and are only observed while cv == 1.
    always @(posedge clk) begin
        if (!rst_n) begin
            cv      <= 1'b0;
            cwr     <= 1'b0;
            cst     <= 1'b0;
            nv      <= 1'b0;
            nwr     <= 1'b0;
            clast_q <= 1'b0;
            nlast_q <= 1'b0;
        end else begin
            if (gsel) begin
                cst     <= 1'b1;
                clast_q <= clast_dec;
            end
            if (free) begin
                if (nv) begin
                    cv      <= 1'b1;
                    cwr     <= nwr;
                    cst     <= 1'b0;
                    nv      <= 1'b0;
                    clast_q <= nlast_q;
                end else if (inc) begin
                    cv      <= 1'b1;
                    cwr     <= req_wr;
                    cst     <= 1'b0;
                    clast_q <= req_last;
                end else begin
                    cv      <= 1'b0;
                    cst     <= 1'b0;
                    clast_q <= 1'b0;
                end
            end else if (inc) begin
                nv      <= 1'b1;
                nwr     <= req_wr;
                nlast_q <= req_last;
            end
        end
    end

    // Precompute next-value candidates purely from registered/early inputs so late gsel
    // only enters 1 LUT level on CE and 0 LUT levels on D for cad/crem/ctag/nad/nrem/ntag.
    wire        reload_en    = nv | inc;
    wire [25:0] reload_ad    = nv ? nad  : req_ad;
    wire [7:0]  reload_rem   = nv ? nrem : req_nb;
    wire [7:0]  reload_tag   = nv ? ntag : req_tag;
    wire        c_load_idle  = ~cv & reload_en;
    wire        c_grant_en   = cv & (~clast_q | reload_en);
    wire        c_upd_en     = c_load_idle | (gsel & c_grant_en);
    wire        ctag_upd_en  = reload_en & (~cv | (gsel & clast_q));
    // nad/nrem/ntag are only observed while nv == 1; capturing on inc (= req_valid & ~nv)
    // is cycle-identical and removes the 5-LUT gsel priority cone from nad/CE on clk_x1.
    wire        n_upd_en     = inc;
    wire [25:0] cad_next_d   = (~cv | clast_q) ? reload_ad  : cad_inc;
    wire [7:0]  crem_next_d  = (~cv | clast_q) ? reload_rem : crem_dec;

    always @(posedge clk) begin
        if (c_upd_en) begin
            cad  <= cad_next_d;
            crem <= crem_next_d;
        end
        if (ctag_upd_en) begin
            ctag <= reload_tag;
        end
        if (n_upd_en) begin
            nad  <= req_ad;
            nrem <= req_nb;
            ntag <= req_tag;
        end
    end
endmodule
