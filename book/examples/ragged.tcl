proc  total {prices} {
  set sum 0
  foreach p   $prices {
      incr sum $p }
  return $sum
}
puts [total {3  4 5}]
