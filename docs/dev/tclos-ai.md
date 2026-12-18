# Plan: an AI at the first boot of TclOS

The goal: a person boots a new TclOS card, types or talks to an AI, and builds an OS of their own from ztcl and ztk scripts. The services of the programs are in [src/uk/services.md](../../src/uk/services.md).

## What the first boot shows

1. TclOS starts the **Workshop**, a ztk app on the card.
2. At the first boot, the Workshop asks for the Wi-Fi and a key of the API, with the on-screen keyboard. It writes them to the card.
3. The person types a request, or holds a button and talks.
4. The model answers with a program: a manifest and a script. The Workshop shows the services that the program asks for, and the person grants them.
5. The program runs in a child interpreter with only those capabilities. An error goes back to the model, which sends a new version.
6. A program that works is kept on the card. The person can pin it to the home screen, or make it the program that starts at boot. Thus the person builds the OS.

## Security

A program from a model is code that nobody read. So each program runs in its own VM, and the OS trusts no program.

- **A hypervisor at EL2.** The four Cortex-A53 cores of the Pi Zero 2 W have the virtualization extensions. TclOS runs at EL2. Each program runs at EL1 in a VM of its own, with its own ztcl, and with stage 2 page tables that map only its own memory.
- **No device in a VM.** A VM has no MMIO of the board. It reaches each granted service through one shared ring with TclOS, and TclOS checks each request against the manifest. A service that is not granted has no ring.
- **The key of the API stays in TclOS.** A program asks the model through the `ai` service. It never sees the key, the Wi-Fi password, or the files of another program.
- **Limits in each VM:** the compute limit, the memory limit, and a time slice. A program that hangs or crashes ends its own VM, and nothing else.
- **The Workshop is a program too**, with more grants: the model, the list of programs, and the grants of the others. It also runs in a VM.
- **The boot is checked.** The A/B boot keeps a hash of each kept image. A changed image does not start.

## Memory

The board has 512 MB, shared with the GPU. A VM must be small, so that the person can keep many programs open.

- **Targets:** TclOS with the Wi-Fi, TLS, and the GPU in 24 MB; a VM with ztcl and a small ztk program in 4 MB; the Workshop in 16 MB.
- **One copy of the code.** The code of ztcl and ztk is the same in each VM: stage 2 maps the same read-only pages into each VM. Only the data of a VM is its own.
- **No large static buffers.** Each buffer has a size from a measurement on the board, and a line in the stats. Network rings are small (TCP: 96 KB for 4 sockets).
- **Measure each step.** The stats stream gives the memory of TclOS and of each VM, and each step of this plan records its numbers.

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
7. **Files on the card**, in two places:
   - **The store** (`src/uk/pi/store.zig`): the state of the OS (settings, the key, the programs and their versions) in one file, `TCLOS.DAT`, as a journal with a CRC on each record. A power cut never harms it or the boot partition, and the RAM holds only an index.
   - **A FAT32 driver** with writes, for the shared library (`audio/`, `images/`, `documents/`), so that a PC reads the files of the person from the card. No ext4: the firmware of the Pi boots only from FAT, and ext4 adds code and memory for Linux access alone.
   - **The card host.** The card and the Wi-Fi share the Arasan host by a switch of the pins, so a write of the card stops the Wi-Fi. First, the store mounts at boot before the Wi-Fi, and its writes go in short windows. Then a driver of the second host of the Pi (SDHOST) gives the card its own host, and the two work at the same time.
   - **The files of a program**: a `memfs` root for each program, loaded from its prefix in the store, with each change written back (`Hooks.changed`). The bytes count in the memory limit of the program.
   - **The DNS of the network first, encrypted when it can be.** The resolver of TclOS (`netfd.resolve`) uses the DNS server that DHCP gives (option 6) first:
     0. When DHCP gives option 162 (DNR, RFC 9463), each query goes to the encrypted resolver that it names, such as `dns.nextdns.io/ID`. A router with custom DHCP options (dnsmasq, OpenWrt) can give it, so no board needs a setting.
     1. Else, at the join, it asks that server for `_dns.resolver.arpa` (type SVCB, RFC 9462). When the server names an encrypted resolver at its own address, each query goes there as DNS over HTTPS (RFC 8484).
     2. Else, when the server is a known public resolver, each query goes to the DNS over HTTPS of the same provider, as browsers do: Cloudflare (1.1.1.1), Google (8.8.8.8), Quad9 (9.9.9.9), and NextDNS (45.90.28.0/24, 45.90.30.0/24). NextDNS needs the ID of the profile (`dns.nextdns.io/ID`), so the filters of the person stay on: the setup of TclOS asks for it. With no ID, the queries stay plain to the server, and the filters stay on.
     3. Else each query goes to that server as plain DNS, as now.
     4. When the server of DHCP gives no answer, each query goes over HTTPS to 1.1.1.1, then to 8.8.8.8. TLS checks the name `cloudflare-dns.com` (or `dns.google`) in the certificate.
     - One HTTPS connection stays open for all queries, and answers stay in a cache for their TTL. SNTP needs no name. A program sees no change: `socket` and `http::geturl` resolve through the same table.
8. **The run of a program**: a child interpreter from the manifest, the trial and the keep of a version, and the errors back to the model.
9. **USB**: the host driver of the Pi (DWC2), then a HID keyboard and a gamepad.
10. **Voice: always on, and it costs nothing until it must.** The board listens all the time, and each stage below runs only when the stage before it fires. The audio never leaves the board, and no stage calls the model until the last one.
    1. **The microphone**: an I2S MEMS microphone (such as the INMP441) on the PCM pins (GPIO 18 to 20), with DMA into a ring of 2 s in RAM. It needs no USB. A USB microphone comes after step 9.
    2. **Voice activity** on the core of the sound, each 10 ms frame: the energy and the zero crossings against a floor that follows the room. Silence costs almost no CPU.
    3. **The wake word**, only during speech: a small keyword model (MFCC features, a small CNN, under 100 KB) for "TclOS", or a name that the person picks.
    4. **Local commands**, after the wake word: a small grammar ("stop", "run drums", "louder", "what time is it") that TclOS runs with no model.
    5. **Speech to text on the board**, only for speech that is for the AI: a small model (Whisper tiny in int8, about 40 MB, or smaller), on the cores and the QPU.
    6. **The model gets text**, never audio, and only when the person addressed it and no local command matched.
    - **Privacy rules:**
      - No audio leaves the board, and no audio goes to the card. The ring stays in RAM and is overwritten after 2 s.
      - Only text goes out, and only after the wake word. The strip shows the text before it goes; a tap or "cancel" in 2 s stops it.
      - Mute takes the power from the microphone (a GPIO line), so no code can listen while it is muted. The strip shows the state at all times: muted, listening, heard, thinking.
      - A program never gets the microphone. It gets only the text of a command that is for it, through its grant `voice`.
      - The local stages keep no log of what they heard.
    - Tcl: `tclos::voice listen -command CB` gives the events `wake`, `command TEXT` (matched local), `partial TEXT`, `final TEXT` (for the AI), and `error MSG`. `tclos::voice start` and `stop` give push to talk with the same events.
    - Sound out for the answers.
11. **The services** of `services.md` that remain: `audio`, the gamepad events, `bt`.
12. **The hypervisor**: TclOS at EL2, programs in VMs at EL1, the service rings, and the shared read-only code pages. The Workshop moves into a VM.
13. **The memory budget**: measure TclOS and a VM on the board, and cut until the targets hold.

## Who does what

- **The coordinator (this plan):** steps 1 to 5 and 7 to 10, in `src/uk/`.
- **The ztk session (support):** the Workshop app (step 6), on a desktop with the TLS of the host, then on the board.
- **The ztcl session (support):** `ztcl::ai` (step 5) on a host, with tests that need no network.

## The model and the key

- The default model is the newest Claude model. The Workshop has a setting for it.
- The key stays on the card, in a settings file of the Workshop. It never goes into the image, a log, the stats, or the conversation with the model.
