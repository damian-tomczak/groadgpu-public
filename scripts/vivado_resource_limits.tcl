# Run this in the controlling process and each synthesis/implementation child.
# launch_runs -jobs limits concurrent runs, not threads or synthesis helpers.
# Keep both limits explicit so newer synthesis defaults cannot multiply jobs.
set_param general.maxThreads 8
set_param synth.maxThreads 8
puts "Vivado resource limits: general.maxThreads=8, synth.maxThreads=8"
