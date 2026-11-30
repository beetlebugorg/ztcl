# The logic of {{name}}. It uses no host access.
namespace eval {{name}} {
    namespace export greet
}
proc {{name}}::greet {who} {
    return "hello, $who"
}
