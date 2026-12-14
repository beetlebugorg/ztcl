# Lines in each direction, a fill, and a show of changed rows only.
namespace import ztcl::board::*

lcd fill 1
lcd show
lcd fill 0
lcd line 64 32 100 40 1
lcd line 64 32 70 0 1
lcd line 64 32 0 50 1
lcd line 64 32 20 33 1
lcd line 5 5 5 5 1
set y 60
lcd line [expr {$y - 60}] $y 127 [expr {$y + 3}] 1
lcd line 64 32 100 40 0
lcd show
puts lcd "after show"
lcd pixel 3 4 1
lcd show
puts "shown"
