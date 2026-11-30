# i18n-report

A report in English, Spanish, German, French, and Chinese with msgcat: a greeting, a count of new messages with the plural of the language, and a date. The guide page [Translations](https://beetlebug.org/ztcl/i18n/) explains each part.

```sh
ztcl run --lang de Ana 3
ztcl run --lang zh_cn Ana 1 1795996800
LANG=fr_FR.UTF-8 tclsh main.tcl Ana 0
```

| File | What it has |
|---|---|
| `ztcl.project` | The project: `main.tcl`, the folders `lib` and `msgs`, and the capability `clock`, which msgcat needs. |
| `main.tcl` | The option `--lang`, the arguments, and the lines of the report. |
| `lib/report.tcl` | `mcload` of `msgs/`, the plural rule of each language, the greeting, and the date. |
| `msgs/*.msg` | The texts of each locale, and the names of the days and the months for `clock format -locale`. `ROOT.msg` has the texts of the root locale. |

The arguments are a name, a count, and an optional time in seconds. With no `--lang`, the locale is that of msgcat: of `LC_ALL`, `LC_MESSAGES`, or `LANG` under a tclsh, and `c` under `ztcl run`, which has no environment.
