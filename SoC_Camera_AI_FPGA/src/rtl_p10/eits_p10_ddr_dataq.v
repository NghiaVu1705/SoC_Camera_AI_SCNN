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
module eits_p10_ddr_dataq #(parameter PIPE_CAM=0, parameter BRAM_DATA=0, parameter REG_OUT=0) (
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
    reg [11:0]  m_info [0:3] /* synthesis syn_ramstyle="registers" */;
    reg [25:0]  a0, a1, a2, a3;
    reg [4:0]   s0, s1, s2, s3;
    reg [4:0]   wseq;
    reg [2:0]   wp3, rp3;
    wire [1:0]  wp = wp3[1:0];
    wire [1:0]  rp = rp3[1:0];
    (* syn_preserve = 1 *) reg [1:0] rp_m_q;
    reg [2:0]   cnt;

    assign count     = cnt;
    assign head_info = m_info[rp_m_q];

    generate
        if (BRAM_DATA != 0) begin : g_bram_dm
            // 16 x native 18-bit SDPX9B (288 bits total = {mask[31:0], data[255:0]}).
            // 3-bit pointers wp3/rp3 guarantee wp3 != rp3 whenever pop occurs (1 <= cnt <= 4),
            // eliminating same-address read/write hazards. Output register updates on `pop`
            // (arbiter promote_d), directly absorbing od_data/od_mask with identical cycle timing.
            wire [287:0] push_dm = {push_mask, push_data};
            wire [287:0] head_dm_q;
            genvar di;
            for (di = 0; di < 16; di = di + 1) begin : g_dlane
                (* syn_ramstyle = "block_ram" *)
                reg [17:0] mem [0:31] /* synthesis syn_ramstyle="block_ram" */;
                reg [17:0] q_r;
                always @(posedge clk) begin
                    if (rst_n && push) mem[{2'b00, wp3}] <= push_dm[di*18 +: 18];
                    if (pop)           q_r               <= mem[{2'b00, rp3}];
                end
                assign head_dm_q[di*18 +: 18] = q_r;
            end
            assign head_data = head_dm_q[255:0];
            assign head_mask = head_dm_q[287:256];
        end else begin : g_reg_dm
            // 4 x 288-bit flip-flop array (frees 16 BSRAMs in the congested DDR3 corner).
            // Write and pop-capture enables are partitioned into <=144-FF / <=72-FF groups via
            // distinct syn_preserve control flops so no enable net can steal an LW channel.
            (* syn_ramstyle = "registers" *)
            reg [255:0] m_data [0:3] /* synthesis syn_ramstyle="registers" */;
            (* syn_ramstyle = "registers" *)
            reg [31:0]  m_mask [0:3] /* synthesis syn_ramstyle="registers" */;
            (* syn_preserve = 1 *) reg [1:0] wp_hi_q;
            (* syn_preserve = 1 *) reg [1:0] rp_d0_q, rp_d1_q, rp_d2_q, rp_d3_q;
            always @(posedge clk) begin
                if (!rst_n) begin
                    wp_hi_q <= 2'd0;
                    rp_d0_q <= 2'd0;
                    rp_d1_q <= 2'd0;
                    rp_d2_q <= 2'd0;
                    rp_d3_q <= 2'd0;
                end else begin
                    if (push) wp_hi_q <= wp + 2'd1;
                    if (pop) begin
                        rp_d0_q <= rp + 2'd1;
                        rp_d1_q <= rp + 2'd1;
                        rp_d2_q <= rp + 2'd1;
                        rp_d3_q <= rp + 2'd1;
                    end
                end
            end
            always @(posedge clk) begin
                if (push) begin
                    m_data[wp][127:0]      <= push_data[127:0];
                    m_data[wp_hi_q][255:128] <= push_data[255:128];
                    m_mask[wp_hi_q]        <= push_mask;
                end
            end
            wire [255:0] comb_data = {m_data[rp_d3_q][255:192], m_data[rp_d2_q][191:128],
                                      m_data[rp_d1_q][127:64],  m_data[rp_d0_q][63:0]};
            wire [31:0]  comb_mask = m_mask[rp_m_q];
            if (REG_OUT != 0) begin : g_reg_out
                (* syn_preserve = 1 *) reg [3:0] pop_en_q;
                reg [255:0] q_data_r;
                reg [31:0]  q_mask_r;
                always @(posedge clk) begin
                    if (!rst_n) begin
                        pop_en_q <= 4'd0;
                    end else begin
                        case ({push, pop})
                            2'b10:   pop_en_q <= 4'hF;
                            2'b01:   pop_en_q <= {4{(cnt != 3'd1)}};
                            default: pop_en_q <= pop_en_q;
                        endcase
                    end
                end
                always @(posedge clk) begin
                    if (pop && pop_en_q[0]) q_data_r[ 63:  0] <= comb_data[ 63:  0];
                    if (pop && pop_en_q[1]) q_data_r[127: 64] <= comb_data[127: 64];
                    if (pop && pop_en_q[2]) q_data_r[191:128] <= comb_data[191:128];
                    if (pop && pop_en_q[3]) begin
                        q_data_r[255:192] <= comb_data[255:192];
                        q_mask_r          <= comb_mask;
                    end
                end
                assign head_data = q_data_r;
                assign head_mask = q_mask_r;
            end else begin : g_comb_out
                assign head_data = comb_data;
                assign head_mask = comb_mask;
            end
        end
    endgenerate

    reg [25:0] head_ad_r;
    reg [4:0]  head_seq_r;
    always @(*) begin
        case (rp_m_q)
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
            wp3    <= 3'd0;
            rp3    <= 3'd0;
            rp_m_q <= 2'd0;
            cnt    <= 3'd0;
            wseq   <= 5'd0;
        end else begin
            if (push) begin
                wp3  <= wp3 + 3'd1;
                wseq <= wseq + 5'd1;
            end
            if (pop) begin
                rp3    <= rp3 + 3'd1;
                rp_m_q <= rp + 2'd1;
            end
            case ({push, pop})
                2'b10:   cnt <= cnt + 3'd1;
                2'b01:   cnt <= cnt - 3'd1;
                default: cnt <= cnt;
            endcase
        end
    end

    always @(posedge clk) begin
        if (rst_n && push) begin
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
    generate if (PIPE_CAM) begin : g_staged_cam
        reg [3:0] matches_q;
        reg [2:0] count_q;
        reg [4:0] next_seq_q;
        always @(posedge clk) begin
            matches_q <= hit_v;
            count_q <= cnt;
            next_seq_q <= wseq;
        end
        // The low two bits of next sequence equal the write pointer.
        // Offset zero names the youngest previously enqueued beat. The
        // snapshot is from BEFORE any push/pop on the same edge as the read.
        wire [1:0] newest = next_seq_q[1:0] - 2'd1;
        wire [3:0] age_hit;
        genvar k;
        for (k=0;k<4;k=k+1) begin : g_age
            wire [1:0] slot_index = newest-k[1:0];
            assign age_hit[k] = matches_q[slot_index] && count_q > k;
        end
        always @* begin
            cam_hit = |age_hit;
            if (age_hit[0]) cam_seq = next_seq_q-5'd1;
            else if (age_hit[1]) cam_seq = next_seq_q-5'd2;
            else if (age_hit[2]) cam_seq = next_seq_q-5'd3;
            else if (age_hit[3]) cam_seq = next_seq_q-5'd4;
            else cam_seq = 5'd0;
        end
    end else begin : g_comb_cam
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
    end endgenerate
endmodule
