<!-- area: Speed -->
- **Speech to text is much faster, and a release program can do live text.** A release for x86-64 used no fused multiply-add of the CPU, so a pass took more time than the audio. The program now picks its loops for the CPU when it runs. (ztcl#2012)
- **`ztcl::speech load -weights int8` turns all the big matrices into int8.** The feed-forward layers, most of the weights, stayed as in the file. (ztcl#2012)
- **The final text of `MODEL stream` comes sooner after the voice stops.** A partial pass that still runs then stops, and each pass uses the text of the pass before it. (ztcl#2012)
- `-threads` of a speech or tensor command is the most threads of its work, also after a command with more threads.
