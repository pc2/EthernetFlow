#
# Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
# SPDX-License-Identifier: MIT
#

# argv layout: <part> <instance> <cmac_core> <gt_group> <gt_ref_clk_mhz> <init_clk_mhz> <version> [<own_address>]
set_part [lindex $argv 0]

set instance [lindex $argv 1]
set cmac_core [lindex $argv 2]
set gt_group [lindex $argv 3]
set gt_ref_clk [lindex $argv 4]
set init_clk [lindex $argv 5]
set version [lindex $argv 6]
set own_address [lindex $argv 7]

# ----------------------------------------------------------------------------
# Generate the CMAC IP.
# ----------------------------------------------------------------------------
create_ip -name cmac_usplus \
          -vendor xilinx.com \
          -library ip \
          -version $version \
          -module_name cmac_usplus_$instance \
          -dir ./ip_creation

# Pause frames leave with the own address of the build, or without one with a locally administered source address,
# until the host sets the address of the port through the DRP.
# Switches drop frames with an all zero source address, which is the default of the IP.
set pause_source [format 0x02000000%02XFE $instance]
if {$own_address ne "" && $own_address != 0} {
    set pause_source [format 0x%012llX $own_address]
}

# Every control and status signal is a port, so the kernel owns the register map.
# Both pause directions are generated, the received pause frames stop the TX stream
# and the RX FIFO thresholds request pause frames from the link partner.
set_property -dict [list CONFIG.CMAC_CAUI4_MODE {1} \
                         CONFIG.NUM_LANES {4x25} \
                         CONFIG.GT_REF_CLK_FREQ $gt_ref_clk \
                         CONFIG.CMAC_CORE_SELECT $cmac_core \
                         CONFIG.GT_GROUP_SELECT $gt_group \
                         CONFIG.GT_DRP_CLK $init_clk \
                         CONFIG.USER_INTERFACE {AXIS} \
                         CONFIG.INCLUDE_SHARED_LOGIC {2} \
                         CONFIG.LANE5_GT_LOC {NA} \
                         CONFIG.LANE6_GT_LOC {NA} \
                         CONFIG.LANE7_GT_LOC {NA} \
                         CONFIG.LANE8_GT_LOC {NA} \
                         CONFIG.LANE9_GT_LOC {NA} \
                         CONFIG.LANE10_GT_LOC {NA} \
                         CONFIG.OPERATING_MODE {Duplex} \
                         CONFIG.TX_FLOW_CONTROL {1} \
                         CONFIG.RX_FLOW_CONTROL {1} \
                         CONFIG.RX_CHECK_ACK {0} \
                         CONFIG.RX_FORWARD_CONTROL_FRAMES {0} \
                         CONFIG.ENABLE_AXI_INTERFACE {0} \
                         CONFIG.ENABLE_TIME_STAMPING {0} \
                         CONFIG.ENABLE_PIPELINE_REG {1} \
                         CONFIG.INCLUDE_RS_FEC {1} \
                         CONFIG.TX_SA_GPP $pause_source \
                         CONFIG.TX_SA_PPP $pause_source] \
             [get_ips cmac_usplus_$instance]

generate_target all [get_files ./ip_creation/cmac_usplus_$instance/cmac_usplus_$instance.xci]
