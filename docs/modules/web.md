# Module web

The commands `web::` give a script in the browser the Web APIs of the page through one bridge. The bridge calls a member of an API only when the table of the Web IDL of the specs lists it, and it converts each value by the type in the table.

```tcl
proc ports {status value} {
    if {$status eq "error"} {puts $value; return}
    foreach port $value {puts [web::call $port getInfo]}
}
set serial [web::root navigator.serial]
web::call $serial getPorts -command ports
web::on $serial connect {puts "connect: [web::call %target getInfo]"}
```

```js
import { Interp } from "./ztcl.mjs";
import * as web from "./ztcl-web.mjs";
const tcl = await Interp.create("ztcl-host.wasm", { allow: ["web:serial"], web });
```

[Web APIs](../web/README.md) has a page for each group, with the support of each browser, and a demo of Web Serial.

## Synopsis

```tcl
web::root NAME
web::get OBJ ATTR
web::set OBJ ATTR VALUE
web::call OBJ METHOD ?ARG ...? ?-command SCRIPT?
web::call -bytes OBJ METHOD ?ARG ...?
web::new INTERFACE ?ARG ...?
web::on OBJ EVENT SCRIPT
web::off OBJ EVENT
web::release OBJ
```

| Command | Result |
|---|---|
| `web::root name` | The handle of a root object, for example `navigator.serial`. |
| `web::get OBJ ATTR` | The value of an attribute. |
| `web::set OBJ ATTR VALUE` | Sets an attribute and gives an empty string. |
| `web::call OBJ METHOD ?ARG ...?` | Calls a method and gives its value. |
| `web::call OBJ METHOD ?ARG ...? -command SCRIPT` | Calls a method that gives a promise, and gives an empty string. The script gets the result later. |
| `web::call -bytes OBJ METHOD ?ARG ...?` | The same, but an argument of a union of text and bytes, such as the data of `WebSocket.send`, is bytes. With no `-bytes`, such an argument is text. |
| `web::new INTERFACE ?ARG ...?` | Makes an object of an interface with a constructor, such as `WebSocket`, and gives its handle. The arguments follow the constructor of the table. |
| `web::on OBJ EVENT SCRIPT` | Runs the script for each event of the type `event` of `obj`. A second `web::on` of the same event replaces the script. |
| `web::off OBJ EVENT` | Ends the script of `web::on`. |
| `web::release OBJ` | Ends the handle and the scripts of `web::on` of the object. |

An object of the page is a handle `webN`. The same object gives the same handle. A handle stays until `web::release` or the end of the interpreter.

## Promises

A call into wasm cannot wait for a promise, so a method that gives a promise needs `-command script`. When the promise ends, the result goes into a queue. `runEvents` of the page runs the script at the global level with two words appended: `ok` and the value, or `error` and the message. A timer of `setTimeout` calls `runEvents` for each result, and `onEvents` gets the result of each run. An error of a bad argument comes at the time of the call.

Each script of a result has its own compute limit: the option `webComputeLimit` of `Interp.create` (1,000,000 compute units by default).

## Events

`web::on` needs an attribute `on<event>` of the type `EventHandler` in the table, for example `onconnect` of `Serial`. Each event goes into the queue of the results of the promises, and `runEvents` runs the script at the global level, with its own compute limit. Before the run, these names in the script get the values of the event, each one as one list element:

| Name | Value |
|---|---|
| `%type` | The type of the event, for example `connect`. |
| `%target` | The handle of the target of the event. For `connect` of `navigator.serial`, it is the port. |
| `%detail` | The `detail` of a `CustomEvent` when it is a string or a number, or an empty string. |
| `%value` | The attribute `value` of the event, or else the attribute `value` of the target, such as the bytes of a `BluetoothRemoteGATTCharacteristic`. The bridge reads it at the time of the event, so a later event does not change it. It is an empty string when neither interface of the table has the attribute. |
| `%data` | The attribute `data` of the event, such as the bytes of a `MIDIMessageEvent`, or an empty string. |
| `%binary` | 1 when the `data` of the event is an `ArrayBuffer` or a view of one, such as a binary message of a `WebSocket`, else 0. |
| `%event` | A handle of the event, such as a `GamepadEvent`, for `web::get`. The handle stays until `web::release`, so a script that uses `%event` releases it. |
| `%%` | One `%`. |

## Wrappers

A group can have commands of its own in the namespace `web::GROUP`, with `-name value` options, `-command` scripts, and channels for streams. The grant of the group adds them. The commands of `web::serial::` are native, and the others are Tcl procs of `src/web/` on the commands of `web::`.

| Group | Commands |
|---|---|
| `serial` | [`web::serial::`](#web-serial): the ports as channels |
| `bluetooth` | [`web::bluetooth::`](web-bluetooth.md): devices, GATT services, reads, writes, and notifications |
| `gamepad` | [`web::gamepad::`](web-gamepad.md): the state of the pads, a poll, the events of a new pad, and rumble |
| `midi` | [`web::midi::`](web-midi.md): the ports, the messages as lists of numbers, and notes |
| `usb` | [`web::usb::`](web-usb.md): the endpoints of a device as a channel, and control transfers |
| `hid` | [`web::hid::`](web-hid.md): input reports to a script, output and feature reports |

## Web Serial

`web::serial::request` and `web::serial::ports` give a serial port of Web Serial as a channel, with the commands of a native serial port:

```tcl
web::serial::request -filters {{usbVendorId 9025}} -command {apply {{status port} {
    if {$status eq "error"} {puts $port; return}
    set f [open $port r+]
    fconfigure $f -mode 115200,n,8,1 -blocking 0 -buffering line
    fileevent $f readable [list apply {{f} {
        while {[gets $f line] >= 0} {puts $line}
    }} $f]
    puts $f M115
}}}
```

| Command | Result |
|---|---|
| `web::serial::request ?-filters LIST? -command SCRIPT` | Shows the port chooser of the browser (`requestPort`). The script gets `ok` and the name of the port, such as `webserial1`, or `error` and the message. A browser shows the chooser only after a gesture of the user, so call it from a script of `dom on` for a click. |
| `web::serial::ports -command SCRIPT` | The ports that the user granted before (`getPorts`). The script gets `ok` and a list of names. |

`open` of the name with `r` or `r+` gives a channel, and `fconfigure $f -mode baud,parity,data,stop` opens the port at that baud. A second `-mode` closes the port and opens it again. `-handshake rtscts` sets the flow control `hardware` for the next `-mode`, and `-ttycontrol {DTR 1 RTS 0 BREAK 0}` sets the signals. `close` closes the port, and a later `open` of the name opens it again.

The bytes of the `ReadableStream` of the port go into the channel as they come, so `gets`, `read`, `eof`, and `fileevent readable` work. A read gives only the bytes that are there, as with `-blocking 0` on a native port, because a call into wasm cannot wait. `fileevent readable` runs once for each chunk of bytes. The output goes to the `WritableStream` at each flush, in order. An error of the browser after the call, such as a lost device, ends the input of the channel, and the next read gives the error. At most 1 MiB waits in a channel. More input ends it with an error.

Web Serial has no mark or space parity, no 5 or 6 data bits, and no `xonxoff`, so these values of `-mode` and `-handshake` give an error. `-ttystatus` and `-xchar` are absent. The same script works with a native port, such as `open /dev/ttyUSB0 r+`. The unit tests run one script against a pseudo-terminal and against a fake port in Node.js (`src/serial_testdata/m115.tcl`).

## Values

| Web IDL type | Tcl value |
|---|---|
| `DOMString`, `USVString`, an enum | a string; an enum value must be one of the enum |
| `boolean` | 0 or 1 (an argument can be any Tcl boolean) |
| an integer type, `double` | a number; an integer argument must be in the range of its type |
| `sequence<T>` | a list |
| a dictionary | a dict of the members; a required member must be in the dict |
| an interface | a handle |
| `BufferSource`, `ArrayBuffer`, `Uint8Array` | a byte array: a string of the characters U+0000 to U+00FF |
| `any` | a string, a number, or for an `ArrayBuffer` a byte array |
| `undefined`, `null` | an empty string |

## Groups

Each interface of the table is in a group. The page grants a group with `allow`, for example `allow: ["web:serial"]`. A member of a group that the page did not grant gives the error `web: the group "serial" is not allowed`. The permission prompts and the user-gesture rules of the browser apply after the grant.

| Group | Spec | Roots and members of `navigator` |
|---|---|---|
| `serial` | [Web Serial API](https://serial.spec.whatwg.org/) | `navigator.serial` |
| `usb` | [WebUSB API](https://usb.spec.whatwg.org/) | `navigator.usb` |
| `bluetooth` | [Web Bluetooth](https://bluetooth.spec.whatwg.org/) | `navigator.bluetooth` |
| `hid` | [WebHID API](https://hid.spec.whatwg.org/) | `navigator.hid` |
| `midi` | [Web MIDI API](https://webaudio.github.io/web-midi-api/) | `navigator` with the method `requestMIDIAccess` |
| `gamepad` | [Gamepad](https://w3c.github.io/gamepad/) | `navigator` with the method `getGamepads`, and `window` with the events `gamepadconnected` and `gamepaddisconnected` |
| `websocket` | [WebSockets](https://websockets.spec.whatwg.org/) | `web::new WebSocket URL ?PROTOCOLS?`; the group also runs the browser backend of [`ztcl::websocket`](websocket.md#in-the-browser) |

The roots `navigator` and `window` have no group. Each of their members has the group of its spec, so `web::call [web::root navigator] getGamepads` needs `web:gamepad`.

The table is `web/webidl-table.mjs`. The generator `tools/wasm/webidl/` writes it from the IDL blocks of the specs in `tools/wasm/webidl/idl/`, one file for each group, with the URL of the spec in the header. `zig build webidl` writes the table again, and `zig build test` checks that the file is the output of the generator. A new API needs a new file of IDL and no new code. The first constructor of an interface gives the arguments of `web::new`. The generator leaves out constants, static members, iterables, and callbacks, so the commands cannot call them. A `maplike` gives `size`, `get`, `has`, `keys`, and `values`, where `keys` and `values` give a list.

## Errors

- A member out of the table: `web: the interface "Serial" has no method "eval"`.
- An error of the browser, such as a `DOMException`: `web: NotFoundError: No port selected by the user.`
- A method that gives a promise, with no `-command`: `web: the method "getPorts" gives a promise: use -command`.
- A write to a port before `-mode`: `web: the port is not open: set -mode first`.
- An attribute of an event handler, such as `onconnect`, gives an error for `web::get` and `web::set`.

## Capability

The commands exist only in `ztcl-host.wasm`, and only with a group of `web:` in `allow`. `ztcl.wasm` has no bridge. The page imports the bridge `web/ztcl-web.mjs`, which imports the table `web/webidl-table.mjs`, and gives it as the option `web`. `ztcl.mjs` does not import the bridge, so a page without a grant loads neither file. Each command costs one compute unit. The option `webRoot` of `Interp.create` sets the global object of the paths of `web::root` (`globalThis` by default).
