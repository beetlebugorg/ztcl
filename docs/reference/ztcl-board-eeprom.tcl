# The command reference: ztcl::board::eeprom. The format is in
# docs/dev/reference-format.md.

command ztcl::board::eeprom {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::eeprom SUBCOMMAND ADDR ?BYTE?}
    summary {Reads and writes bytes of the EEPROM.}
    description {The size is a fact of the board: 4096 bytes on `cr10v3`. A byte that was never written reads as 255.}
    page modules/avr/
    example {ztcl::board::eeprom write 0 7; ztcl::board::eeprom read 0} 7
    error {ztcl::board::eeprom nope 0} {usage: ztcl::board::eeprom read|write ADDR ...} NONE
    subcommand read {
        synopsis {ztcl::board::eeprom read ADDR}
        summary {Reads one byte.}
        description {A byte that was never written is 255.}
        returns {The byte, 0 to 255.}
        example {ztcl::board::eeprom read 100} 255
        error {ztcl::board::eeprom read 4096} {EEPROM address out of range: 4096} NONE
    }
    subcommand write {
        synopsis {ztcl::board::eeprom write ADDR BYTE}
        summary {Writes one byte.}
        description {Only the low 8 bits of BYTE count.}
        returns {An empty string.}
        example {ztcl::board::eeprom write 1 258; ztcl::board::eeprom read 1} 2
        error {ztcl::board::eeprom write -1 0} {EEPROM address out of range: -1} NONE
    }
}
