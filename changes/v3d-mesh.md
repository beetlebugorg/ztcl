<!-- area: Raspberry Pi -->
- **The driver of the GPU of the Pi Zero 2 W draws triangles that stay in memory.** `drawMesh` in `src/uk/pi/v3d.zig` draws many triangles in one job, with smooth edges when asked. A picture that moves or changes its colors needs no new corners.
