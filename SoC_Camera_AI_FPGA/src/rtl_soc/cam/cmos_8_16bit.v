// copied verbatim from the predecessor project (Hardware/FPGA/src/cmos_8_16bit.v), origin: Sipeed/Gowin cam2dvi example with local fixes
module cmos_8_16bit(
	input              rst,
	input              pclk,
	input [7:0]        pdata_i,
	input              de_i,
	output reg[15:0]   pdata_o,
	output reg	       hblank,
	// Một xung clock-enable trên PCLK cho mỗi word RGB565 đã ghép xong.
	// Không được dùng tín hiệu này làm clock fabric: bản cũ tạo clock generic
	// từ Q của FF, gây PR1014 và làm timing camera phụ thuộc routing data.
	output reg         de_o
);

	reg[7:0] pdata_i_d0;
	reg x_cnt;
	reg de_d1;   // FIX: chuyển khai báo lên đầu module (dùng ở dòng `if(de_i & !de_d1)` bên dưới) — tránh declaration-after-use chặn Icarus/Verilator
	always@(posedge pclk or posedge rst)	//Latch
	begin
		if(rst)
			pdata_i_d0 <= 8'd0;
		else
			pdata_i_d0 <= pdata_i;
	end

	always@(posedge pclk or posedge rst)	//
	begin
		if(rst)
			x_cnt <= 1'b0;
		else if(!de_i)
			x_cnt <= 1'b0;
		else if(!de_d1)
			x_cnt <= 1;
		else
			x_cnt <= ~x_cnt ;

	end

	always@(posedge pclk or posedge rst)
	begin
		if(rst)
			de_o <= 1'b0;
		else
			de_o <= de_i && x_cnt;
	end

	// de_d1 đã khai báo ở đầu module; de_d2 dự phòng nếu cần thêm 1 nhịp trễ
	always@(posedge pclk or posedge rst)begin
		if(rst) begin
			de_d1 <= 1'b0;
			hblank <= 1'b0;
		end else begin
			de_d1 <= de_i;
			//de_d2 <= de_d1;
			hblank <= de_d1;
		end
	end 


	always@(posedge pclk or posedge rst)
	begin
		if(rst)
			pdata_o <= 16'd0;
		else if(de_i && x_cnt)
			pdata_o <= {pdata_i_d0,pdata_i};
		else
			pdata_o <= pdata_o;
	end

endmodule 
