# Exercise the production cache policy without starting Vivado or physical runs.
package require tcltest 2
namespace import ::tcltest::test
source [file join [file dirname [file normalize [info script]]] ooc_source_cache.tcl]

set fixture_channel [file tempfile temporary groad_ooc_cache_]
close $fixture_channel
file delete $temporary
file mkdir $temporary
set root $temporary
set run_name design_1_recovery_bridge_0_0_synth_1
set dcp_name design_1_recovery_bridge_0_0.dcp
set source_file [file join $root bridge.v]
set wrapper_file [file join $root wrapper.v]
set dcp_file [file join $root $dcp_name]
set marker_file [file join $root .groad_ooc_sources.sha256]

proc put_file {path contents} {
    set channel [open $path w]
    puts -nonewline $channel $contents
    close $channel
}

proc fixture {} {
    foreach path [glob -nocomplain -directory $::root * .*] {
        if {[file tail $path] ni {. ..}} { file delete -force $path }
    }
    put_file $::source_file "module bridge; endmodule\n"
    put_file $::wrapper_file "module wrapper; bridge b(); endmodule\n"
    set ::mock_status {Not started}
    set ::mock_progress 0%
    set ::mock_run_exists 1
    set ::mock_failure {}
    set ::mock_mutation {}
    set ::mock_finish_status {synth_design Complete!}
    set ::mock_finish_progress 100%
    set ::mock_produce_dcp 1
    set ::events {}
}

proc get_runs {args} {
    if {$args ne [list -quiet $::run_name]} { error "Unexpected get_runs: $args" }
    if {$::mock_run_exists} { return $::run_name }
    return {}
}

proc get_property {property object} {
    if {$object ne $::run_name} { error "Unexpected run: $object" }
    switch -- $property {
        DIRECTORY { return $::root }
        STATUS { return $::mock_status }
        PROGRESS { return $::mock_progress }
        default { error "Unexpected property: $property" }
    }
}

proc reset_run {name} {
    if {$name ne $::run_name} { error "Unexpected reset: $name" }
    lappend ::events reset
    if {$::mock_failure eq "reset"} { error "Mock reset failure" }
    file delete -force $::dcp_file
    set ::mock_status {Not started}
    set ::mock_progress 0%
}

proc launch_runs {args} {
    if {$args ne [list $::run_name -jobs 1]} { error "Unexpected launch: $args" }
    lappend ::events launch
    if {$::mock_failure eq "launch"} { error "Mock launch failure" }
    set ::mock_status {synth_design Running}
}

proc wait_on_run {name} {
    if {$name ne $::run_name} { error "Unexpected wait: $name" }
    lappend ::events wait
    if {$::mock_failure eq "wait"} { error "Mock wait failure" }
    if {$::mock_mutation ne ""} { put_file $::mock_mutation "changed while running\n" }
    set ::mock_status $::mock_finish_status
    set ::mock_progress $::mock_finish_progress
    if {$::mock_produce_dcp} { put_file $::dcp_file "mock checkpoint\n" }
}

proc ensure {{force 0} {salt test-v1}} {
    return [ensure_content_ooc $::run_name $::dcp_name \
        [list $::source_file $::wrapper_file] $salt $force 1]
}

proc seed_cache {} {
    ensure
    set ::events {}
}

test first-build {An absent cache creates a checkpoint and its manifest} -setup {
    fixture
} -body {
    list [ensure] $::events [file exists $::marker_file]
} -result {1 {reset launch wait} 1}

test exact-reuse {Matching source content reuses the existing completed DCP} -setup {
    fixture
    seed_cache
} -body {
    list [ensure] $::events
} -result {0 {}}

test preserved-mtime {A source edit must invalidate even when mtime is preserved} -setup {
    fixture
    seed_cache
    set saved_mtime [file mtime $::source_file]
    put_file $::source_file "module bridge; wire updated; endmodule\n"
    file mtime $::source_file $saved_mtime
} -body {
    list [ensure] $::events [expr {[file mtime $::source_file] == $saved_mtime}]
} -result {1 {reset launch wait} 1}

test wrapper-content {Changes to the generated synthesis wrapper invalidate OOC} -setup {
    fixture
    seed_cache
    put_file $::wrapper_file "module wrapper; bridge #(.N(2)) b(); endmodule\n"
} -body {
    list [ensure] $::events
} -result {1 {reset launch wait}}

test salt-content {A changed profile/tool/strategy salt invalidates OOC} -setup {
    fixture
    seed_cache
} -body {
    list [ensure 0 test-v2] $::events
} -result {1 {reset launch wait}}

foreach missing {manifest checkpoint} {
    test missing-$missing {Missing cache evidence must force a rebuild} -setup {
        fixture
        seed_cache
        if {$missing eq "manifest"} {
            file delete $::marker_file
        } else {
            file delete $::dcp_file
        }
    } -body {
        list [ensure] $::events [file exists $::marker_file] [file exists $::dcp_file]
    } -result {1 {reset launch wait} 1 1}
}

test incomplete-status {Partial progress must not be mistaken for a valid cache} -setup {
    fixture
    seed_cache
    set ::mock_progress 50%
    set ::mock_status {synth_design Running}
} -body {
    list [ensure] $::events
} -result {1 {reset launch wait}}

test failed-status {Failure status must invalidate even with 100 percent progress} -setup {
    fixture
    seed_cache
    set ::mock_status {synth_design ERROR}
} -body {
    list [ensure] $::events
} -result {1 {reset launch wait}}

test forced-rebuild {An explicit force ignores otherwise valid cache evidence} -setup {
    fixture
    seed_cache
} -body {
    list [ensure 1] $::events
} -result {1 {reset launch wait}}

test changed-during-run {A source changed during synthesis must not publish a manifest} -setup {
    fixture
    seed_cache
    set ::mock_mutation $::source_file
} -body {
    list [catch {ensure 1}] $::events [file exists $::marker_file]
} -result {1 {reset launch wait} 0}

test removed-source {A missing dependency rejects the cache before any run} -setup {
    fixture
    seed_cache
    file delete $::source_file
} -body {
    list [catch {ensure}] $::events
} -result {1 {}}

test missing-run {A missing required module run must stop the build} -setup {
    fixture
    set ::mock_run_exists 0
} -body {
    list [catch {ensure}] $::events [file exists $::marker_file]
} -result {1 {} 0}

foreach failure {reset launch wait} {
    test command-failure-$failure {A run command error cannot retain a trusted manifest} -setup {
        fixture
        seed_cache
        set ::mock_failure $failure
    } -body {
        list [catch {ensure 1}] [file exists $::marker_file]
    } -result {1 0}
}

test completed-without-dcp {A completed run without an output is not publishable} -setup {
    fixture
    set ::mock_produce_dcp 0
} -body {
    list [catch {ensure}] $::events [file exists $::marker_file]
} -result {1 {reset launch wait} 0}

test failed-completion {Failure reported after wait must not publish a manifest} -setup {
    fixture
    set ::mock_finish_status {synth_design ERROR}
} -body {
    list [catch {ensure}] [file exists $::marker_file]
} -result {1 0}

test incomplete-completion {Partial completion after wait must not publish a manifest} -setup {
    fixture
    set ::mock_finish_progress 75%
} -body {
    list [catch {ensure}] [file exists $::marker_file]
} -result {1 0}

set failed $::tcltest::numTests(Failed)
file delete -force $root
::tcltest::cleanupTests
if {$failed} { exit 1 }
