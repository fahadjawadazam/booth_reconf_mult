`timescale 1ns/1ps

///////////////////////////////////////////////////////////////////////////////
// r4rc32_style_reconf : top-level reconfigurable multiplier.
//
// Architecture
//   Four shared 32x8 Booth slices. Each slice owns one byte of B, and its
//   internal A-operand width is reconfigured per mode:
//     mode 00 (4x8) : A is one sign-extended byte
//     mode 01 (2x16): A is one sign-extended halfword
//     mode 10 (32x32): A is the full 32-bit input
//   The B-side reconfiguration is the Type-I / Type-II decision: each slice
//   treats its B byte as either an unsigned positional contribution or a
//   signed contribution, depending on which byte position is being computed.
//
// Slice replacement vs. the original starting file
//   The behavioural `$signed(a) * $signed(b)` inside r4rc32_slice32x8_core
//   is replaced with a real radix-4 Booth datapath: encoder, gen_r4_decodes
//   PP bit generator, sign-extension, 4:2 + 3:2 + 3:2 compressor stack,
//   and a final ripple CPA. Output is truncated from a 41-bit accumulator
//   to a 40-bit signed slice product.
//
// FTC primitives
//   The ftc_1off / ftc_2off / ftc_3off cells from the starter file are
//   retained at the bottom of this file (with a small fourtwocomp_base
//   they share). They are an architectural feature of the *unified-
//   datapath* multiplier (the original mult_top variant in this thread)
//   where lane boundaries cross shared compressor columns and need
//   per-mode gating; in the slice-based architecture here, the slice
//   localizes all mode reconfiguration to its operand muxes, so the
//   compressor columns inside the slice do not need FTC gating for
//   correctness. They remain available for column-level power gating
//   of the upper bits (which carry only sign extension in narrow modes)
//   if you decide to drop them in later.
///////////////////////////////////////////////////////////////////////////////

module r4rc32_style_reconf (
    input  logic [1:0]  mode,
    input  logic [31:0] i_a,
    input  logic [31:0] i_b,

    output logic [15:0] o_p8_0,
    output logic [15:0] o_p8_1,
    output logic [15:0] o_p8_2,
    output logic [15:0] o_p8_3,

    output logic [31:0] o_p16_0,
    output logic [31:0] o_p16_1,

    output logic [63:0] o_p32
);

    // Each slice produces a 40-bit signed product representing
    //   a_eff(slice) * b_eff(slice).
    logic signed [39:0] slice_p [0:3];

    r4rc32_slice32x8_core #(.LANE(0)) u_slice0 (
        .mode(mode), .i_a(i_a), .i_b(i_b), .o_p(slice_p[0])
    );
    r4rc32_slice32x8_core #(.LANE(1)) u_slice1 (
        .mode(mode), .i_a(i_a), .i_b(i_b), .o_p(slice_p[1])
    );
    r4rc32_slice32x8_core #(.LANE(2)) u_slice2 (
        .mode(mode), .i_a(i_a), .i_b(i_b), .o_p(slice_p[2])
    );
    r4rc32_slice32x8_core #(.LANE(3)) u_slice3 (
        .mode(mode), .i_a(i_a), .i_b(i_b), .o_p(slice_p[3])
    );

    // 64-bit sign-extended copies for the shift-and-add recombination.
    logic signed [63:0] sext0, sext1, sext2, sext3;
    assign sext0 = {{24{slice_p[0][39]}}, slice_p[0]};
    assign sext1 = {{24{slice_p[1][39]}}, slice_p[1]};
    assign sext2 = {{24{slice_p[2][39]}}, slice_p[2]};
    assign sext3 = {{24{slice_p[3][39]}}, slice_p[3]};

    // Low 16 bits of each slice product, hoisted out of the always_comb so
    // iverilog handles the constant part-select of an unpacked array element.
    logic [15:0] slice_low0, slice_low1, slice_low2, slice_low3;
    assign slice_low0 = slice_p[0][15:0];
    assign slice_low1 = slice_p[1][15:0];
    assign slice_low2 = slice_p[2][15:0];
    assign slice_low3 = slice_p[3][15:0];

    // Pre-computed shift-and-add results (hoisted out of always_comb to keep
    // it free of part-selects).
    logic signed [31:0] sum16_lo, sum16_hi;
    logic signed [63:0] sum32;
    assign sum16_lo = sext0[31:0] + (sext1[31:0] <<< 8);
    assign sum16_hi = sext2[31:0] + (sext3[31:0] <<< 8);
    assign sum32    = sext0 + (sext1 <<< 8) + (sext2 <<< 16) + (sext3 <<< 24);

    // ----------------------------------------------------------------------
    // Output routing.
    //   In low-power 4x8 mode each slice product is exposed on its own
    //   16-bit port (o_p8_*), so the recombination adders are bypassed
    //   entirely. This matches the dedicated-output policy described in
    //   the paper for the 4x8 path.
    // ----------------------------------------------------------------------
    always_comb begin
        o_p8_0  = '0;
        o_p8_1  = '0;
        o_p8_2  = '0;
        o_p8_3  = '0;
        o_p16_0 = '0;
        o_p16_1 = '0;
        o_p32   = '0;

        unique case (mode)
            2'b00: begin
                o_p8_0 = slice_low0;
                o_p8_1 = slice_low1;
                o_p8_2 = slice_low2;
                o_p8_3 = slice_low3;
            end
            2'b01: begin
                o_p16_0 = sum16_lo;
                o_p16_1 = sum16_hi;
            end
            2'b10: begin
                o_p32 = sum32;
            end
            default: ;
        endcase
    end
endmodule


///////////////////////////////////////////////////////////////////////////////
// r4rc32_slice32x8_core : signed 32x8 radix-4 Booth multiplier slice.
//
// Operand selection (Type-I / Type-II reconfiguration of the slice)
//   mode 00 (4x8 signed lanes):
//     a_eff = sign-extended A byte for this LANE
//     b_eff = sign-extended B byte (signed)        ... Type-II
//   mode 01 (2x16 signed):
//     a_eff = sign-ext A[15:0] for LANE 0/1, sign-ext A[31:16] for LANE 2/3
//     b_eff = unsigned for low byte (LANE 0,2)     ... Type-I
//             signed   for high byte (LANE 1,3)    ... Type-II
//   mode 10 (32x32 signed):
//     a_eff = full A
//     b_eff = unsigned for low bytes (LANE 0..2)   ... Type-I
//             signed   for high byte  (LANE 3)     ... Type-II
//
// Booth datapath
//   B is sign-extended to 9 bits, then padded to 10 bits to drive 5 Booth
//   groups. PP[i] is encoded from a_eff (32-bit signed) and is 33 bits
//   wide. Each PP is sign-extended into a 41-bit accumulator at offset
//   2*i. Compression: 4:2 over PP[0..3], then a 3:2 folding in PP[4],
//   then a 3:2 folding in the Booth correction row, then a ripple CPA.
//   Output is the low 40 bits of the 41-bit sum.
///////////////////////////////////////////////////////////////////////////////

module r4rc32_slice32x8_core #(
    parameter int LANE = 0
) (
    input  logic [1:0]   mode,
    input  logic [31:0]  i_a,
    input  logic [31:0]  i_b,
    output logic signed [39:0] o_p
);
    localparam int PW  = 41;       // 32 (A) + 9 (B sign-extended) bits
    localparam int NPP = 5;        // 5 Booth groups for 9-bit signed B

    // ----------------------------------------------------------------------
    // Operand selection.
    // Pre-extract LANE-dependent slices outside the always_comb. iverilog
    // does not honour parameter-indexed part-selects inside always blocks
    // ("constant selects in always_* processes are not currently supported")
    // so we put them in continuous-assign land where the elaboration-time
    // constants are handled correctly.
    // ----------------------------------------------------------------------
    logic [7:0] a_byte_lane, b_byte_lane;
    logic       a_byte_msb;
    logic [15:0] a_half_lane;
    logic        a_half_msb;

    assign a_byte_lane = i_a[8*LANE +: 8];
    assign b_byte_lane = i_b[8*LANE +: 8];
    assign a_byte_msb  = i_a[8*LANE+7];
    // 2x16 mode picks the lower or upper halfword based on which pair the
    // LANE belongs to.
    assign a_half_lane = (LANE < 2) ? i_a[15: 0] : i_a[31:16];
    assign a_half_msb  = (LANE < 2) ? i_a[15]    : i_a[31];

    logic signed [31:0] a_eff;
    logic               b_signed_byte;
    logic [9:0]         b_eff_pad;
    logic               b_byte_msb;

    assign b_byte_msb = b_byte_lane[7];

    always_comb begin
        a_eff         = '0;
        b_signed_byte = 1'b0;

        unique case (mode)
            2'b00: begin
                a_eff         = {{24{a_byte_msb}}, a_byte_lane};
                b_signed_byte = 1'b1;
            end
            2'b01: begin
                a_eff         = {{16{a_half_msb}}, a_half_lane};
                b_signed_byte = (LANE == 1) || (LANE == 3);
            end
            2'b10: begin
                a_eff         = i_a;
                b_signed_byte = (LANE == 3);
            end
            default: ;
        endcase
    end

    // B byte (8 bits) + 2 sign-extension bits. For "unsigned positional"
    // bytes the upper 2 bits are zero; for signed bytes they are b[7].
    // Done in a continuous assign so iverilog handles the constant
    // bit-select b_byte_lane[7] correctly.
    assign b_eff_pad = b_signed_byte ? {b_byte_msb, b_byte_msb, b_byte_lane}
                                      : {2'b00,                  b_byte_lane};

    // ----------------------------------------------------------------------
    // Booth encoding. Group 0 uses the implicit b[-1] = 0.
    // ----------------------------------------------------------------------
    logic [NPP-1:0] neg, two, zero, cor;

    assign neg[0]  =  b_eff_pad[1];
    assign two[0]  =  b_eff_pad[1] & ~b_eff_pad[0];
    assign zero[0] = ~b_eff_pad[1] & ~b_eff_pad[0];

    genvar gi, gj;
    generate
        for (gi = 1; gi < NPP; gi = gi + 1) begin : g_enc
            assign neg[gi]  =  b_eff_pad[2*gi+1];
            assign two[gi]  = (~b_eff_pad[2*gi+1] &  b_eff_pad[2*gi] &  b_eff_pad[2*gi-1])
                            | ( b_eff_pad[2*gi+1] & ~b_eff_pad[2*gi] & ~b_eff_pad[2*gi-1]);
            assign zero[gi] = ( b_eff_pad[2*gi+1] &  b_eff_pad[2*gi] &  b_eff_pad[2*gi-1])
                            | (~b_eff_pad[2*gi+1] & ~b_eff_pad[2*gi] & ~b_eff_pad[2*gi-1]);
        end
        for (gi = 0; gi < NPP; gi = gi + 1) begin : g_cor
            assign cor[gi] = neg[gi] & ~zero[gi];
        end
    endgenerate

    // ----------------------------------------------------------------------
    // Partial product bit generation (multiplicand = a_eff, 32-bit signed).
    // Each PP is 33 bits: 32 bits of (+/- a_eff or +/- 2*a_eff) plus a
    // sign-extension bit at position 32.
    // ----------------------------------------------------------------------
    function automatic logic gen_r4_decodes (
        input logic neg_i, input logic two_i, input logic zero_i,
        input logic xj,    input logic xj_1
    );
        gen_r4_decodes = ~zero_i & (
            ( neg_i & ((~xj & ~two_i) | (~xj_1 & two_i)))
          | (~neg_i & (( xj & ~two_i) | ( xj_1 & two_i)))
        );
    endfunction

    logic [32:0] pp [0:NPP-1];

    generate
        for (gi = 0; gi < NPP; gi = gi + 1) begin : g_pp_row
            assign pp[gi][0]  = gen_r4_decodes(neg[gi], two[gi], zero[gi],
                                                a_eff[0], 1'b0);
            for (gj = 1; gj < 32; gj = gj + 1) begin : g_pp_col
                assign pp[gi][gj] = gen_r4_decodes(neg[gi], two[gi], zero[gi],
                                                    a_eff[gj], a_eff[gj-1]);
            end
            assign pp[gi][32] = gen_r4_decodes(neg[gi], two[gi], zero[gi],
                                                a_eff[31], a_eff[31]);
        end
    endgenerate

    // ----------------------------------------------------------------------
    // Sign-extend each PP into PW-bit lane at offset 2*gi.
    //   gi=0       : 33-bit PP at bits [32:0], sign-ext above to fill PW
    //   gi=1..NPP-2: 2*gi zeros below, 33-bit PP, sign-ext above
    //   gi=NPP-1   : 2*gi zeros below, 33-bit PP fills exactly to top
    // Packed 2D for clean port-style passing into the compressor row.
    // ----------------------------------------------------------------------
    logic [NPP-1:0][PW-1:0] pp_ext;

    generate
        for (gi = 0; gi < NPP; gi = gi + 1) begin : g_ext
            if (gi == 0) begin : g_lsb
                assign pp_ext[gi] = { {(PW-33){pp[gi][32]}}, pp[gi] };
            end else if (gi == NPP-1) begin : g_msb
                assign pp_ext[gi] = { pp[gi], {(2*gi){1'b0}} };
            end else begin : g_mid
                assign pp_ext[gi] =
                    { {(PW-33-2*gi){pp[gi][32]}}, pp[gi], {(2*gi){1'b0}} };
            end
        end
    endgenerate

    // ----------------------------------------------------------------------
    // Booth correction row: cor[i] at bit 2*i, zero elsewhere.
    // ----------------------------------------------------------------------
    logic [PW-1:0] cor_row;
    always_comb begin
        cor_row = '0;
        for (int k = 0; k < NPP; k++) cor_row[2*k] = cor[k];
    end

    // ----------------------------------------------------------------------
    // Compressor tree
    //   L1 (4:2) over PP[0..3]            -> (sA, cA)
    //   L2 (3:2) of (sA, cA, PP[4])       -> (sB, cB)
    //   L3 (3:2) of (sB, cB, cor_row)     -> (sC, cC)
    //   CPA: ripple add sC + cC           -> 41-bit sum
    // ----------------------------------------------------------------------
    logic [PW-1:0] sA, cA, sB, cB, sC, cC;

    csa42_row #(.PW(PW)) u_L1 (
        .i_row0(pp_ext[0]), .i_row1(pp_ext[1]),
        .i_row2(pp_ext[2]), .i_row3(pp_ext[3]),
        .o_s(sA), .o_c_shifted(cA)
    );
    csa32_row #(.PW(PW)) u_L2 (
        .i_a(sA), .i_b(cA), .i_c(pp_ext[4]),
        .o_s(sB), .o_c_shifted(cB)
    );
    csa32_row #(.PW(PW)) u_L3 (
        .i_a(sB), .i_b(cB), .i_c(cor_row),
        .o_s(sC), .o_c_shifted(cC)
    );

    logic [PW-1:0] full_sum;
    cpa_row #(.PW(PW)) u_cpa (.i_a(sC), .i_b(cC), .o_sum(full_sum));

    // The true product fits in 40 bits signed for any A in 32-bit signed
    // range and any 9-bit signed b_eff used here, so dropping bit 40
    // (which is sign-extension of bit 39) is lossless.
    assign o_p = full_sum[39:0];
endmodule


// ===========================================================================
// Compressor row helpers (same structural pattern as in the unified-datapath
// version of this design).
// ===========================================================================

module csa42_row #(parameter int PW = 16) (
    input  logic [PW-1:0] i_row0, i_row1, i_row2, i_row3,
    output logic [PW-1:0] o_s, o_c_shifted
);
    logic [PW:0]   h_carry;
    logic [PW-1:0] v_carry;

    assign h_carry[0] = 1'b0;

    genvar gc;
    generate
        for (gc = 0; gc < PW; gc = gc + 1) begin : g_bit
            if (gc == 0) begin : g_b0
                simplefourtwocomp u_cmp (
                    .i_a   (i_row0[gc]), .i_b(i_row1[gc]),
                    .i_c   (i_row2[gc]), .i_d(i_row3[gc]),
                    .o_sum (o_s[gc]),   .o_carry(v_carry[gc]),
                    .o_cout(h_carry[gc+1])
                );
            end else begin : g_bn
                fourtwocomp u_cmp (
                    .i_a   (i_row0[gc]), .i_b(i_row1[gc]),
                    .i_c   (i_row2[gc]), .i_d(i_row3[gc]),
                    .i_cin (h_carry[gc]),
                    .o_sum (o_s[gc]),   .o_carry(v_carry[gc]),
                    .o_cout(h_carry[gc+1])
                );
            end
        end
    endgenerate

    assign o_c_shifted[0] = 1'b0;
    generate
        for (gc = 1; gc < PW; gc = gc + 1) begin : g_sh
            assign o_c_shifted[gc] = v_carry[gc-1];
        end
    endgenerate
endmodule


module csa32_row #(parameter int PW = 16) (
    input  logic [PW-1:0] i_a, i_b, i_c,
    output logic [PW-1:0] o_s, o_c_shifted
);
    logic [PW-1:0] v_carry;

    genvar gc;
    generate
        for (gc = 0; gc < PW; gc = gc + 1) begin : g_bit
            full_adder u_fa (
                .i_a(i_a[gc]), .i_b(i_b[gc]), .i_c(i_c[gc]),
                .o_sum(o_s[gc]), .o_carry(v_carry[gc])
            );
        end
    endgenerate

    assign o_c_shifted[0] = 1'b0;
    generate
        for (gc = 1; gc < PW; gc = gc + 1) begin : g_sh
            assign o_c_shifted[gc] = v_carry[gc-1];
        end
    endgenerate
endmodule


module cpa_row #(parameter int PW = 16) (
    input  logic [PW-1:0] i_a, i_b,
    output logic [PW-1:0] o_sum
);
    logic [PW-1:0] carry;

    half_adder u_ha_0 (
        .i_a(i_a[0]), .i_b(i_b[0]),
        .o_sum(o_sum[0]), .o_carry(carry[0])
    );

    genvar gc;
    generate
        for (gc = 1; gc < PW; gc = gc + 1) begin : g_fa
            full_adder u_fa (
                .i_a(i_a[gc]), .i_b(i_b[gc]), .i_c(carry[gc-1]),
                .o_sum(o_sum[gc]), .o_carry(carry[gc])
            );
        end
    endgenerate
endmodule


// ===========================================================================
// Primitive cells.
// ===========================================================================

module full_adder (
    input  logic i_a, input logic i_b, input logic i_c,
    output logic o_sum, output logic o_carry
);
    always_comb begin
        o_sum   = i_a ^ i_b ^ i_c;
        o_carry = (i_a & i_b) | (i_a & i_c) | (i_b & i_c);
    end
endmodule

module half_adder (
    input  logic i_a, input logic i_b,
    output logic o_sum, output logic o_carry
);
    always_comb begin
        o_sum   = i_a ^ i_b;
        o_carry = i_a & i_b;
    end
endmodule

module fourtwocomp (
    input  logic i_a, i_b, i_c, i_d, i_cin,
    output logic o_sum, o_carry, o_cout
);
    logic line1, line2, line3;
    logic inv_line1, inv_line2, inv_line3;

    assign line1     = i_a ^ i_b;
    assign line2     = i_c ^ i_d;
    assign inv_line1 = ~line1;
    assign inv_line2 = ~line2;
    assign line3     = inv_line2 ? line1 : inv_line1;
    assign inv_line3 = ~line3;

    assign o_sum   = i_cin ? inv_line3 : line3;
    assign o_carry = line3 ? i_cin : i_d;
    assign o_cout  = line1 ? i_c : i_a;
endmodule

module simplefourtwocomp (
    input  logic i_a, i_b, i_c, i_d,
    output logic o_sum, o_carry, o_cout
);
    logic line1, line2, line3;
    logic inv_line1, inv_line2;

    assign line1     = i_a ^ i_b;
    assign line2     = i_c ^ i_d;
    assign inv_line1 = ~line1;
    assign inv_line2 = ~line2;
    assign line3     = inv_line2 ? line1 : inv_line1;

    assign o_sum   = line3;
    assign o_carry = line3 ? 1'b0 : i_d;
    assign o_cout  = line1 ? i_c : i_a;
endmodule


// ===========================================================================
// FTC compressor primitives (kept from the starter file).
// Drop-in replacements for fourtwocomp with a mode_default control:
//   mode_default = 1 : behaves as a normal 4:2 compressor
//   mode_default = 0 : selected inputs are forced to zero (low-power /
//                       reconfigured-mode behaviour at lane boundaries
//                       in the unified-datapath multiplier).
// ===========================================================================

module fourtwocomp_base (
    input  logic i_a, i_b, i_c, i_d, i_cin,
    output logic o_sum, o_carry, o_cout
);
    logic line1, line2, line3;
    logic inv_line1, inv_line2, inv_line3;
    assign line1     = i_a ^ i_b;
    assign line2     = i_c ^ i_d;
    assign inv_line1 = ~line1;
    assign inv_line2 = ~line2;
    assign line3     = inv_line2 ? line1 : inv_line1;
    assign inv_line3 = ~line3;
    assign o_sum   = i_cin ? inv_line3 : line3;
    assign o_carry = line3 ? i_cin : i_d;
    assign o_cout  = line1 ? i_c : i_a;
endmodule

module ftc_1off (
    input  logic mode_default,
    input  logic i_a, i_b, i_c, i_d, i_cin,
    output logic o_sum, o_carry, o_cout
);
    logic cin_eff;
    assign cin_eff = mode_default ? i_cin : 1'b0;
    fourtwocomp_base u_cmp (
        .i_a(i_a), .i_b(i_b), .i_c(i_c), .i_d(i_d), .i_cin(cin_eff),
        .o_sum(o_sum), .o_carry(o_carry), .o_cout(o_cout)
    );
endmodule

module ftc_2off (
    input  logic mode_default,
    input  logic i_a, i_b, i_c, i_d, i_cin,
    output logic o_sum, o_carry, o_cout
);
    logic c_eff, d_eff;
    assign c_eff = mode_default ? i_c : 1'b0;
    assign d_eff = mode_default ? i_d : 1'b0;
    fourtwocomp_base u_cmp (
        .i_a(i_a), .i_b(i_b), .i_c(c_eff), .i_d(d_eff), .i_cin(i_cin),
        .o_sum(o_sum), .o_carry(o_carry), .o_cout(o_cout)
    );
endmodule

module ftc_3off (
    input  logic mode_default,
    input  logic i_a, i_b, i_c, i_d, i_cin,
    output logic o_sum, o_carry, o_cout
);
    logic c_eff, d_eff, cin_eff;
    assign c_eff   = mode_default ? i_c   : 1'b0;
    assign d_eff   = mode_default ? i_d   : 1'b0;
    assign cin_eff = mode_default ? i_cin : 1'b0;
    fourtwocomp_base u_cmp (
        .i_a(i_a), .i_b(i_b), .i_c(c_eff), .i_d(d_eff), .i_cin(cin_eff),
        .o_sum(o_sum), .o_carry(o_carry), .o_cout(o_cout)
    );
endmodule
