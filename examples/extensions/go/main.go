// Two commands of Tcl in Go (docs/project-commands.md).
package main

import (
	"strings"

	"github.com/beetlebugorg/ztcl/sdk/go"
)

// Upper is go::upper TEXT ...
func Upper(args []string) (string, error) {
	return strings.ToUpper(strings.Join(args, " ")), nil
}

// Count is go::count LIST: calls back into Tcl.
func Count(args []string) (string, error) {
	return ztcl.Eval("llength {" + strings.Join(args, " ") + "}")
}

func init() {
	ztcl.Command("upper", Upper)
	ztcl.Command("count", Count)
}

func main() {}
