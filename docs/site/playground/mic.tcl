# The microphone demo of ztcl::audio listen (mic.html). Each block of
# 20 ms of samples gives a level: the RMS of the block in decibels. The
# bar shows the level, and the line shows the loudest block.
set ::out [dom query #out]
set ::bar [dom query #bar]
set ::peak -90.0
set ::mic ""
proc show {text} {dom text $::out "[dom text $::out]$text\n"}
proc block {samples} {
    set sum 0.0
    foreach x $samples {set sum [expr {$sum + $x * $x}]}
    set rms [expr {sqrt($sum / max(1, [llength $samples]))}]
    set db [expr {$rms > 0 ? max(-90.0, 20 * log10($rms)) : -90.0}]
    if {$db > $::peak} {set ::peak $db}
    # -60 dB is an empty bar, and 0 dB is a full bar.
    dom style $::bar width "[expr {max(0.0, min(100.0, ($db + 60) * 100 / 60))}]%"
    dom text [dom query #level] [format "%.1f dB (loudest %.1f dB)" $db $::peak]
}
dom on [dom query #go] click {
    if {$::mic ne ""} return
    set ::mic [ztcl::audio listen -rate 16000 -command block]
    dom text [dom query #go] "Listening"
    show "listen: $::mic at [ztcl::audio inputs]"
}
dom on [dom query #stop] click {
    if {$::mic eq ""} return
    ztcl::audio stop $::mic
    show "stop: $::mic"
    set ::mic ""
    dom text [dom query #go] "Start"
}
