`timescale 1ns/1ps
module tb_mygpu_vertex_quotient_precision;
`include "quotient_precision_cases.vh"
localparam N=CASE_COUNT;
reg clk=0,resetn=0,valid=0;
reg [159:0] cases[0:N-1];
reg [159:0] token;
wire legacy_valid,legacy_error,legacy_saturated,extended_valid,extended_error,extended_saturated,fraction_valid;
wire signed[31:0] legacy_quotient,extended_quotient;
wire signed[8:0] fraction,legacy_fraction;
wire legacy_fraction_valid;
integer cycle=0,accepted=0,legacy_received=0,extended_received=0,i,phase=0,pre_reset_legacy_outputs=0;
integer timestamps[0:N-1];
always #5 clk=~clk;
mygpu_vertex_quotient_lane legacy (
    .clk(clk),
    .resetn(resetn),
    .in_valid(valid),
    .in_numerator(token[31:0]),
    .in_denominator(token[63:32]),
    .in_reciprocal_q32(token[96:64]),
    .in_denominator_exponent(token[101:97]),
    .out_valid(legacy_valid),
    .out_error(legacy_error),
    .out_saturated(legacy_saturated),
    .out_quotient(legacy_quotient),
    .out_fraction(legacy_fraction),
    .out_fraction_valid(legacy_fraction_valid)
);
mygpu_vertex_quotient_lane #(.EXTRA_PRECISION(1)) extended (
    .clk(clk),
    .resetn(resetn),
    .in_valid(valid),
    .in_numerator(token[31:0]),
    .in_denominator(token[63:32]),
    .in_reciprocal_q32(token[96:64]),
    .in_denominator_exponent(token[101:97]),
    .out_valid(extended_valid),
    .out_error(extended_error),
    .out_saturated(extended_saturated),
    .out_quotient(extended_quotient),
    .out_fraction(fraction),
    .out_fraction_valid(fraction_valid)
);
always @(posedge clk) begin
 if(resetn&&phase==1&&legacy_valid) pre_reset_legacy_outputs=pre_reset_legacy_outputs+1;
 if(resetn&&phase==2) begin
  cycle=cycle+1;
  if(valid) begin timestamps[accepted]=cycle;accepted=accepted+1;end
  if(legacy_valid) begin
   if(cycle-timestamps[legacy_received]!=29) $fatal(1,"FAIL legacy latency=%0d",cycle-timestamps[legacy_received]);
   if(legacy_error!==cases[legacy_received][145] || legacy_quotient!==cases[legacy_received][133:102] || legacy_saturated!==cases[legacy_received][144] || legacy_fraction!==9'd0 || legacy_fraction_valid!==1'b0) $fatal(1,"FAIL legacy sample%0d q%0d expected%0d sat%b/%b err%b",legacy_received,legacy_quotient,$signed(cases[legacy_received][133:102]),legacy_saturated,cases[legacy_received][144],legacy_error);
   legacy_received=legacy_received+1;
  end
  if(extended_valid) begin
   if(cycle-timestamps[extended_received]!=40) $fatal(1,"FAIL extended latency=%0d",cycle-timestamps[extended_received]);
   if(extended_error!==cases[extended_received][145] || extended_quotient!==cases[extended_received][133:102] || extended_saturated!==cases[extended_received][144] || fraction!==cases[extended_received][142:134] || fraction_valid!==cases[extended_received][143]) $fatal(1,"FAIL extended sample%0d q%0d expected%0d delta%0d expected%0d sat%b/%b err%b valid%b/%b",extended_received,extended_quotient,$signed(cases[extended_received][133:102]),fraction,$signed(cases[extended_received][142:134]),extended_saturated,cases[extended_received][144],extended_error,fraction_valid,cases[extended_received][143]);
   extended_received=extended_received+1;
  end
  if(cycle>2*N+300) $fatal(1,"FAIL timeout");
 end
end
initial begin
 $readmemh("quotient_precision_cases.mem",cases);token=cases[0];
 repeat(4)@(negedge clk);resetn=1;phase=1;
 for(i=0;i<16;i=i+1)begin @(negedge clk);valid=1;token=cases[i];end
 @(negedge clk);valid=0;
 repeat(20)@(negedge clk);
 if(pre_reset_legacy_outputs==0) $fatal(1,"FAIL extension pipeline not occupied before reset");
 resetn=0;
 repeat(4)@(negedge clk);resetn=1;phase=2;
 for(i=0;i<N;i=i+1)begin
  @(negedge clk);valid=1;token=cases[i];
  if(i%7==0)begin @(negedge clk);valid=0;end
 end
 @(negedge clk);valid=0;
 wait(extended_received==N);repeat(3)@(negedge clk);
 if(legacy_received!=N||accepted!=N) $fatal(1,"FAIL counts");
 $display("PASS quotient precision samples=%0d legacy_latency=29 extended_latency=40 occupied-extension reset and bubbles",N);$finish;
end
endmodule
