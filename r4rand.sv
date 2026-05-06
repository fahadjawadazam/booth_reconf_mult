module tb;
    logic [1:0]  mode;
    logic [31:0] a, b;
    logic [15:0] p8_0, p8_1, p8_2, p8_3;
    logic [31:0] p16_0, p16_1;
    logic [63:0] p32;

    r4rc32_style_reconf dut (.mode, .i_a(a), .i_b(b),
        .o_p8_0(p8_0), .o_p8_1(p8_1), .o_p8_2(p8_2), .o_p8_3(p8_3),
        .o_p16_0(p16_0), .o_p16_1(p16_1), .o_p32(p32));

    int e8=0, e16=0, e32=0;

    initial begin
        for (int n = 0; n < 500; n++) begin
            logic [31:0] x, y;
            logic [15:0] g0,g1,g2,g3;
            logic [31:0] h0,h1;
            logic [63:0] q;
            x = $urandom(); y = $urandom();

            // Compute golden into precisely-sized vars so === is well-defined.
            g0 = $signed(x[ 7: 0]) * $signed(y[ 7: 0]);
            g1 = $signed(x[15: 8]) * $signed(y[15: 8]);
            g2 = $signed(x[23:16]) * $signed(y[23:16]);
            g3 = $signed(x[31:24]) * $signed(y[31:24]);
            h0 = $signed(x[15: 0]) * $signed(y[15: 0]);
            h1 = $signed(x[31:16]) * $signed(y[31:16]);
            q  = $signed(x)        * $signed(y);

            mode = 2'b00; a=x; b=y; #1;
            if (p8_0!==g0 || p8_1!==g1 || p8_2!==g2 || p8_3!==g3) e8++;

            mode = 2'b01; a=x; b=y; #1;
            if (p16_0!==h0 || p16_1!==h1) e16++;

            mode = 2'b10; a=x; b=y; #1;
            if (p32!==q) e32++;
        end
        $display("random: 8x8=%0d  16x16=%0d  32x32=%0d  errors out of 500",
                 e8, e16, e32);
        $finish;
    end
endmodule
