# foobar::greet

Gives a greeting for a name.

```tcl
foobar::greet WHO
```

| Argument | Meaning |
|---|---|
| `WHO` | The name to greet. |

The result is the text `hello, WHO`.

```tcl
package require github.com/me/foobar
foobar::greet you
```
