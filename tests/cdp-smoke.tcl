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
# The input events, the size of the window, the clip, and the waits.
ztcl::cdp navigate $p {data:text/html,<input id=i><div id=d style="width:50px;height:50px" onmousedown="window.m=(window.m||0)+1"></div>}
ztcl::cdp eval $p {document.getElementById("i").focus()}
ztcl::cdp key $p keyDown a -text a
ztcl::cdp key $p keyUp a
ztcl::cdp key $p keyDown b -text b
ztcl::cdp key $p keyUp b
puts "key [ztcl::cdp eval $p {document.getElementById("i").value}]"
ztcl::cdp mouse $p mousePressed 10 60
ztcl::cdp mouse $p mouseReleased 10 60
puts "mouse [ztcl::cdp eval $p {window.m ?? 0}]"
ztcl::cdp viewport $p 321 222
puts "viewport [ztcl::cdp eval $p {innerWidth + "x" + innerHeight}]"
ztcl::cdp screenshot $p [file join [lindex $argv 0] c.png] -clip {0 0 20 10}
puts "clip [expr {[file size [file join [lindex $argv 0] c.png]] > 50}]"
ztcl::cdp eval $p {setTimeout(() => { window.ready = 1 }, 100)}
puts "waitfor [ztcl::cdp waitfor $p {window.ready} -timeout 5000] [ztcl::cdp waitfor $p {window.never} -timeout 200] [ztcl::cdp waitfor $p {nosuch.x} -timeout 100]"
puts "protocol [catch {ztcl::cdp call $p No.such} m] $::errorCode"
ztcl::cdp close $b
puts done
