// Board reset boundary for the source-only PCIe + DDR integration variant.
// A loss of either external reset or DDR PLL lock resets the controller and
// app logic together. Deassertion is synchronized independently in each domain.
module taau_reset_control (
    input wire ref_clk,
    input wire app_clk,
    input wire external_reset_n,
    input wire pll_lock,
    input wire controller_reset,
    output wire controller_reset_n,
    output wire app_reset,
    // Feed multi-clock bridges from this assertion request, rather than from
    // app_reset's app-clock release FF. Each bridge releases locally once.
    output wire app_reset_request_async
);
    wire reset_request_n = external_reset_n && pll_lock;
    (* ASYNC_REG = "TRUE" *) reg [2:0] reference_release = 3'b000;
    (* ASYNC_REG = "TRUE" *) reg [2:0] application_release = 3'b000;

    always @(posedge ref_clk or negedge reset_request_n)
        if (!reset_request_n) reference_release <= 3'b000;
        else reference_release <= {reference_release[1:0], 1'b1};

    assign controller_reset_n = reference_release[2];
    wire app_reset_request = !controller_reset_n || !reset_request_n || controller_reset;
    assign app_reset_request_async=app_reset_request;
    always @(posedge app_clk or posedge app_reset_request)
        if (app_reset_request) application_release <= 3'b000;
        else application_release <= {application_release[1:0], 1'b1};

    assign app_reset = !application_release[2];
endmodule
