## Transactional CDC between the stable XDMA BAR clock and the GPU clock.
## The payload is held in dual-clock BRAM; only Gray pointers and the GPU-ready
## indication cross directly through explicit two-flop synchronizers.

set control_fifo_sync_stage_one [get_cells -quiet -hier -filter {
    NAME =~ *control_write_cdc/*_sync1_reg* ||
    NAME =~ *control_read_request_cdc/*_sync1_reg* ||
    NAME =~ *control_read_response_cdc/*_sync1_reg*
}]
set_false_path -to [get_pins -quiet -of_objects \
    $control_fifo_sync_stage_one -filter {REF_PIN_NAME == D}]

set control_ready_sync_stage_one [get_cells -quiet -hier -filter {
    NAME =~ *axi_control_cdc/gpu_resetn_control_meta_reg
}]
set_false_path -to [get_pins -quiet -of_objects \
    $control_ready_sync_stage_one -filter {REF_PIN_NAME == D}]
