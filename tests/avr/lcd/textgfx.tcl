# Text in the graphics, in the small and the big font, clipped at the
# right and the bottom edges.
namespace import ztcl::board::*
set t 215
lcd text 0 0 "Temp: $t C"
lcd text 2 12 "Hello, ztcl!" -font big
lcd text 100 58 "edge 0123"
lcd text 0 30 "{|}~`" -font small
lcd show
