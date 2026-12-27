<!-- area: Compatibility -->
- **Start a program by the path of its link** (#2671): `exec` and `open |` gave the program the path of the link's target, so a shim such as the ones of `mise` acted as another program. With an allowlist or a root folder, the child still gets the real file that the check saw.
