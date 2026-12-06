# A smoke test of ztcl::cdp with a headless Chrome or Chromium. It prints
# one line for each step and "done" at the end. The check cdp of
# tools/dev/checks/core.tcl runs it. Run it with
#   ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tests/cdp-smoke.tcl DIR
# DIR is a folder for the screenshot. A second argument is the browser.
package require ztcl::cdp
set b [ztcl::cdp launch {*}[expr {[lindex $argv 1] ne "" ? [list -chrome [lindex $argv 1]] : {}}]]
set p [ztcl::cdp page $b]
ztcl::cdp navigate $p {data:text/html,<title>Hi</title><p id=x>hello</p><script>console.log("log1")</script>}
puts "eval [ztcl::cdp eval $p {document.title + " " + document.getElementById("x").textContent}]"
puts "promise [ztcl::cdp eval $p {Promise.resolve(6*7)}]"
puts "exception [catch {ztcl::cdp eval $p {nosuch.x}} m] $::errorCode"
puts "console [llength [ztcl::cdp events $p Runtime.consoleAPICalled]]"
set png [file join [lindex $argv 0] s.png]
ztcl::cdp screenshot $p $png
puts "png [expr {[file size $png] > 100}]"
puts "protocol [catch {ztcl::cdp call $p No.such} m] $::errorCode"
ztcl::cdp close $b
puts done
