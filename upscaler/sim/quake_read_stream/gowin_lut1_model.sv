`timescale 1ns/1ps
// Simulation-only truth-table model. This file is never a synthesis input.
// A variable bit-select propagates X/Z like the Gowin LUT truth table.
module LUT1 #(parameter [1:0] INIT=2'b00)(input wire I0,output wire F);
    assign F=INIT[I0];
endmodule

// Gowin LUT2 is a two-level MUX2 truth table. Conditional selection merges
// equal branches for an unknown select (e.g. OR(1, X) remains 1).
module LUT2 #(parameter [3:0] INIT=4'b0000)(input wire I0,I1,output wire F);
    wire low=I0?INIT[1]:INIT[0];
    wire high=I0?INIT[3]:INIT[2];
    assign F=I1?high:low;
endmodule
