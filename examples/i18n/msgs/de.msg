# German.
msgcat::mcset de "Hello, %1\$s!" "Hallo, %1\$s!"
msgcat::mcset de messages.one "Sie haben %d neue Nachricht."
msgcat::mcset de messages.other "Sie haben %d neue Nachrichten."
msgcat::mcset de "Today is %s." "Heute ist %s."
msgcat::mcset de date.format "%A, %e. %B %Y"

# The names of clock format -locale de.
namespace eval ::tcl::clock {
    ::msgcat::mcset de DAYS_OF_WEEK_FULL {Sonntag Montag Dienstag Mittwoch Donnerstag Freitag Samstag}
    ::msgcat::mcset de MONTHS_FULL {Januar Februar März April Mai Juni Juli August September Oktober November Dezember}
}
