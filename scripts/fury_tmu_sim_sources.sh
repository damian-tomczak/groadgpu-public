# Source from XSim regressions before changing to their temporary directory.
tmu_source="$(realpath -- "${TMU_RTL:-${repo_dir}/rtl/mygpu_fury_texture_unit.v}")"
tmu_sources=(
    "${repo_dir}/rtl/mygpu_elastic_fifo2.v"
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v"
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v"
    "${repo_dir}/rtl/mygpu_color_lerp_pipeline.v"
    "${repo_dir}/rtl/mygpu_texture_l1_store.v"
    "${repo_dir}/rtl/mygpu_palette_ram.v"
    "${repo_dir}/rtl/mygpu_fury_mip_offset_rom.v"
    "${repo_dir}/rtl/mygpu_fury_lod_input_pipeline.v"
    "${repo_dir}/rtl/mygpu_fury_lod_pipeline.v"
    "${repo_dir}/rtl/mygpu_fury_texture_address_pipeline.v"
)
# Historical TMU_RTL snapshots include the filter in the same source.
if [[ -z "${TMU_RTL:-}" ]] || ! grep -Eq '^[[:space:]]*module[[:space:]]+mygpu_fury_bilinear_stream([[:space:]#(]|$)' "$tmu_source"; then
    tmu_sources+=("${repo_dir}/rtl/mygpu_fury_bilinear_stream.v")
fi
tmu_sources+=("$tmu_source")
