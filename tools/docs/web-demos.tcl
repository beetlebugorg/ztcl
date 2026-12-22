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

source [file join [file dirname [info script]] playground.tcl]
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

# ---- Serial: a fake printer that answers M115 ----

# The port has streams of the browser, so the bridge reads and writes them
# as it does with a real port. The reply comes in pieces that end in the
# middle of a line. window.__silent leaves out the line ok.
set fakeSerial {(() => {
  class SerialPort extends EventTarget {
    constructor() { super(); this.connected = true; this.readable = null; this.writable = null; }
    getInfo() { return { usbVendorId: 0x1d50, usbProductId: 0x614e }; }
    open(o) {
      window.__opened = JSON.stringify(o);
      let out;
      this.readable = new ReadableStream({ start: (c) => { out = c; } });
      let got = "";
      this.writable = new WritableStream({ write: (bytes) => {
        got += new TextDecoder().decode(bytes);
        window.__got = got;
        if (!got.endsWith("\n")) return;
        const reply = ["FIRMWARE_NAME:Fa", "ke 1.0\r\nCap:EEPROM:1\r", ...(window.__silent ? ["\n"] : ["\no", "k\r\n"])];
        for (const s of reply) out.enqueue(new TextEncoder().encode(s));
      } });
      return Promise.resolve();
    }
    close() {
      if (this.readable.locked || this.writable.locked) return Promise.reject(new TypeError("a stream has a lock"));
      this.readable = this.writable = null;
      window.__closed = (window.__closed || 0) + 1;
      return Promise.resolve();
    }
  }
  class Serial extends EventTarget {
    getPorts() { return Promise.resolve([]); }
    requestPort(o) {
      window.__asked = (window.__asked || 0) + 1;
      if (window.__cancel) return Promise.reject(new DOMException("No port selected by the user.", "NotFoundError"));
      return Promise.resolve(new SerialPort());
    }
  }
  Object.defineProperty(Navigator.prototype, "serial", { configurable: true, get: () => (window.__serial ??= new Serial()) });
})();}

set say [open_page serial.html $fakeSerial]
check "serial: the page is ready" [regexp {^Ready\.} $say] $say
check "serial: no request before a click" [expr {[evalJS {window.__asked}] in {{} 0}}]
evalJS {document.getElementById("baud").value = "250000"; document.getElementById("go").click()}
waitJS {window.__closed === 1}
set out [text out]
check "serial: the lines of the reply" [expr {$out eq "> M115\nFIRMWARE_NAME:Fake 1.0\nCap:EEPROM:1\nok\n"}] [jstr $out]
check "serial: the port gets the command" [expr {[evalJS {window.__got}] eq "M115\n"}] [jstr [evalJS {window.__got}]]
set opt [evalJS {JSON.parse(window.__opened).baudRate}]
check "serial: the baud rate of the page" [expr {$opt == 250000}] [evalJS {window.__opened}]
# A printer that gives no ok: the script closes the port after 5 s.
evalJS {window.__silent = true; document.getElementById("go").click()}
waitJS {window.__closed === 2}
set out [text out]
check "serial: a reply with no ok" [expr {$out eq "> M115\nFIRMWARE_NAME:Fake 1.0\nCap:EEPROM:1\nno ok after 5 s\n"}] [jstr $out]
evalJS {window.__cancel = true; document.getElementById("go").click()}
waitJS {document.getElementById("out").textContent.includes("No port")}
check "serial: a cancel of the chooser" [string match "*No port selected by the user.*" [text out]] [jstr [text out]]
set errs [pageErrors]
check "serial: no page errors" [expr {![llength $errs]}] [join $errs "; "]

set say [open_page serial.html {Object.defineProperty(Navigator.prototype, "serial", { configurable: true, get: () => undefined });}]
check "serial: the text for a browser without the API" [regexp {has no Web Serial} $say] $say
check "serial: the button is off without the API" [is [evalJS {document.getElementById("go").disabled}]]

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

# ---- WebSocket: a monitor server in this ztcl sends one fixed sample ----

package require ztcl::websocket
set ::monLog {}
proc monAccept {tok} {
    ztcl::websocket onmessage $tok monHeard
    ztcl::websocket send $tok text {{"t":1,"host":"box","cores":2,"cpu":42.5,"percore":[40.0,45.0],"mem_used":1073741824,"mem_total":4294967296,"rx":2048,"tx":512,"load":[0.5,0.4,0.3],"up":7200,"top":[{"pid":7,"name":"demo","cpu":12.5,"rss":1048576}]}}
}
proc monHeard {tok type data} {
    if {$type eq "close"} {catch {ztcl::websocket close $tok}; return}
    lappend ::monLog $data
}
set mon [ztcl::websocket server 0 monAccept]
set monUrl ws://127.0.0.1:[lindex [fconfigure $mon -sockname] 2]/
set say [open_page websocket.html {}]
check "websocket: the page is ready" [regexp {^Ready\.} $say] $say
evalJS "document.getElementById('url').value = [jstr $monUrl]"
evalJS {document.getElementById("go").click()}
# The page waits in the browser while this ztcl serves, so the wait
# runs the event loop of this ztcl.
proc waitFor {script} {
    set end [expr {[clock milliseconds] + 15000}]
    while {![uplevel 1 $script] && [clock milliseconds] < $end} {
        after 20 {set ::tickDone 1}
        vwait ::tickDone
    }
}
waitFor {expr {[evalJS {document.getElementById("cpuv").textContent}] eq "42.5 %"}}
check "websocket: the page shows the CPU" [expr {[evalJS {document.getElementById("cpuv").textContent}] eq "42.5 %"}] ""
check "websocket: the page shows the memory" [expr {[evalJS {document.getElementById("memv").textContent}] eq "1.0 GB of 4.0 GB"}] [evalJS {document.getElementById("memv").textContent}]
check "websocket: the table has the process" [string match *demo* [evalJS {document.getElementById("procs").textContent}]] ""
check "websocket: the chart has 60 bars" [expr {[evalJS {document.querySelectorAll("#cpuchart .bar").length}] == 60}] ""
evalJS {const r = document.getElementById("rate"); r.value = "500"; r.dispatchEvent(new Event("change"))}
waitFor {expr {[llength $::monLog] > 0}}
check "websocket: the rate command reaches the server" [expr {$::monLog eq {{{"cmd":"rate","ms":500}}}}] [jstr $::monLog]
set errs [pageErrors]
check "websocket: no page errors" [expr {![llength $errs]}] [join $errs "; "]

# ---- tcl_platform of a page (#2539) ----

set v [evalJS {(async () => { const { Interp } = await import("./ztcl.mjs"); const t = await Interp.create(new URL("ztcl-host.wasm", location.href)); return t.eval("list $tcl_platform(os) $tcl_platform(machine) $tcl_platform(pointerSize)").result; })()}]
check "tcl_platform: os web, machine wasm32" [expr {$v eq "web wasm32 4"}] $v

done [expr {$failed ? 1 : 0}]
