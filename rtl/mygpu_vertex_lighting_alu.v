`timescale 1ns / 1ps

// Shared signed Q16.16 arithmetic for the lighting sequencer. Vector dot
// products retain the 65-bit unscaled sum until all three terms are present.
// Length keeps a Q32.32 result for normalization of small normals and for
// direction vectors whose length exceeds the signed Q16.16 output range.
module mygpu_vertex_lighting_alu (
    input wire clk, input wire resetn, input wire start,
    input wire [3:0] operation,
    input wire signed [31:0] a, input wire signed [31:0] b,
    output reg done, output wire signed [31:0] result
);
    localparam [3:0] ADD=0, SUB=1, MUL=2, DIV=3, POW=4,
                     DOT_FIRST=5, DOT_ADD=6, DOT_LAST=7, LENGTH=8, DIV_LENGTH=9;
    localparam signed [31:0] ONE=32'sd65536;
    localparam [4:0] IDLE=0, PRODUCT=1, ACCUMULATE=2, SCALE=3,
        DIVIDE=4, DIV_ROUND=5, DIV_SIGN=6, ROOT=7, ROOT_FINISH=8,
        POWER_FRACTION=9, POWER_INTEGER=10, POWER_SQUARE=11, ROOT_ROUND=12,
        SATURATE=13;
    localparam [2:0] PRODUCT_SCALAR=0, PRODUCT_FIRST=1, PRODUCT_ADD=2,
        PRODUCT_POW_ACC_FRAC=3, PRODUCT_POW_ACC_INT=4, PRODUCT_POW_SQUARE=5;
    reg [4:0] state;
    reg [2:0] product_use;
    reg mul_start;
    reg [31:0] mul_a, mul_b;
    wire mul_valid;
    wire [63:0] mul_result;
    mygpu_dsp_mul_pipeline multiply (
        .clk(clk), .resetn(resetn), .in_valid(mul_start), .in_a(mul_a), .in_b(mul_b),
        .out_valid(mul_valid), .out_product(mul_result)
    );
    reg signed [64:0] accumulator, product_reg;
    reg signed [49:0] rounded_product;
    reg [6:0] steps;
    reg [63:0] quotient;
    reg [48:0] remainder;
    reg [47:0] divisor;
    reg negative;
    wire [48:0] div_trial = {remainder[47:0],quotient[63]};
    wire div_take = div_trial >= {1'b0,divisor};

    reg [95:0] radicand;
    reg [49:0] root_rem;
    reg [47:0] root_value, precise_length;
    reg root_for_power;
    wire [49:0] root_trial = {root_rem[47:0],radicand[95:94]};
    wire [49:0] root_digit = {root_value,2'b01};
    wire root_take = root_trial >= root_digit;

    reg [15:0] fraction_bits;
    reg [7:0] integer_bits;
    reg signed [31:0] power_value, integer_factor, fraction_factor;

    // ADD/SUB retire their full signed sum at the same edge as done. Decode
    // the saturation rails from the registered sign bits so the carry chain
    // does not also drive the clamp and the shared result mux on this edge.
    reg signed [32:0] addsub_result;
    reg signed [31:0] other_result;
    reg result_is_addsub;
    wire [32:0] addend_b = {b[31], b} ^ {33{operation[0]}};

    function [31:0] magnitude;
        input signed [31:0] value;
        begin magnitude = value[31] ? (~value + 1'b1) : value; end
    endfunction
    function signed [31:0] sat_add;
        input signed [32:0] value;
        begin
            case (value[32:31])
                2'b01: sat_add=32'sh7fffffff;
                2'b10: sat_add=32'sh80000000;
                default: sat_add=value[31:0];
            endcase
        end
    endfunction
    assign result = result_is_addsub ? sat_add(addsub_result) : other_result;

    function signed [31:0] saturate_product;
        input signed [49:0] rounded;
        begin
            if (rounded > 50'sh07fffffff) saturate_product = 32'sh7fffffff;
            else if (rounded < -50'sh080000000) saturate_product = 32'sh80000000;
            else saturate_product = rounded[31:0];
        end
    endfunction
    wire signed [31:0] saturated_product = saturate_product(rounded_product);
    task product;
        input signed [31:0] x, y;
        input [2:0] use_result;
        begin
            mul_a <= x; mul_b <= y; mul_start <= 1;
            product_use <= use_result;
            state <= PRODUCT;
        end
    endtask
    task finish;
        input signed [31:0] value;
        begin other_result <= value; result_is_addsub <= 0; done <= 1; state <= IDLE; end
    endtask
    task square_root;
        input [95:0] value;
        input for_power;
        begin
            radicand <= value;
            root_rem <= 0;
            root_value <= 0;
            root_for_power <= for_power;
            steps <= for_power ? 7'd32 : 7'd48;
            state <= ROOT;
        end
    endtask

    always @(posedge clk) begin
        if (!resetn) begin
            state <= IDLE; done <= 0; mul_start <= 0;
        end else begin
            done <= 0;
            mul_start <= 0;
            case (state)
            IDLE: if (start) begin
                case (operation)
                ADD, SUB: begin
                    // SUB = A + ~B + 1. The extra sign bit preserves overflow.
                    addsub_result <= {a[31], a} + addend_b + {32'd0, operation[0]};
                    result_is_addsub <= 1;
                    done <= 1;
                end
                MUL: product(a,b,PRODUCT_SCALAR);
                DOT_FIRST: product(a,b,PRODUCT_FIRST);
                DOT_ADD, DOT_LAST: product(a,b,PRODUCT_ADD);
                LENGTH: square_root({accumulator[63:0],32'b0},0);
                DIV, DIV_LENGTH: begin
                    if ((operation == DIV_LENGTH && precise_length == 0) ||
                        (operation == DIV && b == 0))
                        finish(0);
                    else begin
                        quotient <= operation == DIV_LENGTH ?
                            {magnitude(a),32'b0} : {16'b0,magnitude(a),16'b0};
                        divisor <= operation == DIV_LENGTH ? precise_length : {16'b0,magnitude(b)};
                        negative <= a[31] ^ ((operation == DIV) && b[31]);
                        remainder <= 0;
                        steps <= 64;
                        state <= DIVIDE;
                    end
                end
                POW: begin
                    if (b <= 0 || a == ONE) finish(ONE);
                    else if (a <= 0) finish(0);
                    else begin
                        integer_factor <= a; fraction_factor <= a;
                        integer_bits <= b[23:16]; fraction_bits <= b[15:0];
                        power_value <= ONE;
                        state <= POWER_FRACTION;
                    end
                end
                default: finish(0);
                endcase
            end
            PRODUCT: if (mul_valid) begin
                product_reg <= {mul_result[63],mul_result};
                state <= ACCUMULATE;
            end
            ACCUMULATE: begin
                accumulator <= product_use == PRODUCT_ADD ?
                    accumulator + product_reg : product_reg;
                state <= SCALE;
            end
            SCALE: begin
                // Keep the rounding carry through the signed range check on the next clock.
                rounded_product <= $signed({accumulator[64],accumulator[64:16]})
                                 + $signed({49'd0,accumulator[15]});
                state <= SATURATE;
            end
            SATURATE: case (product_use)
                PRODUCT_POW_ACC_FRAC: begin
                    power_value <= saturated_product;
                    state <= POWER_FRACTION;
                end
                PRODUCT_POW_ACC_INT: begin
                    power_value <= saturated_product;
                    state <= POWER_SQUARE;
                end
                PRODUCT_POW_SQUARE: begin
                    integer_factor <= saturated_product;
                    state <= POWER_INTEGER;
                end
                default: finish(saturated_product);
            endcase
            DIVIDE: begin
                remainder <= div_take ? div_trial - {1'b0,divisor} : div_trial;
                quotient <= {quotient[62:0],div_take};
                steps <= steps - 1'b1;
                if (steps == 1) state <= DIV_ROUND;
            end
            DIV_ROUND: begin
                if ({remainder[47:0],1'b0} >= {1'b0,divisor})
                    quotient <= quotient + 1'b1;
                state <= DIV_SIGN;
            end
            DIV_SIGN: begin
                if (negative && quotient >= 64'h80000000) finish(32'sh80000000);
                else if (!negative && quotient >= 64'h7fffffff) finish(32'sh7fffffff);
                else finish(negative ? -quotient[31:0] : quotient[31:0]);
            end
            ROOT: begin
                radicand <= {radicand[93:0],2'b0};
                root_rem <= root_take ? root_trial - root_digit : root_trial;
                root_value <= {root_value[46:0],root_take};
                steps <= steps - 1'b1;
                if (steps == 1) state <= ROOT_ROUND;
            end
            ROOT_ROUND: begin
                if (root_rem > {2'b0,root_value}) root_value <= root_value + 1'b1;
                state <= ROOT_FINISH;
            end
            ROOT_FINISH: begin
                if (root_for_power) begin
                    fraction_factor <= root_value[31:0];
                    fraction_bits <= {fraction_bits[14:0],1'b0};
                    if (fraction_bits[15])
                        product(power_value,root_value[31:0],PRODUCT_POW_ACC_FRAC);
                    else state <= POWER_FRACTION;
                end else begin
                    precise_length <= root_value;
                    if (root_value[47:16] >= 32'h7fffffff) finish(32'sh7fffffff);
                    else finish(root_value[47:16] + {31'b0,root_value[15]});
                end
            end
            // For fractional exponents use successive square roots for 1/2,
            // 1/4, ... . Integer exponentiation uses repeated squaring.
            POWER_FRACTION: begin
                if (fraction_bits == 0) state <= POWER_INTEGER;
                else square_root({16'b0,fraction_factor,16'b0,32'b0},1);
            end
            POWER_INTEGER: begin
                if (integer_bits == 0) finish(power_value);
                else begin
                    integer_bits <= {1'b0,integer_bits[7:1]};
                    if (integer_bits[0])
                        product(power_value,integer_factor,PRODUCT_POW_ACC_INT);
                    else state <= POWER_SQUARE;
                end
            end
            POWER_SQUARE: begin
                if (integer_bits == 0) finish(power_value);
                else product(integer_factor,integer_factor,PRODUCT_POW_SQUARE);
            end
            default: state <= IDLE;
            endcase
        end
    end
endmodule
