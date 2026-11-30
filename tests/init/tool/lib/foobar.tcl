# The logic of foobar. It uses no host access.
namespace eval foobar {
    namespace export greet
}
proc foobar::greet {who} {
    return "hello, $who"
}
