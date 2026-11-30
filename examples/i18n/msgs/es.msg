# Spanish.
msgcat::mcset es "Hello, %1\$s!" "¡Hola, %1\$s!"
msgcat::mcset es messages.one "Tienes %d mensaje nuevo."
msgcat::mcset es messages.other "Tienes %d mensajes nuevos."
msgcat::mcset es "Today is %s." "Hoy es %s."
msgcat::mcset es date.format "%A, %e de %B de %Y"

# The names of clock format -locale es.
namespace eval ::tcl::clock {
    ::msgcat::mcset es DAYS_OF_WEEK_FULL {domingo lunes martes miércoles jueves viernes sábado}
    ::msgcat::mcset es MONTHS_FULL {enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre}
}
