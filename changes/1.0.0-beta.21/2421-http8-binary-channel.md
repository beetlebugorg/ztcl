<!-- area: Modules -->
- **http (Tcl 8.6 API):** a binary body that goes to `-channel` keeps
  its bytes on Windows (#2421). The channel gets `-translation binary`,
  as in Tcl, so a LF of the body gets no CR.
