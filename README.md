# Reconfigurable Radix-4 Booth Multiplier (4×8 / 2×16 / 1×32, signed)

A runtime-reconfigurable integer multiplier in SystemVerilog. From one shared hardware array, it computes:

| `mode` | Operation | Outputs |
|---|---|---|
| `2'b00` | four independent signed 8×8 products | `o_p8_0` … `o_p8_3` (16-bit each) |
| `2'b01` | two independent signed 16×16 products | `o_p16_0`, `o_p16_1` (32-bit each) |
| `2'b10` | one signed 32×32 product | `o_p32` (64-bit) |

This is the integer multiplier core I built for my M.Sc. research on multi-precision arithmetic, where the same array serves 8-, 16- and 32-bit formats.

## Architecture
- **Four shared 32×8 radix-4 Booth slices.** Each slice owns one byte of operand B. The mode reconfigures the slice's A operand: a sign-extended byte, a sign-extended halfword, or the full 32-bit word.
- **Signed/unsigned byte handling (Type-I / Type-II).** In wider modes, the lower bytes of B are treated as *unsigned positional* digits and only the top byte as *signed*. That is what lets four 8-bit slices combine into a correct 16- or 32-bit signed product.
- **Inside each slice:**
  - radix-4 Booth encoding (5 groups for a 9-bit B);
  - partial-product generation with sign extension;
  - a Booth correction row;
  - a **4:2 compressor** level followed by two **3:2** levels;
  - a final ripple-carry adder.
- **Recombination:** in 16- and 32-bit modes, slice products are shifted and added (`<<< 8`, `16`, `24`). In 8-bit mode each slice drives its own output port directly.

```
           i_a, i_b, mode
                 │
   ┌────────┬────┴───┬────────┐
 slice0   slice1   slice2   slice3    (32×8 Booth: encode → PPs → 4:2 → 3:2 → 3:2 → CPA)
   └────────┴───┬────┴────────┘
        mode-dependent routing:
   8-bit: direct │ 16-bit: pairwise shift-add │ 32-bit: 4-way shift-add
```

## Verification
| Testbench | What it does | Result |
|---|---|---|
| `r4tb.sv` | directed corner cases in all modes: ±1, min/max values (`0x80…`, `0x7f…`), all-ones, mixed signs | **0 errors** |
| `r4rand.sv` | 500 random operand pairs, each checked in all three modes against SystemVerilog's `*` | **0 errors** |

Run with Icarus Verilog:
```bash
iverilog -g2012 -o tb  r4rc32_style_booth.sv r4tb.sv   && vvp tb
iverilog -g2012 -o tbr r4rc32_style_booth.sv r4rand.sv && vvp tbr
```

## What went wrong and how I fixed it
- **Icarus Verilog limitations.** It doesn't support constant part-selects that depend on parameters inside `always_comb` (for example `i_a[8*LANE +: 8]`). I moved those selects into continuous assignments, which is why several operand-selection signals are "hoisted" out of the combinational blocks.
- **Getting signedness right across lanes** was the hardest part. A byte must be signed only when it is the top byte of the current operand width. A wrong choice gives products that are correct in 8-bit mode but wrong in 16- or 32-bit mode, which is why every random vector is checked in all three modes.
- **Product width.** The slice accumulator is 41 bits. I verified that dropping the top bit to a 40-bit product is lossless for the operand ranges used.

## What I would change
- **Exhaustive and formal checking.** 8×8 mode can be tested exhaustively (65,536 pairs per lane), and the whole design can be formally checked for equivalence against `*` with Yosys. That is stronger than 500 random vectors.
- **Power.** The 16- and 32-bit recombination adders are computed in every mode, and only the output is muxed. Operand isolation would keep them from toggling in 8-bit mode.
- **Unused cells.** The FTC compressor primitives at the bottom of the file are not instantiated in this slice-based version. I would move them to a separate file or remove them.
- **Faster final adder.** Replace the ripple-carry adder with a parallel-prefix adder for timing.

## How I used AI
I used an AI assistant to help convert a behavioural slice (`$signed(a) * $signed(b)`) into the structural Booth datapath and to work around simulator limitations. I wrote and checked the testbenches against SystemVerilog's own multiplication, checked the signedness rules for every mode myself, and kept only what passed.
