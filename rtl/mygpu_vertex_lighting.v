`timescale 1ns / 1ps

// Fixed-function RGBA lighting in eye space. The control port writes a
// complete state packet before asserting start. Inputs remain local to the
// engine, so the host can neither alter an in-flight operation nor read its
// temporaries. See host/linux/groad_light_packet.h for the packet format.
module mygpu_vertex_lighting (
    input wire clk, input wire resetn,
    input wire cfg_we, input wire [7:0] cfg_addr, input wire [31:0] cfg_wdata,
    input wire start, output wire busy, output reg done, output reg [31:0] color
);
    // Three-component vectors occupy consecutive words. Side selection picks
    // one material in the packet; bit 10 reverses the transformed normal.
    localparam [7:0] FLAGS=0, EYE=1, NORMAL_IN=4, SCENE_AMBIENT=7,
        MAT_DIFFUSE=10, MAT_AMBIENT=14, MAT_SPECULAR=17, MAT_EMISSION=20,
        MAT_SHINE=23, LIGHT0=32, LIGHT_STRIDE=24;
    localparam [7:0] POSITION=0, POSITIONAL=3, AMBIENT=4, DIFFUSE=7,
        SPECULAR=10, SPOT_AXIS=13, SPOT_CUTOFF=16, SPOT_EXP=17,
        ATT_CONST=18, ATT_LINEAR=19, ATT_QUAD=20;
    localparam [7:0] N=224, L=227, V=230, H=233, RGB=236, DIST=239,
        WEIGHT=240, N_DOT_L=241, HIGHLIGHT=242, TMP0=243, TMP1=244, TMP2=245,
        ZERO=254, ONE=255;
    localparam [3:0] ADD=0, SUB=1, MUL=2, DIV=3, POW=4,
        DOT_FIRST=5, DOT_ADD=6, DOT_LAST=7, LENGTH=8, DIV_LENGTH=9;
    localparam [4:0] MOVE=16, POSITIVE=17, LOOP_CHANNEL=18, LOOP_LIGHT=19,
        BRANCH=20, NORMALIZE=21, DOT=22, READ_FLAGS=23, READ_TYPE=24,
        PACK_RGB=25, FINISH=26, MINIMUM=27, SUB_QUARTER=28, TIMES_FOUR=29;
    localparam [2:0] IDLE=0, DECODE=1, FETCH=2, EXEC=3, WAIT_ALU=4;
    localparam [1:0] ALWAYS_TAKE=0, A_NEGATIVE=1, A_LESS_B=2, A_NONPOSITIVE=3;
    localparam [6:0] NORMALIZE_ENTRY=70, DOT_ENTRY=80, LIGHT_END=54,
        LIGHT_START=11, RGB_ENTRY=42;
    reg [2:0] phase;
    reg [6:0] pc, return_pc;
    reg [7:0] vec_a, vec_b, dot_dst, light_base;
    reg [1:0] channel;
    reg [2:0] light_idx;
    reg [10:0] flags;
    reg positional, wide_direction;
    reg [23:0] rgb_bytes;

    reg [4:0] op;
    reg [7:0] src_a, src_b, dst;
    reg [6:0] next_pc;
    reg [1:0] predicate;

    // One issued instruction at a time. Hold its addresses, writeback and
    // control through the synchronous operand fetch and any multicycle ALU op.
    reg [4:0] op_q;
    reg [7:0] src_a_q, src_b_q, dst_q;
    reg [6:0] next_pc_q, fallthrough_pc_q;
    reg [1:0] predicate_q;
    reg check_wide_q;
    reg [31:0] data[0:255];
    reg signed [31:0] a, b;
    wire signed [31:0] alu_result;
    wire alu_done;
    wire signed [32:0] diff_wide = $signed({a[31],a}) - $signed({b[31],b});
    wire signed [33:0] four_wide = $signed({a,2'b00});

    assign busy = phase != IDLE;
    mygpu_vertex_lighting_alu alu (
        .clk(clk), .resetn(resetn), .start(phase == EXEC && !op_q[4]),
        .operation(op_q[3:0]), .a(a), .b(b), .done(alu_done), .result(alu_result)
    );

    // Each operation reads at most two words and writes at most one. The
    // same multiplier services all lights, channels, dot products and powers.
    task instruction;
        input [4:0] opcode;
        input [7:0] output_word, left_word, right_word;
        begin op=opcode; dst=output_word; src_a=left_word; src_b=right_word; end
    endtask
    task next_channel;
        input [6:0] loop_pc;
        begin op=LOOP_CHANNEL; if (channel != 2) next_pc=loop_pc; end
    endtask
    task normalize_vector;
        input [7:0] vector_word;
        begin op=NORMALIZE; src_a=vector_word; next_pc=NORMALIZE_ENTRY; end
    endtask
    task dot_product;
        input [7:0] output_word, left_word, right_word;
        begin instruction(DOT,output_word,left_word,right_word); next_pc=DOT_ENTRY; end
    endtask

    always @* begin
        instruction(BRANCH,ZERO,ZERO,ZERO);
        next_pc=pc+1'b1;
        predicate=ALWAYS_TAKE;
        case (pc)
        0: instruction(READ_FLAGS,ZERO,FLAGS,ZERO);
        1: if (flags[10]) instruction(SUB,N+channel,ZERO,NORMAL_IN+channel);
           else instruction(MOVE,N+channel,NORMAL_IN+channel,ZERO);
        2: next_channel(1);
        3: if (flags[8]) normalize_vector(N);
        4: if (flags[9]) instruction(SUB,V+channel,ZERO,EYE+channel);
           else instruction(MOVE,V+channel,channel == 2 ? ONE : ZERO,ZERO);
        5: next_channel(4);
        6: if (flags[9]) normalize_vector(V);
        7: instruction(MUL,TMP0,MAT_AMBIENT+channel,SCENE_AMBIENT+channel);
        8: instruction(ADD,RGB+channel,TMP0,MAT_EMISSION+channel);
        9: next_channel(7);
        10: next_pc=LIGHT_START;
        LIGHT_START: if (!flags[light_idx]) next_pc=LIGHT_END;
        12: instruction(READ_TYPE,ZERO,light_base+POSITIONAL,ZERO);
        13: if (positional) instruction(SUB,L+channel,light_base+POSITION+channel,EYE+channel);
            else instruction(MOVE,L+channel,light_base+POSITION+channel,ZERO);
        14: begin next_channel(13); if (channel == 2 && wide_direction) next_pc=58; end
        15: normalize_vector(L); // also leaves the distance in DIST
        16: if (!positional) begin instruction(MOVE,WEIGHT,ONE,ZERO); next_pc=22; end
        17: begin instruction(MUL,TMP0,light_base+ATT_QUAD,DIST); if (wide_direction) next_pc=61; end
        18: instruction(ADD,TMP0,TMP0,light_base+ATT_LINEAR);
        19: begin instruction(MUL,TMP1,TMP0,DIST); if (wide_direction) next_pc=62; end
        20: instruction(ADD,TMP1,TMP1,light_base+ATT_CONST);
        21: instruction(DIV,WEIGHT,ONE,TMP1);
        22: begin src_a=light_base+SPOT_CUTOFF; predicate=A_NEGATIVE; next_pc=29; end
        23: dot_product(TMP0,light_base+SPOT_AXIS,L);
        24: instruction(SUB,TMP0,ZERO,TMP0);
        25: begin src_a=TMP0; src_b=light_base+SPOT_CUTOFF; predicate=A_LESS_B; next_pc=LIGHT_END; end
        26: begin
            // Clip a slight overshoot of the dot product of unit vectors.
            instruction(MINIMUM,TMP1,TMP0,ONE);
        end
        27: instruction(POW,TMP1,TMP1,light_base+SPOT_EXP);
        28: instruction(MUL,WEIGHT,WEIGHT,TMP1);
        29: dot_product(TMP0,N,L);
        30: instruction(POSITIVE,N_DOT_L,TMP0,ZERO);
        31: instruction(MOVE,HIGHLIGHT,ZERO,ZERO);
        32: begin src_a=N_DOT_L; predicate=A_NONPOSITIVE; next_pc=RGB_ENTRY; end
        33: instruction(ADD,H+channel,L+channel,V+channel);
        34: next_channel(33);
        35: normalize_vector(H);
        36: dot_product(TMP0,N,H);
        37: instruction(POSITIVE,TMP0,TMP0,ZERO);
        38: begin instruction(POW,HIGHLIGHT,TMP0,MAT_SHINE); next_pc=RGB_ENTRY; end
        RGB_ENTRY: instruction(MUL,TMP0,MAT_AMBIENT+channel,light_base+AMBIENT+channel);
        43: instruction(MUL,TMP1,MAT_DIFFUSE+channel,light_base+DIFFUSE+channel);
        44: instruction(MUL,TMP1,TMP1,N_DOT_L);
        45: instruction(ADD,TMP0,TMP0,TMP1);
        46: instruction(MUL,TMP2,MAT_SPECULAR+channel,light_base+SPECULAR+channel);
        47: instruction(MUL,TMP2,TMP2,HIGHLIGHT);
        48: instruction(ADD,TMP0,TMP0,TMP2);
        49: instruction(MUL,TMP0,TMP0,WEIGHT);
        50: instruction(ADD,RGB+channel,RGB+channel,TMP0);
        51: begin next_channel(RGB_ENTRY); if (channel == 2) next_pc=LIGHT_END; end
        LIGHT_END: begin op=LOOP_LIGHT; if (light_idx != 7) next_pc=LIGHT_START; end
        55: instruction(PACK_RGB,ZERO,RGB+channel,ZERO);
        56: next_channel(55);
        57: instruction(FINISH,ZERO,MAT_DIFFUSE+3,ZERO);

        // A position difference needs 33 signed bits; the length of three
        // such components can reach 113512. For large positional vectors
        // store (light-eye)/4 uniformly. Its length fits Q16.16 and it has
        // the same unit direction. Restore both powers of distance when
        // evaluating kc + d * (kl + d * kq).
        58: instruction(SUB_QUARTER,L+channel,light_base+POSITION+channel,EYE+channel);
        59: begin next_channel(58); if (channel == 2) next_pc=15; end
        61: begin instruction(TIMES_FOUR,TMP0,TMP0,ZERO); next_pc=18; end
        62: begin instruction(TIMES_FOUR,TMP1,TMP1,ZERO); next_pc=20; end

        NORMALIZE_ENTRY: instruction(DOT_FIRST,TMP0,vec_a,vec_a);
        71: instruction(DOT_ADD,TMP0,vec_a+1,vec_a+1);
        72: instruction(DOT_LAST,TMP0,vec_a+2,vec_a+2);
        73: instruction(LENGTH,DIST,ZERO,ZERO);
        74: instruction(DIV_LENGTH,vec_a+channel,vec_a+channel,ZERO);
        75: begin next_channel(74); if (channel == 2) next_pc=return_pc; end
        DOT_ENTRY: instruction(DOT_FIRST,dot_dst,vec_a,vec_b);
        81: instruction(DOT_ADD,dot_dst,vec_a+1,vec_b+1);
        82: begin instruction(DOT_LAST,dot_dst,vec_a+2,vec_b+2); next_pc=return_pc; end
        default: next_pc=57;
        endcase
    end

    // Unsigned normalized output. Round nearest with ties to even, matching
    // the UMD color packer under its default rounding mode.
    function [7:0] unorm8;
        input signed [31:0] v;
        reg [23:0] scaled;
        begin
            scaled = {v[15:0],8'd0} - {8'd0,v[15:0]};
            if (v < 0) unorm8=0;
            else if (v >= 32'sd65536) unorm8=255;
            else unorm8=scaled[23:16] +
                ((scaled[15:0] > 16'h8000) || ((scaled[15:0] == 16'h8000) && scaled[16]));
        end
    endfunction

    // Only the decoded branch condition is known before FETCH. Test signed
    // operands in EXEC, after the registered addresses have returned their data.
    reg take_branch;
    always @* begin
        case (predicate_q)
            A_NEGATIVE:    take_branch = a < 0;
            A_LESS_B:      take_branch = a < b;
            A_NONPOSITIVE: take_branch = a <= 0;
            default:       take_branch = 1'b1;
        endcase
    end

    // A single physical write to the scratchpad per cycle. Selecting the
    // address and data ahead of the array avoids inferred read-modify-write
    // feedback between multiple logical RAM write ports.
    reg exec_write;
    reg [31:0] exec_result;
    always @* begin
        exec_write = 1'b1;
        case (op_q)
            MOVE:        exec_result = a;
            POSITIVE:    exec_result = a < 0 ? 0 : a;
            MINIMUM:     exec_result = a < b ? a : b;
            SUB_QUARTER: exec_result = diff_wide >>> 2;
            TIMES_FOUR:  exec_result = |four_wide[33:31] ? 32'sh7fffffff : four_wide[31:0];
            default: begin exec_write = 1'b0; exec_result = 0; end
        endcase
    end
    wire write_enable = (phase == IDLE && cfg_we && cfg_addr < N) ||
                        (phase == EXEC && exec_write) ||
                        (phase == WAIT_ALU && alu_done);
    wire [7:0] write_addr = phase == IDLE ? cfg_addr : dst_q;
    wire [31:0] write_data = phase == IDLE ? cfg_wdata :
                             phase == WAIT_ALU ? alu_result : exec_result;

    always @(posedge clk) begin
        if (phase == DECODE) begin
            op_q <= op;
            src_a_q <= src_a;
            src_b_q <= src_b;
            dst_q <= dst;
            next_pc_q <= next_pc;
            fallthrough_pc_q <= pc + 1'b1;
            predicate_q <= predicate;
            check_wide_q <= pc == 13 && positional;
        end
        if (phase == FETCH) begin
            a <= src_a_q == ZERO ? 0 : src_a_q == ONE ? 32'sd65536 : data[src_a_q];
            b <= src_b_q == ZERO ? 0 : src_b_q == ONE ? 32'sd65536 : data[src_b_q];
        end
        if (resetn && write_enable)
            data[write_addr] <= write_data;
    end
    always @(posedge clk) begin
        if (!resetn) begin
            phase <= IDLE;
            done <= 0;
            color <= 0;
        end else begin
            done <= 0;
            case (phase)
            IDLE: if (start) begin
                pc <= 0; channel <= 0; light_idx <= 0; light_base <= LIGHT0;
                phase <= DECODE;
            end
            DECODE: phase <= FETCH;
            FETCH: phase <= EXEC;
            EXEC: begin
                if (check_wide_q &&
                    (diff_wide < -33'sh040000000 || diff_wide >= 33'sh040000000))
                    wide_direction <= 1;
                if (!op_q[4]) phase <= WAIT_ALU;
                else begin
                    pc <= take_branch ? next_pc_q : fallthrough_pc_q;
                    phase <= DECODE;
                    case (op_q)
                    READ_FLAGS: flags <= a[10:0];
                    READ_TYPE: begin positional <= a != 0; wide_direction <= 0; end
                    NORMALIZE, DOT: begin
                        vec_a <= src_a_q; vec_b <= src_b_q; dot_dst <= dst_q;
                        return_pc <= fallthrough_pc_q;
                    end
                    LOOP_CHANNEL: channel <= channel == 2 ? 0 : channel+1'b1;
                    LOOP_LIGHT: begin light_idx <= light_idx+1'b1; light_base <= light_base+LIGHT_STRIDE; end
                    PACK_RGB: rgb_bytes <= {rgb_bytes[15:0],unorm8(a)};
                    FINISH: begin color <= {unorm8(a),rgb_bytes}; done <= 1; phase <= IDLE; end
                    default: ;
                    endcase
                end
            end
            WAIT_ALU: if (alu_done) begin pc <= next_pc_q; phase <= DECODE; end
            endcase
        end
    end
endmodule
