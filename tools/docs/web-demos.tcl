# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the demo pages of the Web APIs (docs/site/playground/*.html) in a
# headless Chromium. A small server gives the files at the paths of the
# built site, and a fake device API goes into each page before its
# scripts, so the Tcl script of the demo runs end to end in the browser.
#
#   zig build wasm-host
#   ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/web-demos.tcl /usr/bin/chromium
#
# The package ztcl::cdp drives the browser.

package require ztcl::cdp
source [file join [file dirname [info script]] .. dev shot.tcl]

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set browser [expr {[lindex $argv 0] ne "" ? [lindex $argv 0] : [expr {[info exists ::env(CHROME)] ? $::env(CHROME) : "/usr/bin/chromium"}]}]

# A static file server on the loopback address. serve RESOLVER gives the
# base URL. RESOLVER is a command prefix that gets the decoded path of a
# request and gives a file, or an empty string for a 404. Each answer
# closes its connection. srvUnder ROOT gives a RESOLVER for the files
# below ROOT.
set srvTypes {.html text/html .mjs text/javascript .js text/javascript .css text/css .wasm application/wasm .svg image/svg+xml .ttf font/ttf .woff2 font/woff2 .png image/png .jpg image/jpeg .webp image/webp .json application/json .txt text/plain}
proc serve {resolver} {
    set ::srvResolver $resolver
    set srv [socket -server srvAccept -myaddr 127.0.0.1 0]
    return http://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]
}
proc srvUnder {root path} {
    set root [file normalize $root]
    set f [file normalize [file join $root [string trimleft $path /]]]
    expr {[string first $root/ $f] == 0 ? $f : ""}
}
proc srvAccept {sock addr port} {
    fconfigure $sock -blocking 0 -translation binary
    set ::srvBuf($sock) ""
    fileevent $sock readable [list srvRead $sock]
}
proc srvRead {sock} {
    if {[catch {read $sock} d]} {srvEnd $sock; return}
    append ::srvBuf($sock) $d
    if {[string first "\r\n\r\n" $::srvBuf($sock)] < 0} {
        if {[eof $sock]} {srvEnd $sock}
        return
    }
    fileevent $sock readable {}
    set target [lindex [split [lindex [split $::srvBuf($sock) \n] 0] " "] 1]
    set p [lindex [split $target ?] 0]
    while {[regexp -indices {%([0-9a-fA-F][0-9a-fA-F])} $p m h]} {
        set p [string replace $p {*}$m [format %c [scan [string range $p {*}$h] %x]]]
    }
    if {[string index $p end] eq "/"} {append p index.html}
    set f [{*}$::srvResolver $p]
    if {$f eq "" || ![file isfile $f]} {
        catch {puts -nonewline $sock "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"; flush $sock}
    } else {
        set type application/octet-stream
        dict for {ext t} $::srvTypes {if {[file extension $f] eq $ext} {set type $t}}
        set h [open $f rb]
        set body [read $h]
        close $h
        catch {
            fconfigure $sock -blocking 1
            puts -nonewline $sock "HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: [string length $body]\r\nConnection: close\r\n\r\n"
            puts -nonewline $sock $body
            flush $sock
        }
    }
    srvEnd $sock
}
proc srvEnd {sock} {
    unset -nocomplain ::srvBuf($sock)
    catch {close $sock}
}

# The file of a path of the site, as tools/build-docs.py puts it.
proc fileOf {path} {
    global root
    if {[string match /assets/* $path]} {return [file join $root docs/site [string range $path 8 end]]}
    if {![string match /playground/* $path]} {return ""}
    set name [string range $path 12 end]
    if {[string first / $name] >= 0 || [string first .. $name] >= 0} {return ""}
    if {[file extension $name] eq ".wasm"} {return [file join $root zig-out/lib $name]}
    if {[file exists [file join $root web $name]]} {return [file join $root web $name]}
    return [file join $root docs/site/playground $name]
}
set base [serve fileOf]
set failed 0
set b ""
set p ""

# Ends the browser, then removes its profile.
proc done {code} {
    global b
    if {$b ne ""} {catch {ztcl::cdp close $b}}
    exit $code
}
proc evalJS {expr} {
    global p
    if {[catch {ztcl::cdp eval $p $expr} v o]} {
        if {[dict get $o -errorcode] ne {ZTCL CDP EXCEPTION}} {return -options $o $v}
        return "exception: [lindex [split $v \n] 0]"
    }
    return $v
}
proc pause {ms} {ztcl::cdp sleep $ms}
proc jstr {s} {ztcl::json encode -schema string $s}
proc check {name ok {detail ""}} {
    global failed
    if {!$ok} {incr failed}
    puts "[expr {$ok ? "ok" : "FAIL"}] $name[expr {$ok ? "" : ": $detail"}]"
}
# The exceptions of the page since the last call.
proc pageErrors {} {
    global p
    set out {}
    foreach e [ztcl::cdp events $p Runtime.exceptionThrown] {
        set d [dict get [lindex $e 1] exceptionDetails]
        lappend out [expr {[dict exists $d exception description] ? [dict get $d exception description] : [dict get $d text]}]
    }
    return $out
}
proc waitJS {expr {ms 15000}} {ztcl::cdp waitfor $::p $expr -timeout $ms}
proc is {v} {expr {$v eq "true"}}
proc text {id} {evalJS "document.getElementById([jstr $id]).textContent"}

after 120000 {puts "FAIL: timeout"; done 1}
# The fake media flags give a microphone with a beep, with no prompt.
set b [ztcl::cdp launch -args {--no-sandbox --use-fake-device-for-media-stream --use-fake-ui-for-media-stream --autoplay-policy=no-user-gesture-required} -chrome $browser]
set p [ztcl::cdp page $b]

# Opens a demo page with `fake`, a script that runs before the scripts of
# the page, and waits for the text of #support.
proc open_page {name fake} {
    global p base
    set r [ztcl::cdp call $p Page.addScriptToEvaluateOnNewDocument [ztcl::json object source [jstr $fake]]]
    pageErrors
    ztcl::cdp call $p Page.navigate [ztcl::json object url [jstr "$base/playground/$name"]]
    waitJS {(document.getElementById("support")?.textContent ?? "") !== ""}
    ztcl::cdp call $p Page.removeScriptToEvaluateOnNewDocument [ztcl::json object identifier [jstr [dict get $r identifier]]]
    devShot $p $name
    evalJS {document.getElementById("support").textContent}
}

# ---- Bluetooth: a fake heart-rate monitor ----

set fakeBluetooth {(() => {
  class BluetoothRemoteGATTCharacteristic extends EventTarget {
    constructor(service) { super(); this.service = service; this.uuid = "00002a37-0000-1000-8000-00805f9b34fb"; this.value = null; }
    startNotifications() {
      let n = 0;
      const beat = () => { this.value = new DataView(new Uint8Array([0, 60 + n++]).buffer); this.dispatchEvent(new Event("characteristicvaluechanged")); };
      this.timer = setInterval(beat, 20);
      return Promise.resolve(this);
    }
    stopNotifications() { clearInterval(this.timer); return Promise.resolve(this); }
  }
  class BluetoothRemoteGATTService extends EventTarget {
    constructor(device) { super(); this.device = device; this.uuid = "0000180d-0000-1000-8000-00805f9b34fb"; this.isPrimary = true; this.ch = new BluetoothRemoteGATTCharacteristic(this); }
    getCharacteristic() { return Promise.resolve(this.ch); }
  }
  class BluetoothRemoteGATTServer {
    constructor(device) { this.device = device; this.connected = false; this.svc = new BluetoothRemoteGATTService(device); }
    connect() { this.connected = true; return Promise.resolve(this); }
    disconnect() { this.connected = false; clearInterval(this.svc.ch.timer); this.device.dispatchEvent(new Event("gattserverdisconnected")); }
    getPrimaryService() { return Promise.resolve(this.svc); }
  }
  class BluetoothDevice extends EventTarget {
    constructor() { super(); this.id = "fake"; this.name = "Fake HRM"; this.gatt = new BluetoothRemoteGATTServer(this); }
  }
  class Bluetooth extends EventTarget {
    requestDevice(o) { window.__asked = (window.__asked || 0) + 1; window.__options = JSON.stringify(o); return Promise.resolve(new BluetoothDevice()); }
  }
  Object.defineProperty(Navigator.prototype, "bluetooth", { configurable: true, get: () => (window.__bt ??= new Bluetooth()) });
})();}

set say [open_page bluetooth.html $fakeBluetooth]
check "bluetooth: the page is ready" [regexp {^Ready\.} $say] $say
check "bluetooth: no request before a click" [expr {[evalJS {window.__asked}] in {{} 0}}]
evalJS {document.getElementById("go").click()}
set beat [waitJS {Number(document.getElementById("bpm").textContent) >= 63}]
check "bluetooth: the rate of the notifications" $beat [text bpm]
set opt [evalJS {window.__options}]
check "bluetooth: the filter of the request" [expr {$opt eq {{"filters":[{"services":["heart_rate"]}]}}}] $opt
evalJS {document.getElementById("stop").click()}
waitJS {document.getElementById("out").textContent.includes("disconnected")}
set out [text out]
check "bluetooth: the output" [expr {$out eq "device: Fake HRM\nnotifications on\ndisconnected\n"}] [jstr $out]
set errs [pageErrors]
check "bluetooth: no page errors" [expr {![llength $errs]}] [join $errs "; "]

# A browser with no Web Bluetooth.
set say [open_page bluetooth.html {Object.defineProperty(Navigator.prototype, "bluetooth", { configurable: true, get: () => undefined });}]
check "bluetooth: the text for a browser without the API" [regexp {has no Web Bluetooth} $say] $say
check "bluetooth: the buttons are off without the API" [is [evalJS {document.getElementById("go").disabled}]]

# ---- Gamepad: a fake pad with the left stick to the right ----

set fakePad {(() => {
  const pad = () => ({ id: "Fake Pad (STANDARD GAMEPAD)", index: 0, connected: true, timestamp: performance.now(), mapping: "standard",
    axes: [1, 0, 0, 0], buttons: Array.from({ length: 17 }, (_, i) => ({ pressed: i === 0, touched: i === 0, value: i === 0 ? 1 : 0 })), touches: [] });
  Navigator.prototype.getGamepads = function () { window.__reads = (window.__reads || 0) + 1; return [pad(), null, null, null]; };
})();}

set say [open_page gamepad.html $fakePad]
check "gamepad: the page is ready" [regexp {^Ready\.} $say] $say
check "gamepad: no poll before a click" [expr {[evalJS {window.__reads}] in {{} 0}}]
evalJS {document.getElementById("go").click()}
set moved [waitJS {parseFloat(document.getElementById("ball").style.left) >= 80}]
check "gamepad: the stick moves the ball" $moved [evalJS {document.getElementById("ball").style.left}]
check "gamepad: the buttons" [expr {[text buttons] eq "0"}] [text buttons]
evalJS {document.getElementById("stop").click()}
pause 100
set reads [evalJS {window.__reads}]
pause 200
check "gamepad: stop ends the poll" [expr {[evalJS {window.__reads}] == $reads}]
set errs [pageErrors]
check "gamepad: no page errors" [expr {![llength $errs]}] [join $errs "; "]

# ---- MIDI: a fake keyboard and synthesizer ----

set fakeMidi {(() => {
  class MIDIInputMap extends Map {}
  class MIDIOutputMap extends Map {}
  class MIDIInput extends EventTarget {
    constructor() { super(); Object.assign(this, { id: "in1", name: "Fake Keys", manufacturer: "Fake", type: "input", version: "1", state: "connected", connection: "closed" }); }
    open() { this.connection = "open"; return Promise.resolve(this); }
  }
  class MIDIOutput extends EventTarget {
    constructor() { super(); Object.assign(this, { id: "out1", name: "Fake Synth", manufacturer: "Fake", type: "output", version: "1", state: "connected", connection: "closed" }); window.__sent = []; }
    send(d) { window.__sent.push(Array.from(d)); }
  }
  class MIDIAccess extends EventTarget {
    constructor() { super(); this.inputs = new MIDIInputMap([["in1", new MIDIInput()]]); this.outputs = new MIDIOutputMap([["out1", new MIDIOutput()]]); this.sysexEnabled = false; }
  }
  const MME = window.MIDIMessageEvent ?? class MIDIMessageEvent extends Event { constructor(t, i) { super(t); this.data = i.data; } };
  window.__play = (bytes) => { const e = new MME("midimessage", { data: new Uint8Array(bytes) }); window.__access.inputs.get("in1").dispatchEvent(e); };
  Navigator.prototype.requestMIDIAccess = function () { window.__asked = (window.__asked || 0) + 1; return Promise.resolve(window.__access ??= new MIDIAccess()); };
})();}

set say [open_page midi.html $fakeMidi]
check "midi: the page is ready" [regexp {^Ready\.} $say] $say
check "midi: no request before a click" [expr {[evalJS {window.__asked}] in {{} 0}}]
evalJS {document.getElementById("go").click()}
waitJS {document.getElementById("out").textContent.includes("play to")}
set out [text out]
check "midi: the ports" [expr {$out eq "inputs: 1, outputs: 1\nlisten: Fake Keys\nplay to: Fake Synth\n"}] [jstr $out]
evalJS {for (const t of ["pointerdown", "pointerup"]) document.getElementById("k64").dispatchEvent(new PointerEvent(t))}
waitJS {window.__sent.length >= 2}
set sent [evalJS {JSON.stringify(window.__sent.slice(0, 2))}]
check "midi: a key of the page plays a note" [expr {$sent eq "\[\[144,64,100\],\[128,64,0\]\]"}] [evalJS {JSON.stringify(window.__sent)}]
evalJS {window.__play([0x90, 67, 80])}
set lit [waitJS {document.getElementById("k67").classList.contains("on")}]
check "midi: a note of the keyboard lights its key" $lit
set errs [pageErrors]
check "midi: no page errors" [expr {![llength $errs]}] [join $errs "; "]

# ---- Microphone: the fake device of Chromium ----

set say [open_page mic.html {}]
check "mic: the page is ready" [regexp {^Ready\.} $say] $say
evalJS {document.getElementById("go").click()}
set heard [waitJS {parseFloat(document.getElementById("bar").style.width) > 0}]
check "mic: the bar shows the level of the fake microphone" $heard [text level]
check "mic: the output" [string match "listen: mic1 at default*" [text out]] [jstr [text out]]
evalJS {document.getElementById("stop").click()}
pause 100
set lvl [text level]
pause 200
check "mic: stop ends the blocks" [expr {[text level] eq $lvl}] [text level]
set errs [pageErrors]
check "mic: no page errors" [expr {![llength $errs]}] [join $errs "; "]

done [expr {$failed ? 1 : 0}]
