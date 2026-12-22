# Source this AFTER the project's WCH adapter/target configuration.
# Set wch_id_address and wch_devices from the target manual. Map the exact
# unsigned ID (lowercase 0x%08x) to {model flash_bytes}. Unknown IDs stop.
# Optional: set wch_uid_address and wch_uid_words for a word-aligned UID.
# Verified with WCH OpenOCD 0.11.0+dev (2026-12-02) on CH32V208RBT6:
#   wch_id_address = 0x1ffff704 (full chip ID)
#   wch_uid_address = 0x1ffff7e8, wch_uid_words = 2 -> UID formatted like wlink
# Uses read_memory; mem2array is deprecated and aborts this WCH OpenOCD build.
proc wch_loop_probe {} {
    global wch_id_address wch_devices wch_uid_address wch_uid_words
    set id [lindex [read_memory $wch_id_address 32 1] 0]
    set key [format 0x%08x [expr {$id + 0}]]
    if {![info exists wch_devices($key)]} { error "unknown WCH chip ID $key" }
    set device $wch_devices($key)
    set uid -
    if {[info exists wch_uid_address] || [info exists wch_uid_words]} {
        if {![info exists wch_uid_address] || ![info exists wch_uid_words] || $wch_uid_words <= 0} {
            error "set both wch_uid_address and positive wch_uid_words"
        }
        set words [read_memory $wch_uid_address 32 $wch_uid_words]
        set bytes {}
        foreach w $words {
            set v [expr {$w + 0}]
            lappend bytes [format %02x [expr {$v & 0xff}]]
            lappend bytes [format %02x [expr {($v >> 8) & 0xff}]]
            lappend bytes [format %02x [expr {($v >> 16) & 0xff}]]
            lappend bytes [format %02x [expr {($v >> 24) & 0xff}]]
        }
        set uid [join $bytes -]
    }
    return "[lindex $device 0] $uid [lindex $device 1]"
}

# Optional project hooks (define these in the board cfg AFTER sourcing this file):
# 1) wch_loop_protection: return unprotected, unknown, read_protected, write_protected or protected.
#    proc wch_loop_protection {} { return unknown }
# 2) wch_loop_snapshot: extra evidence printed by the standalone `debug` action (PC/SP are always printed).
#    proc wch_loop_snapshot {} {
#        echo "CHIPID [read_memory 0x1ffff704 32 1]"
#        echo "RCC_CFGR0 [read_memory 0x40021004 32 1]"
#    }
