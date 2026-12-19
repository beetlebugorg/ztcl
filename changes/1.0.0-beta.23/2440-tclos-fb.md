- **The Tcl OS has a framebuffer driver for the Raspberry Pi** (#2440): `src/uk/pi/fb.zig` allocates a framebuffer of 32-bit pixels with the mailbox of the firmware, 800 by 480 by default or the size of the display, and gives its address, pitch, and pixel format to an embedder such as the framebuffer output of ztk.
<!-- area: Platforms -->
