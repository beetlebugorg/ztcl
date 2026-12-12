# The commands of rust/src/lib.rs are in ::rust, and those of go/main.go
# are in ::go.
puts [rust::greet World]
puts [rust::add 1 2 3]
puts [rust::twice ab]
puts [go::upper hello world]
puts [go::count {a b c}]
