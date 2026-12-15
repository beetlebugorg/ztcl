# The command reference: ztcl::board::lcd. The format is in
# docs/dev/reference-format.md.

command ztcl::board::lcd {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::lcd SUBCOMMAND ?ARG ...?}
    summary {Writes on the character display and the graphics of a board that has one.}
    description {
        The board needs a display: `cr10v3` has one with an ST7920 chip, 4 rows of 16 characters, and 128 by 64 pixels. Another board gives an error.

        `puts lcd TEXT` writes text at the place that `clear` and `goto` set. The graphics commands draw in a frame that the display shows only after `show`. On the fake board, `ztcl::avr::fake lcd` gives the 4 text lines, and `ztcl::avr::fake pixels` gives the rows that `show` sent, as 32 hex digits each.
    }
    page modules/avr/
    example {ztcl::board::lcd clear; puts lcd hi; lindex [ztcl::avr::fake lcd] 0} hi
    error {ztcl::board::lcd nope} {usage: ztcl::board::lcd clear|goto|pixel|line|fill|rect|circle|arc|invert|text|show ...} NONE
    subcommand clear {
        synopsis {ztcl::board::lcd clear}
        summary {Clears the text and moves to row 0, column 0.}
        description {The graphics stay.}
        returns {An empty string.}
        example {puts lcd hi; ztcl::board::lcd clear; ztcl::avr::fake lcd} {{} {} {} {}}
        error {ztcl::board::lcd clear 1} {usage: ztcl::board::lcd clear} NONE
    }
    subcommand goto {
        synopsis {ztcl::board::lcd goto ROW COL}
        summary {Moves the place of the text.}
        description {ROW is 0 to 3 and COL is 0 to 15. The chip addresses 2 characters at a time, so an odd COL writes a space at COL - 1.}
        returns {An empty string.}
        example {ztcl::board::lcd clear; ztcl::board::lcd goto 1 2; puts lcd hi; lindex [ztcl::avr::fake lcd] 1} {  hi}
        error {ztcl::board::lcd goto 4 0} {no such place on the display: row 0 to 3, column 0 to 15} NONE
        error {ztcl::board::lcd goto 1} {usage: ztcl::board::lcd goto ROW COL} NONE
    }
    subcommand pixel {
        synopsis {ztcl::board::lcd pixel X Y ON}
        summary {Sets or clears one pixel of the frame.}
        description {X is 0 to 127 and Y is 0 to 63. The pixel is set when ON is not 0. The display changes at `show`.}
        returns {An empty string.}
        example {ztcl::board::lcd fill 0; ztcl::board::lcd pixel 3 4 1; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 4] 0 1} 10
        error {ztcl::board::lcd pixel 128 0 1} {no such pixel on the display: x 0 to 127, y 0 to 63} NONE
        error {ztcl::board::lcd pixel 1 1} {usage: ztcl::board::lcd pixel X Y ON} NONE
    }
    subcommand line {
        synopsis {ztcl::board::lcd line X0 Y0 X1 Y1 ON}
        summary {Draws a line in the frame.}
        description {Both ends are drawn. The line is the one of Bresenham, as the chip draws it.}
        returns {An empty string.}
        example {ztcl::board::lcd fill 0; ztcl::board::lcd line 0 0 7 0 1; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 0] 0 1} ff
        error {ztcl::board::lcd line 0 0 1 1} {usage: ztcl::board::lcd line X0 Y0 X1 Y1 ON} NONE
        error {ztcl::board::lcd line 0 0 200 1 1} {no such pixel on the display: x 0 to 127, y 0 to 63} NONE
    }
    subcommand fill {
        synopsis {ztcl::board::lcd fill ON}
        summary {Sets or clears each pixel of the frame.}
        description {The frame is set when ON is not 0.}
        returns {An empty string.}
        example {ztcl::board::lcd fill 1; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 63] 0 1} ff
        error {ztcl::board::lcd fill} {usage: ztcl::board::lcd fill ON} NONE
    }
    subcommand rect {
        synopsis {ztcl::board::lcd rect X Y W H ?-fill?}
        summary {Draws a rectangle in the frame.}
        description {The top left corner is at X, Y. A part outside the display is left out.}
        returns {An empty string.}
        option -fill {
            type flag
            summary {Fills the rectangle in place of its outline.}
            description {The flag comes last.}
            example {ztcl::board::lcd fill 0; ztcl::board::lcd rect 0 0 4 4 -fill; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 2] 0 1} f0
            noerrors {The flag takes no value, and the errors of the subcommand cover the rest.}
        }
        example {ztcl::board::lcd fill 0; ztcl::board::lcd rect 0 0 4 4; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 0] 0 1} f0
        error {ztcl::board::lcd rect 1 2 3} {usage: ztcl::board::lcd rect X Y W H ?-fill?} NONE
    }
    subcommand circle {
        synopsis {ztcl::board::lcd circle X Y R ?-fill?}
        summary {Draws a circle in the frame.}
        description {The center is at X, Y. The circle uses the midpoint algorithm. A part outside the display is left out.}
        returns {An empty string.}
        option -fill {
            type flag
            summary {Fills the circle in place of its outline.}
            description {The flag comes last.}
            example {ztcl::board::lcd fill 0; ztcl::board::lcd circle 8 8 3 -fill; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 8] 0 3} 07f0
            noerrors {The flag takes no value, and the errors of the subcommand cover the rest.}
        }
        example {ztcl::board::lcd fill 0; ztcl::board::lcd circle 8 8 3; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 5] 0 3} 01c0
        error {ztcl::board::lcd circle 1 2} {usage: ztcl::board::lcd circle X Y R ?-fill?} NONE
    }
    subcommand arc {
        synopsis {ztcl::board::lcd arc X Y R START EXTENT}
        summary {Draws a part of a circle in the frame.}
        description {The angles are in degrees, with 0 at 3 o'clock, as the arc of Tk. A positive EXTENT turns counterclockwise.}
        returns {An empty string.}
        example {ztcl::board::lcd fill 0; ztcl::board::lcd arc 8 8 3 0 90; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 5] 0 3} 00c0
        error {ztcl::board::lcd arc 1 2 3} {usage: ztcl::board::lcd arc X Y R START EXTENT} NONE
    }
    subcommand invert {
        synopsis {ztcl::board::lcd invert X Y W H}
        summary {Flips each pixel of a rectangle of the frame.}
        description {A part outside the display is left out.}
        returns {An empty string.}
        example {ztcl::board::lcd fill 0; ztcl::board::lcd invert 0 0 4 1; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 0] 0 1} f0
        error {ztcl::board::lcd invert 1 2 3} {usage: ztcl::board::lcd invert X Y W H} NONE
    }
    subcommand text {
        synopsis {ztcl::board::lcd text X Y STRING ?-font small|big?}
        summary {Draws a string in the frame.}
        description {The top left corner is at X, Y. The small font is 7 pixels high. The big font is the small font at 2 times. A character past the right edge is left out.}
        returns {An empty string.}
        option -font {
            type choice
            value NAME
            default small
            values {small big}
            choice small {The font of 7 pixels.}
            choice big {The small font at 2 times.}
            summary {Gives the font of the string.}
            description {The default is `small`.}
            example {ztcl::board::lcd fill 0; ztcl::board::lcd text 0 0 I -font big; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 0] 0 1} fc
            error {ztcl::board::lcd text 0 0 a -font huge} {no font "huge": the fonts are small and big} NONE
        }
        example {ztcl::board::lcd fill 0; ztcl::board::lcd text 0 0 I; ztcl::board::lcd show; string range [lindex [ztcl::avr::fake pixels] 0] 0 1} e0
        error {ztcl::board::lcd text 0 0} {usage: ztcl::board::lcd text X Y STRING ?-font small|big?} NONE
    }
    subcommand show {
        synopsis {ztcl::board::lcd show}
        summary {Sends the frame to the display.}
        description {The text place goes to row 0, column 0: use `goto` after a show. A full frame takes about 90 ms on the chip.}
        returns {An empty string.}
        example {ztcl::board::lcd fill 0; ztcl::board::lcd show; llength [ztcl::avr::fake pixels]} 64
        error {ztcl::board::lcd show 1} {usage: ztcl::board::lcd show} NONE
    }
}
