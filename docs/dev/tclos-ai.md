# Plan: an AI at the first boot of TclOS

The goal: a person boots a new TclOS card, types or talks to an AI, and builds an OS of their own from ztcl and ztk scripts. The services of the programs are in [src/uk/services.md](../../src/uk/services.md).

## What the first boot shows

1. TclOS starts the **Workshop**, a ztk app on the card.
2. At the first boot, the Workshop asks for the Wi-Fi and a key of the API, with the on-screen keyboard. It writes them to the card.
3. The person types a request, or holds a button and talks.
4. The model answers with a program: a manifest and a script. The Workshop shows the services that the program asks for, and the person grants them.
5. The program runs in a child interpreter with only those capabilities. An error goes back to the model, which sends a new version.
6. A program that works is kept on the card. The person can pin it to the home screen, or make it the program that starts at boot. Thus the person builds the OS.

## What exists

| Part | State |
|---|---|
| ztcl and ztk on the board, with the GPU and the framebuffer | Works (the GPU still hangs, #2440) |
| Wi-Fi, DHCP, UDP, the push of a kernel and a script | Works |
| A/B boot with a trial | Works |
| A TLS client with the roots and x509 (`src/tls/`), `http.tcl` | Works on a host OS |
| The on-screen keyboard (ztk `src/osk/`) | Works |
| The touch screen | Works |
| TCP, DNS, a source of entropy on the board | Missing |
| Files on the card: make, write, list | Missing (only a write in place) |
| A USB keyboard, a USB microphone | Missing |
| Sound out | Partly (`pwm.zig`) |

## Steps

Each step ends with a test on the board.

1. **TCP and DNS** in `src/uk/pi/net.zig`: a client socket with a window, a send again after a timeout, and a close; DNS over UDP to the server of DHCP.
2. **Entropy**: the hardware RNG of the BCM2710, for the keys of TLS.
3. **A socket channel** of ztcl on the TCP of the board, so that `socket`, `fileevent`, and `http.tcl` work, with the socket policy of the embedder.
4. **TLS on the board**: the TLS client of ztcl on that channel, with the roots in the image. Test: `http::geturl https://…` from the board.
5. **The client of the model**: a Tcl package `ztcl::ai` that sends the messages and gets the answer of the Messages API of Claude. The key comes from the card, never from the image.
6. **The Workshop**: a ztk app with the conversation, the on-screen keyboard, the grant screen, the list of programs, and a view of the code. It runs on a desktop too, for quick work.
7. **Files on the card**: make, write, rename, and list files on the FAT of the card, for the programs, the settings, and the shared library.
8. **The run of a program**: a child interpreter from the manifest, the trial and the keep of a version, and the errors back to the model.
9. **USB**: the host driver of the Pi (DWC2), then a HID keyboard and a gamepad.
10. **Voice**: a USB microphone (USB audio), then the speech to text of an API. Sound out for the answers.
11. **The services** of `services.md` that remain: `audio`, the gamepad events, `bt`.

## Who does what

- **The coordinator (this plan):** steps 1 to 5 and 7 to 10, in `src/uk/`.
- **The ztk session (support):** the Workshop app (step 6), on a desktop with the TLS of the host, then on the board.
- **The ztcl session (support):** `ztcl::ai` (step 5) on a host, with tests that need no network.

## The model and the key

- The default model is the newest Claude model. The Workshop has a setting for it.
- The key stays on the card, in a settings file of the Workshop. It never goes into the image, a log, the stats, or the conversation with the model.
