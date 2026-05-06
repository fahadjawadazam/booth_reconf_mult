module tb;
    logic [1:0]  mode;
    logic [31:0] a, b;
    logic [15:0] p8 [0:3];
    logic [31:0] p16 [0:1];
    logic [63:0] p32;

    r4rc32_style_reconf dut (
        .mode(mode), .i_a(a), .i_b(b),
        .o_p8_0(p8[0]), .o_p8_1(p8[1]), .o_p8_2(p8[2]), .o_p8_3(p8[3]),
        .o_p16_0(p16[0]), .o_p16_1(p16[1]),
        .o_p32(p32)
    );

    int errors = 0;

    task automatic check32(input [31:0] x, input [31:0] y);
        logic signed [63:0] e;
        mode = 2'b10; a = x; b = y; #1;
        e = $signed(x) * $signed(y);
        $display("32x32: %08h*%08h = %016h (exp %016h) %s",
                 x, y, p32, e, (p32===e)?"OK":"FAIL");
        if (p32 !== e) errors++;
    endtask

    task automatic check16(input [31:0] x, input [31:0] y);
        logic signed [31:0] e0, e1;
        mode = 2'b01; a = x; b = y; #1;
        e0 = $signed(x[15: 0]) * $signed(y[15: 0]);
        e1 = $signed(x[31:16]) * $signed(y[31:16]);
        $display("16x16 L0: %04h*%04h = %08h (exp %08h) %s",
                 x[15:0], y[15:0], p16[0], e0, (p16[0]===e0)?"OK":"FAIL");
        $display("16x16 L1: %04h*%04h = %08h (exp %08h) %s",
                 x[31:16], y[31:16], p16[1], e1, (p16[1]===e1)?"OK":"FAIL");
        if (p16[0] !== e0) errors++;
        if (p16[1] !== e1) errors++;
    endtask

    task automatic check8(input [31:0] x, input [31:0] y);
        logic signed [15:0] e [0:3];
        mode = 2'b00; a = x; b = y; #1;
        e[0] = $signed(x[ 7: 0]) * $signed(y[ 7: 0]);
        e[1] = $signed(x[15: 8]) * $signed(y[15: 8]);
        e[2] = $signed(x[23:16]) * $signed(y[23:16]);
        e[3] = $signed(x[31:24]) * $signed(y[31:24]);
        for (int i=0;i<4;i++) begin
            $display("8x8 L%0d: %02h*%02h = %04h (exp %04h) %s",
                     i, x[8*i+:8], y[8*i+:8], p8[i], e[i],
                     (p8[i]===e[i])?"OK":"FAIL");
            if (p8[i] !== e[i]) errors++;
        end
    endtask

    initial begin
        check8(32'h03020102, 32'h03020302);
        check8(32'h7f808001, 32'h7f8001ff);
        check16(32'h00030005, 32'hfffd0007);
        check16(32'h7fff8000, 32'h80007fff);
        check32(32'h00000003, 32'h00000005);
        check32(32'hffffffff, 32'hffffffff);
        check32(32'h7fffffff, 32'h7fffffff);
        check32(32'hdeadbeef, 32'hcafebabe);
        check32(32'h80000000, 32'h80000000);
        $display("=== errors=%0d ===", errors);
        $finish;
    end
endmodule
