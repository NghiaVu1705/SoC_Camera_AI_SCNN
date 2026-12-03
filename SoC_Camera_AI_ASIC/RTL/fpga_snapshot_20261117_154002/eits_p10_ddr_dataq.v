// eits_p10_ddr_dataq - write-beat queue of the DDR arbiter with a beat-address CAM.
//
// Four entries {data[255:0], native mask[31:0], beat address, info, sequence number}.  Data, mask and
// info live in small asynchronous-read arrays that are explicitly flip-flop arrays (`syn_ramstyle =
// "registers"`: 4 x 300 bits = 1,200 bits is far below the block-RAM threshold of contract rule MR-3,
// 380 x ceil(300/36) = 3,420 bits, and GW5AST-138B has no distributed RAM); beat addresses and sequence
// numbers are plain registers so every entry can be compared with the lookup address in one cycle.
//
// Every pushed beat gets the next 5-bit sequence number (counts pushes modulo 32).  `cam_hit` /
// `cam_seq` report the YOUNGEST entry whose address equals `cam_ad` and its sequence number.  The
// arbiter makes a read wait until the IP data channel has accepted that beat (RAW ordering): the beat
// with sequence number s is accepted when the number of accepted data beats exceeds s, so no adder is
// needed on the lookup path.  `head_seq` is the sequence number of the head entry.
module eits_p10_ddr_dataq (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         push,
    input  wire [255:0] push_data,
    input  wire [31:0]  push_mask,
    input  wire [25:0]  push_ad,
    input  wire [11:0]  push_info,

    input  wire         pop,          // consume the head (count != 0)
    output wire [255:0] head_data,
    output wire [31:0]  head_mask,
    output wire [25:0]  head_ad,
    output wire [11:0]  head_info,
    output wire [4:0]   head_seq,
    output wire [2:0]   count,

    input  wire [25:0]  cam_ad,
    output reg          cam_hit,
    output reg  [4:0]   cam_seq
);
    (* syn_ramstyle = "registers" *)
    reg [255:0] m_data [0:3] /* synthesis syn_ramstyle="registers" */;
    (* syn_ramstyle = "registers" *)
    reg [31:0]  m_mask [0:3] /* synthesis syn_ramstyle="registers" */;
    (* syn_ramstyle = "registers" *)
    reg [11:0]  m_info [0:3] /* synthesis syn_ramstyle="registers" */;
    reg [25:0]  a0, a1, a2, a3;
    reg [4:0]   s0, s1, s2, s3;
    reg [4:0]   wseq;
    reg [1:0]   wp, rp;
    reg [2:0]   cnt;

    assign count     = cnt;
    assign head_data = m_data[rp];
    assign head_mask = m_mask[rp];
    assign head_info = m_info[rp];

    reg [25:0] head_ad_r;
    reg [4:0]  head_seq_r;
    always @(*) begin
        case (rp)
            2'd0:    begin head_ad_r = a0; head_seq_r = s0; end
            2'd1:    begin head_ad_r = a1; head_seq_r = s1; end
            2'd2:    begin head_ad_r = a2; head_seq_r = s2; end
            default: begin head_ad_r = a3; head_seq_r = s3; end
        endcase
    end
    assign head_ad  = head_ad_r;
    assign head_seq = head_seq_r;

    always @(posedge clk) begin
        if (!rst_n) begin
            wp   <= 2'd0;
            rp   <= 2'd0;
            cnt  <= 3'd0;
            wseq <= 5'd0;
        end else begin
            if (push) begin
                wp   <= wp + 2'd1;
                wseq <= wseq + 5'd1;
            end
            if (pop)  rp <= rp + 2'd1;
            case ({push, pop})
                2'b10:   cnt <= cnt + 3'd1;
                2'b01:   cnt <= cnt - 3'd1;
                default: cnt <= cnt;
            endcase
        end
    end

    always @(posedge clk) begin
        if (rst_n && push) begin
            m_data[wp] <= push_data;
            m_mask[wp] <= push_mask;
            m_info[wp] <= push_info;
            case (wp)
                2'd0:    begin a0 <= push_ad; s0 <= wseq; end
                2'd1:    begin a1 <= push_ad; s1 <= wseq; end
                2'd2:    begin a2 <= push_ad; s2 <= wseq; end
                default: begin a3 <= push_ad; s3 <= wseq; end
            endcase
        end
    end

    // entry i is valid when (i - rp) mod 4 < cnt; the youngest valid match wins
    wire [3:0] hit_v = {(a3 == cam_ad), (a2 == cam_ad), (a1 == cam_ad), (a0 == cam_ad)};
    reg  [1:0] o;
    reg  [1:0] ix;
    reg        e_hit;
    reg  [4:0] e_seq;
    integer    n;
    always @(*) begin
        cam_hit = 1'b0;
        cam_seq = 5'd0;
        o       = 2'd0;
        ix      = 2'd0;
        e_hit   = 1'b0;
        e_seq   = 5'd0;
        // ascending age: a later (younger) match overrides an earlier one
        for (n = 0; n < 4; n = n + 1) begin
            o  = n[1:0];
            ix = rp + o;
            e_hit = hit_v[ix];
            case (ix)
                2'd0:    e_seq = s0;
                2'd1:    e_seq = s1;
                2'd2:    e_seq = s2;
                default: e_seq = s3;
            endcase
            if (e_hit && ({1'b0, o} < cnt)) begin
                cam_hit = 1'b1;
                cam_seq = e_seq;
            end
        end
    end
endmodule
