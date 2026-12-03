## Transactional CDC between the GPU and TMU domains. Do not declare both
## clocks globally asynchronous: that would also hide accidental unprotected
## crossings. Only the first stage of each explicit synchronizer is exempt.

set tmu_fifo_sync_stage_one [get_cells -quiet -hier -filter {
    NAME =~ *texture_tmu/request_fifo/*_sync1_reg* ||
    NAME =~ *texture_tmu/response_fifo/*_sync1_reg* ||
    NAME =~ *texture_tmu/mem_request_fifo/*_sync1_reg* ||
    NAME =~ *texture_tmu/mem_response_fifo/*_sync1_reg*
}]
set_false_path -to [get_pins -quiet -of_objects \
    $tmu_fifo_sync_stage_one -filter {REF_PIN_NAME == D}]

set tmu_scalar_sync_stage_one [get_cells -quiet -hier -filter {
    NAME =~ *texture_tmu/flush_toggle_tmu_sync1_reg ||
    NAME =~ *texture_tmu/debug_*_sync1_reg*
}]
set_false_path -to [get_pins -quiet -of_objects \
    $tmu_scalar_sync_stage_one -filter {REF_PIN_NAME == D}]
