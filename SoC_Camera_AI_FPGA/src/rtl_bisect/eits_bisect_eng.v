// eits_bisect_eng - routability experiment E1: the engine slice alone (no AE350, no PLL, no EXTS bridge) driven
// by an internal APB pseudo-master that writes pseudo-random words to every window, submits jobs, reads all
// results and folds them into one LED. clk = 50 MHz oscillator pin. NOT part of any product build.
module eits_bisect_eng (
    input  wire       clk,
    input  wire       rst_n,
    output wire [4:0] state_led
);
    reg [15:0] rst_cnt = 16'd0;
    wire rstn_i = rst_cnt[15];
    always @(posedge clk) if (!rst_n) rst_cnt <= 16'd0; else if (!rst_cnt[15]) rst_cnt <= rst_cnt + 16'd1;

    reg        psel, penable, pwrite;
    reg [11:0] paddr;
    reg [31:0] pwdata;
    wire [31:0] prdata; wire pready, pslverr, irq, busy_o, done_o, fault_o;
    eits_engine_top #(.CLK_MHZ(16'd50)) u_eng (
        .clk_neural(clk), .rst_n(rstn_i), .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .irq(irq), .busy_o(busy_o), .done_o(done_o), .fault_o(fault_o));

    // pseudo-random data
    reg [31:0] lfsr = 32'hACE1_2468;
    always @(posedge clk) lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};

    // sequence: a running word counter over the window map; phases: write ENABLE, write windows, submit, read results
    reg [2:0]  ph;
    reg [11:0] addr_q;
    reg [31:0] fold;
    reg [1:0]  sub;
    always @(posedge clk) begin
        if (!rstn_i) begin
            psel <= 1'b0; penable <= 1'b0; pwrite <= 1'b0; paddr <= 12'd0; pwdata <= 32'd0;
            ph <= 3'd0; addr_q <= 12'd0; fold <= 32'd0; sub <= 2'd0;
        end else begin
            case (sub)
                2'd0: begin  // setup phase
                    psel <= 1'b1; penable <= 1'b0;
                    case (ph)
                        3'd0: begin pwrite <= 1'b1; paddr <= 12'h004; pwdata <= 32'h5; end
                        3'd1: begin pwrite <= 1'b1; paddr <= 12'h100 + {addr_q[7:0], 2'b00} % 12'h100; pwdata <= lfsr; end
                        3'd2: begin pwrite <= 1'b1; paddr <= 12'h200 + {addr_q[8:0], 2'b00} % 12'h200; pwdata <= lfsr; end
                        3'd3: begin pwrite <= 1'b1; paddr <= 12'h400 + ({addr_q[8:0], 2'b00} % 12'h300); pwdata <= lfsr; end
                        3'd4: begin pwrite <= 1'b1; paddr <= 12'h014; pwdata <= 32'h1; end
                        default: begin pwrite <= 1'b0; paddr <= 12'h800 + {addr_q[7:0], 2'b00}; end
                    endcase
                    sub <= 2'd1;
                end
                2'd1: begin penable <= 1'b1; sub <= 2'd2; end
                default: begin
                    if (!pwrite) fold <= {fold[30:0], fold[31]} ^ prdata;
                    psel <= 1'b0; penable <= 1'b0; sub <= 2'd0;
                    addr_q <= addr_q + 12'd1;
                    if (addr_q[8:0] == 9'h1FF) ph <= (ph == 3'd5) ? 3'd1 : ph + 3'd1;
                    if (ph == 3'd0) ph <= 3'd1;
                end
            endcase
        end
    end
    assign state_led = {^fold, busy_o, done_o, fault_o, irq};
endmodule
