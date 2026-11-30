# French. The singular is also the form of 0.
msgcat::mcset fr "Hello, %1\$s!" "Bonjour, %1\$s !"
msgcat::mcset fr messages.one "Vous avez %d nouveau message."
msgcat::mcset fr messages.other "Vous avez %d nouveaux messages."
msgcat::mcset fr "Today is %s." "Nous sommes le %s."
msgcat::mcset fr date.format "%A %e %B %Y"

# The names of clock format -locale fr.
namespace eval ::tcl::clock {
    ::msgcat::mcset fr DAYS_OF_WEEK_FULL {dimanche lundi mardi mercredi jeudi vendredi samedi}
    ::msgcat::mcset fr MONTHS_FULL {janvier février mars avril mai juin juillet août septembre octobre novembre décembre}
}
