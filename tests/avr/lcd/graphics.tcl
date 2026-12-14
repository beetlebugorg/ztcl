# The graphics of the display: a frame, two diagonals, a pixel cleared,
# and text over them.
namespace import ztcl::board::*

lcd fill 0
lcd line 0 0 127 0 1
lcd line 127 0 127 63 1
lcd line 127 63 0 63 1
lcd line 0 63 0 0 1
lcd line 0 0 127 63 1
lcd line 0 63 127 0 1
lcd pixel 64 32 0
lcd pixel 10 10 1
lcd show
puts lcd "dial"
puts "drawn"
