// BAR0 control completions only. The Tang endpoint exposes function zero.
// DWORD0 occupies [255:224]; Completer ID is DWORD1[31:16].
module bar0_completer_id_fix (
    input  wire [12:0]  busdev,
    input  wire         sop,
    input  wire [7:0]   valid,
    input  wire [255:0] data_in,
    output wire [255:0] data_out
);
    wire completion_header = sop && (&valid[7:5]) &&
                             ((data_in[255:248] == 8'h0a) ||
                              (data_in[255:248] == 8'h4a));
    // No clock, storage, or handshake change; preserve every other data bit.
    assign data_out = {data_in[255:224],
                      (completion_header ? {busdev, 3'b000} : data_in[223:208]),
                      data_in[207:0]};
endmodule
