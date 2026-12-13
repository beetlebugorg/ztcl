- **Windows path rules in a root:** a name loses the dots and spaces at its end, as Win32 does, so `open {a. } w` opens `a`; a path with `//?/` keeps them and gets an error, as before. `file normalize` of a drive other than the drive of the root gives text from the top of that drive (`A:foo` is `A:/foo`), as tclsh.
<!-- area: Platforms -->
