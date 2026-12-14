# The shapes of the drawing API, clipped at the edge of the display.
namespace import ztcl::board::*
lcd rect 2 2 20 10
lcd rect 4 4 6 4 -fill
lcd circle 40 20 8
lcd circle 60 20 5 -fill
lcd circle 125 60 10
lcd arc 90 30 12 0 90
lcd arc 90 30 9 200 -120
lcd rect -5 50 20 30
lcd invert 0 0 30 16
lcd show
