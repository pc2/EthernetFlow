/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none

// The MAC reset asserts together with the kernel reset and releases 256 free running clock cycles later.
// The CMAC requires its reset to stay asserted while the kernel clock domain settles after the kernel reset releases.
module ethernet_flow_reset(
    input wire init_clk,
    input wire ap_rst_n_i,
    output reg sys_reset
);

reg [8:0] released_cycles;

always @(posedge init_clk or negedge ap_rst_n_i) begin
    if (!ap_rst_n_i) begin
        released_cycles <= 9'd0;
        sys_reset <= 1'b1;
    end else begin
        released_cycles <= released_cycles + {8'd0, !released_cycles[8]};
        sys_reset <= !released_cycles[8];
    end
end

endmodule
`default_nettype wire
