// p10_dm_funcs.vh - hash / chain / mask / error functions of the independent DV of eits_p10_ddr_mux (block DM).
// Included INSIDE a module body (p10_dm_mem_model.v and tb_p10_ddr_mux.v).  Every function is the Verilog copy of the
// function of the same name in Verification/engine/p10_dm_ref.py; the testbench proves the equality with the known-answer
// files kat_*.hex that the Python reference writes (a mismatch is a testbench failure, never hidden).
function automatic [63:0] f_smix(input [63:0] x);
  reg [63:0] z;
  begin
    z = x + 64'h9E3779B97F4A7C15;
    z = (z ^ (z >> 30)) * 64'hBF58476D1CE4E5B9;
    z = (z ^ (z >> 27)) * 64'h94D049BB133111EB;
    f_smix = z ^ (z >> 31);
  end
endfunction

function automatic [63:0] f_rotl(input [63:0] x, input integer n);
  begin
    f_rotl = (x << n) | (x >> (64 - n));
  end
endfunction

// 256-bit content of read-space line `line` (= byte address >> 5)
function automatic [255:0] f_rd_word(input [26:0] line);
  reg [63:0] k, l64;
  reg [63:0] w0, w1, w2, w3;
  begin
    l64 = {37'd0, line};
    k = {16'hA5A5, 48'd0} ^ (l64 << 2);
    w0 = f_smix(k ^ 64'd0);
    w1 = f_smix(k ^ 64'd1);
    w2 = f_smix(k ^ 64'd2);
    w3 = f_smix(k ^ 64'd3);
    f_rd_word = {w3, w2, w1, w0};
  end
endfunction

// initial content of write-window line `line`
function automatic [255:0] f_wi_word(input [26:0] line);
  reg [63:0] k, l64;
  reg [63:0] w0, w1, w2, w3;
  begin
    l64 = {37'd0, line};
    k = {16'h5A5A, 48'd0} ^ (l64 << 2);
    w0 = f_smix(k ^ 64'd0);
    w1 = f_smix(k ^ 64'd1);
    w2 = f_smix(k ^ 64'd2);
    w3 = f_smix(k ^ 64'd3);
    f_wi_word = {w3, w2, w1, w0};
  end
endfunction

// data of beat k of write request number idx
function automatic [255:0] f_wr_word(input [31:0] idx, input [7:0] k);
  reg [63:0] b;
  reg [63:0] w0, w1, w2, w3;
  begin
    b = {8'hC3, 56'd0} ^ ({32'd0, idx} << 12) ^ ({56'd0, k} << 2);
    w0 = f_smix(b ^ 64'd0);
    w1 = f_smix(b ^ 64'd1);
    w2 = f_smix(b ^ 64'd2);
    w3 = f_smix(b ^ 64'd3);
    f_wr_word = {w3, w2, w1, w0};
  end
endfunction

// byte mask of beat k of write request idx (mode mm): 0 all ones, 1 random, 2 contiguous run, 3 one byte, 4 alternate, 5 zero
function automatic [31:0] f_mask(input [3:0] mm, input [31:0] idx, input [7:0] k);
  reg [63:0] h, t, n, o;
  begin
    h = f_smix({8'hB7, 56'd0} ^ ({32'd0, idx} << 8) ^ {56'd0, k});
    case (mm)
      4'd0: f_mask = 32'hFFFFFFFF;
      4'd1: f_mask = h[31:0];
      4'd2: begin
        n = 64'd1 + ((h >> 32) % 64'd32);
        o = (h >> 40) % (64'd33 - n);
        t = (((64'd1 << n) - 64'd1) << o);
        f_mask = t[31:0];
      end
      4'd3: begin
        n = (h >> 32) % 64'd32;
        t = (64'd1 << n);
        f_mask = t[31:0];
      end
      4'd4: f_mask = h[32] ? 32'h55555555 : 32'hAAAAAAAA;
      4'd5: f_mask = 32'd0;
      default: f_mask = 32'hFFFFFFFF;
    endcase
  end
endfunction

function automatic [63:0] f_fold_data(input [255:0] d);
  begin
    f_fold_data = d[63:0] ^ f_rotl(d[127:64], 13) ^ f_rotl(d[191:128], 29) ^ f_rotl(d[255:192], 47);
  end
endfunction

function automatic [63:0] f_chain(input [63:0] h, input [63:0] w);
  reg [63:0] t;
  begin
    t = (h ^ w) * 64'h00000100000001B3;
    f_chain = t ^ (t >> 29);
  end
endfunction

function automatic [63:0] f_fold_rd(input [255:0] d, input last, input err);
  reg [63:0] w;
  begin
    w = f_fold_data(d);
    if (last) w = w ^ 64'h8000000000000001;
    if (err) w = w ^ 64'h4000000000000002;
    f_fold_rd = w;
  end
endfunction

function automatic [63:0] f_fold_wr(input [31:0] addr, input [255:0] d, input [31:0] mask, input last);
  reg [63:0] w;
  begin
    w = f_fold_data(d) ^ ({32'd0, mask} * 64'h9E3779B97F4A7C15) ^ ({32'd0, addr} * 64'hC2B2AE3D27D4EB4F);
    if (last) w = w ^ 64'h1234567890ABCDEF;
    f_fold_wr = w;
  end
endfunction

// {fail, pattern[1:0], h[63:0]} of the read request starting at line sl
function automatic [66:0] f_rd_err_req(input [26:0] sl, input [15:0] thr);
  reg [63:0] h;
  begin
    h = f_smix({8'hE1, 56'd0} ^ {37'd0, sl});
    f_rd_err_req = {(h[15:0] < thr), h[17:16], h};
  end
endfunction

function automatic f_rd_err_beat(input [26:0] sl, input integer k, input integer nb, input [15:0] thr);
  reg [66:0] e;
  reg [63:0] h;
  integer bi;
  begin
    e = f_rd_err_req(sl, thr);
    h = e[63:0];
    bi = 20 + (k & 31);
    if (!e[66]) f_rd_err_beat = 1'b0;
    else begin
      case (e[65:64])
        2'd0: f_rd_err_beat = 1'b1;
        2'd1: f_rd_err_beat = (k == nb - 1);
        2'd2: f_rd_err_beat = (k == 0);
        default: f_rd_err_beat = h[bi];
      endcase
    end
  end
endfunction

// {fail, mode} of the write request whose first beat is in line fl (mode 1: rsp_error one cycle before the done pulse)
function automatic [1:0] f_wr_err_req(input [26:0] fl, input [15:0] thr);
  reg [63:0] h;
  begin
    h = f_smix({8'hE2, 56'd0} ^ {37'd0, fl});
    f_wr_err_req = {(h[15:0] < thr), h[16]};
  end
endfunction
