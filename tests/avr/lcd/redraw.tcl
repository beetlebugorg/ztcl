# A screen that redraws in a loop, as a status screen does, and a newline
# at the last row, which goes back to the first.

namespace import ztcl::board::*
set count 0
for {set pass 0} {$pass < 3} {incr pass} {
    lcd goto 1 0
    puts -nonewline lcd "pass $pass n=[expr {$count * 3}]  "
    incr count
}
lcd goto 3 0
puts lcd "last"
puts -nonewline lcd "top"
puts "done"
