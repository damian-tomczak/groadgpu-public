`timescale 1ns / 1ps

module mygpu_dsp_mul_pipeline #(
    parameter integer A_WIDTH = 32,
    parameter integer B_WIDTH = 32,
    parameter integer SIGNED_MULTIPLY = 1,
    parameter POST_PRODUCT_SHREG_EXTRACT = "yes"
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire [A_WIDTH-1:0] in_a,
    input wire [B_WIDTH-1:0] in_b,
    output reg out_valid,
    output wire [A_WIDTH+B_WIDTH-1:0] out_product
);

    localparam integer OUT_WIDTH = A_WIDTH + B_WIDTH;
    localparam integer A_HIGH_WIDTH = A_WIDTH > 16 ? A_WIDTH - 16 : 1;
    localparam integer B_HIGH_WIDTH = B_WIDTH > 16 ? B_WIDTH - 16 : 1;

    wire a_is_negative =
        SIGNED_MULTIPLY != 0 && in_a[A_WIDTH-1];
    wire b_is_negative =
        SIGNED_MULTIPLY != 0 && in_b[B_WIDTH-1];
    wire [A_WIDTH-1:0] a_magnitude =
        a_is_negative ? (~in_a + {{(A_WIDTH-1){1'b0}}, 1'b1}) : in_a;
    wire [B_WIDTH-1:0] b_magnitude =
        b_is_negative ? (~in_b + {{(B_WIDTH-1){1'b0}}, 1'b1}) : in_b;

    reg [A_WIDTH-1:0] a_magnitude_reg;
    reg [B_WIDTH-1:0] b_magnitude_reg;
    reg magnitude_valid;
    reg negative_reg;
    reg negative_delay1;
    reg negative_delay2;
    reg negative_delay3;

    wire partial_valid;
    wire [OUT_WIDTH-1:0] partial_sum_low;
    wire [OUT_WIDTH-1:0] partial_sum_high;

    // Small unsigned products otherwise collapse these stages into a DSP->SRL
    // path. Callers can retain FFs for hold repair without changing latency.
    (* shreg_extract = POST_PRODUCT_SHREG_EXTRACT *) reg [OUT_WIDTH-1:0] sum_low_reg;
    (* shreg_extract = POST_PRODUCT_SHREG_EXTRACT *) reg [OUT_WIDTH-1:0] sum_high_reg;
    reg sum_valid;
    reg sum_negative;
    (* shreg_extract = POST_PRODUCT_SHREG_EXTRACT *) reg [OUT_WIDTH-1:0] magnitude_product_reg;
    reg product_valid;
    reg product_negative;
    (* shreg_extract = POST_PRODUCT_SHREG_EXTRACT *) reg [OUT_WIDTH-1:0] product_reg;

    always @(posedge clk) begin
        if (!resetn) begin
            magnitude_valid <= 1'b0;
            sum_valid <= 1'b0;
            product_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            magnitude_valid <= in_valid;
            sum_valid <= partial_valid;
            product_valid <= sum_valid;
            out_valid <= product_valid;
        end
    end

    // Pipeline payload is meaningful only when its matching valid bit is set.
    // Keeping it reset-independent removes reset from the DSP data-register
    // clock enables and lets placement replicate only the narrow valid path.
    always @(posedge clk) begin
        a_magnitude_reg <= a_magnitude;
        b_magnitude_reg <= b_magnitude;
        negative_reg <= a_is_negative ^ b_is_negative;

        negative_delay1 <= negative_reg;
        negative_delay2 <= negative_delay1;
        negative_delay3 <= negative_delay2;

        sum_low_reg <= partial_sum_low;
        sum_high_reg <= partial_sum_high;
        sum_negative <= negative_delay3;

        magnitude_product_reg <= sum_low_reg + sum_high_reg;
        product_negative <= sum_negative;

        product_reg <= product_negative ?
            (~magnitude_product_reg +
                {{(OUT_WIDTH-1){1'b0}}, 1'b1}) :
            magnitude_product_reg;
    end

    generate
        if (A_WIDTH <= 16 && B_WIDTH <= 16) begin : gen_one_chunk
            wire chunk_valid;
            wire [OUT_WIDTH-1:0] chunk_product;

            mygpu_dsp_mul_chunk #(
                .A_WIDTH(A_WIDTH),
                .B_WIDTH(B_WIDTH)
            ) chunk (
                .clk(clk),
                .resetn(resetn),
                .in_valid(magnitude_valid),
                .in_a(a_magnitude_reg),
                .in_b(b_magnitude_reg),
                .out_valid(chunk_valid),
                .out_product(chunk_product)
            );

            assign partial_valid = chunk_valid;
            assign partial_sum_low = chunk_product;
            assign partial_sum_high = {OUT_WIDTH{1'b0}};
        end else if (A_WIDTH > 16 && B_WIDTH <= 16) begin : gen_a_two_chunks
            localparam integer LOW_WIDTH = 16 + B_WIDTH;
            localparam integer HIGH_WIDTH = A_HIGH_WIDTH + B_WIDTH;
            wire low_valid;
            wire high_valid;
            wire [LOW_WIDTH-1:0] low_product;
            wire [HIGH_WIDTH-1:0] high_product;

            mygpu_dsp_mul_chunk #(
                .A_WIDTH(16),
                .B_WIDTH(B_WIDTH)
            ) low_chunk (
                .clk(clk),
                .resetn(resetn),
                .in_valid(magnitude_valid),
                .in_a(a_magnitude_reg[15:0]),
                .in_b(b_magnitude_reg),
                .out_valid(low_valid),
                .out_product(low_product)
            );

            mygpu_dsp_mul_chunk #(
                .A_WIDTH(A_HIGH_WIDTH),
                .B_WIDTH(B_WIDTH)
            ) high_chunk (
                .clk(clk),
                .resetn(resetn),
                .in_valid(magnitude_valid),
                .in_a(a_magnitude_reg[A_WIDTH-1:16]),
                .in_b(b_magnitude_reg),
                .out_valid(high_valid),
                .out_product(high_product)
            );

            assign partial_valid = low_valid && high_valid;
            assign partial_sum_low =
                {{(OUT_WIDTH-LOW_WIDTH){1'b0}}, low_product};
            assign partial_sum_high =
                {{(OUT_WIDTH-HIGH_WIDTH-16){1'b0}}, high_product, 16'd0};
        end else if (A_WIDTH <= 16 && B_WIDTH > 16) begin : gen_b_two_chunks
            localparam integer LOW_WIDTH = A_WIDTH + 16;
            localparam integer HIGH_WIDTH = A_WIDTH + B_HIGH_WIDTH;
            wire low_valid;
            wire high_valid;
            wire [LOW_WIDTH-1:0] low_product;
            wire [HIGH_WIDTH-1:0] high_product;

            mygpu_dsp_mul_chunk #(
                .A_WIDTH(A_WIDTH),
                .B_WIDTH(16)
            ) low_chunk (
                .clk(clk),
                .resetn(resetn),
                .in_valid(magnitude_valid),
                .in_a(a_magnitude_reg),
                .in_b(b_magnitude_reg[15:0]),
                .out_valid(low_valid),
                .out_product(low_product)
            );

            mygpu_dsp_mul_chunk #(
                .A_WIDTH(A_WIDTH),
                .B_WIDTH(B_HIGH_WIDTH)
            ) high_chunk (
                .clk(clk),
                .resetn(resetn),
                .in_valid(magnitude_valid),
                .in_a(a_magnitude_reg),
                .in_b(b_magnitude_reg[B_WIDTH-1:16]),
                .out_valid(high_valid),
                .out_product(high_product)
            );

            assign partial_valid = low_valid && high_valid;
            assign partial_sum_low =
                {{(OUT_WIDTH-LOW_WIDTH){1'b0}}, low_product};
            assign partial_sum_high =
                {{(OUT_WIDTH-HIGH_WIDTH-16){1'b0}}, high_product, 16'd0};
        end else begin : gen_four_chunks
            localparam integer P00_WIDTH = 32;
            localparam integer P01_WIDTH = 16 + B_HIGH_WIDTH;
            localparam integer P10_WIDTH = A_HIGH_WIDTH + 16;
            localparam integer P11_WIDTH = A_HIGH_WIDTH + B_HIGH_WIDTH;
            wire p00_valid;
            wire p01_valid;
            wire p10_valid;
            wire p11_valid;
            wire [P00_WIDTH-1:0] p00;
            wire [P01_WIDTH-1:0] p01;
            wire [P10_WIDTH-1:0] p10;
            wire [P11_WIDTH-1:0] p11;

            mygpu_dsp_mul_chunk #(
                .A_WIDTH(16),
                .B_WIDTH(16)
            ) chunk00 (
                .clk(clk),
                .resetn(resetn),
                .in_valid(magnitude_valid),
                .in_a(a_magnitude_reg[15:0]),
                .in_b(b_magnitude_reg[15:0]),
                .out_valid(p00_valid),
                .out_product(p00)
            );

            mygpu_dsp_mul_chunk #(
                .A_WIDTH(16),
                .B_WIDTH(B_HIGH_WIDTH)
            ) chunk01 (
                .clk(clk),
                .resetn(resetn),
                .in_valid(magnitude_valid),
                .in_a(a_magnitude_reg[15:0]),
                .in_b(b_magnitude_reg[B_WIDTH-1:16]),
                .out_valid(p01_valid),
                .out_product(p01)
            );

            mygpu_dsp_mul_chunk #(
                .A_WIDTH(A_HIGH_WIDTH),
                .B_WIDTH(16)
            ) chunk10 (
                .clk(clk),
                .resetn(resetn),
                .in_valid(magnitude_valid),
                .in_a(a_magnitude_reg[A_WIDTH-1:16]),
                .in_b(b_magnitude_reg[15:0]),
                .out_valid(p10_valid),
                .out_product(p10)
            );

            mygpu_dsp_mul_chunk #(
                .A_WIDTH(A_HIGH_WIDTH),
                .B_WIDTH(B_HIGH_WIDTH)
            ) chunk11 (
                .clk(clk),
                .resetn(resetn),
                .in_valid(magnitude_valid),
                .in_a(a_magnitude_reg[A_WIDTH-1:16]),
                .in_b(b_magnitude_reg[B_WIDTH-1:16]),
                .out_valid(p11_valid),
                .out_product(p11)
            );

            assign partial_valid =
                p00_valid && p01_valid && p10_valid && p11_valid;
            assign partial_sum_low =
                {{(OUT_WIDTH-P00_WIDTH){1'b0}}, p00} +
                {{(OUT_WIDTH-P01_WIDTH-16){1'b0}}, p01, 16'd0};
            assign partial_sum_high =
                {{(OUT_WIDTH-P10_WIDTH-16){1'b0}}, p10, 16'd0} +
                {{(OUT_WIDTH-P11_WIDTH-32){1'b0}}, p11, 32'd0};
        end
    endgenerate

    assign out_product = product_reg;

endmodule

module mygpu_dsp_mul_chunk #(
    parameter integer A_WIDTH = 16,
    parameter integer B_WIDTH = 16
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire [A_WIDTH-1:0] in_a,
    input wire [B_WIDTH-1:0] in_b,
    output reg out_valid,
    output wire [A_WIDTH+B_WIDTH-1:0] out_product
);

    reg valid_areg;
    reg valid_mreg;
    always @(posedge clk) begin
        if (!resetn) begin
            valid_areg <= 1'b0;
            valid_mreg <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            valid_areg <= in_valid;
            valid_mreg <= valid_areg;
            out_valid <= valid_mreg;
        end
    end

`ifdef SYNTHESIS
    // Inference placed the multiplier in DSP48E2, but left A/B registers in
    // fabric (DPIP-2). Instantiate the primitive so AREG/BREG, MREG and PREG
    // are architectural pipeline boundaries inside the DSP column. Inputs are
    // unsigned magnitudes and therefore zero-extended into the signed 27x18
    // multiplier ports.
    wire [29:0] dsp_a = {{(30-A_WIDTH){1'b0}}, in_a};
    wire [17:0] dsp_b = {{(18-B_WIDTH){1'b0}}, in_b};
    wire [47:0] dsp_p;

    DSP48E2 #(
        .ACASCREG(1),
        .ADREG(1),
        .ALUMODEREG(0),
        .AREG(1),
        .BCASCREG(1),
        .BREG(1),
        .CARRYINREG(0),
        .CARRYINSELREG(0),
        .CREG(0),
        .DREG(1),
        .INMODEREG(0),
        .MREG(1),
        .OPMODEREG(0),
        .PREG(1),
        .USE_MULT("MULTIPLY"),
        .USE_SIMD("ONE48")
    ) dsp_multiply (
        .ACOUT(),
        .BCOUT(),
        .CARRYCASCOUT(),
        .CARRYOUT(),
        .MULTSIGNOUT(),
        .OVERFLOW(),
        .P(dsp_p),
        .PATTERNBDETECT(),
        .PATTERNDETECT(),
        .PCOUT(),
        .UNDERFLOW(),
        .XOROUT(),
        .A(dsp_a),
        .ACIN(30'd0),
        .ALUMODE(4'b0000),
        .B(dsp_b),
        .BCIN(18'd0),
        .C(48'd0),
        .CARRYCASCIN(1'b0),
        .CARRYIN(1'b0),
        .CARRYINSEL(3'b000),
        .CEA1(1'b1),
        .CEA2(1'b1),
        .CEAD(1'b0),
        .CEALUMODE(1'b0),
        .CEB1(1'b1),
        .CEB2(1'b1),
        .CEC(1'b0),
        .CECARRYIN(1'b0),
        .CECTRL(1'b0),
        .CED(1'b0),
        .CEINMODE(1'b0),
        .CEM(1'b1),
        .CEP(1'b1),
        .CLK(clk),
        .D(27'd0),
        .INMODE(5'b00000),
        .MULTSIGNIN(1'b0),
        .OPMODE(9'b000000101),
        .PCIN(48'd0),
        .RSTA(1'b0),
        .RSTALLCARRYIN(1'b0),
        .RSTALUMODE(1'b0),
        .RSTB(1'b0),
        .RSTC(1'b0),
        .RSTCTRL(1'b0),
        .RSTD(1'b0),
        .RSTINMODE(1'b0),
        .RSTM(1'b0),
        .RSTP(1'b0)
    );

    assign out_product = dsp_p[A_WIDTH+B_WIDTH-1:0];
`else
    reg [A_WIDTH-1:0] a_areg;
    reg [B_WIDTH-1:0] b_areg;
    reg [A_WIDTH+B_WIDTH-1:0] product_mreg;
    reg [A_WIDTH+B_WIDTH-1:0] product_preg;

    always @(posedge clk) begin
        a_areg <= in_a;
        b_areg <= in_b;
        product_mreg <= a_areg * b_areg;
        product_preg <= product_mreg;
    end

    assign out_product = product_preg;
`endif

endmodule
