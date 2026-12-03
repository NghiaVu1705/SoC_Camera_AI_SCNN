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

    assign req_ready = ~nv;
    assign clast     = (crem == 8'd1);

    wire inc  = req_valid & ~nv;
    wire free = ~cv | (gsel & clast);

    always @(posedge clk) begin
        if (!rst_n) begin
            cv   <= 1'b0;
            cwr  <= 1'b0;
            cst  <= 1'b0;
            cad  <= 26'd0;
            crem <= 8'd0;
            ctag <= 8'd0;
            nv   <= 1'b0;
            nwr  <= 1'b0;
            nad  <= 26'd0;
            nrem <= 8'd0;
            ntag <= 8'd0;
        end else begin
            if (gsel) begin
                cad  <= cad + 26'd1;
                crem <= crem - 8'd1;
                cst  <= 1'b1;
            end
            if (free) begin
                if (nv) begin
                    cv   <= 1'b1;
                    cwr  <= nwr;
                    cad  <= nad;
                    crem <= nrem;
                    ctag <= ntag;
                    cst  <= 1'b0;
                    nv   <= 1'b0;
                end else if (inc) begin
                    cv   <= 1'b1;
                    cwr  <= req_wr;
                    cad  <= req_ad;
                    crem <= req_nb;
                    ctag <= req_tag;
                    cst  <= 1'b0;
                end else begin
                    cv   <= 1'b0;
                    cst  <= 1'b0;
                end
            end else if (inc) begin
                nv   <= 1'b1;
                nwr  <= req_wr;
                nad  <= req_ad;
                nrem <= req_nb;
                ntag <= req_tag;
            end
        end
    end
endmodule
