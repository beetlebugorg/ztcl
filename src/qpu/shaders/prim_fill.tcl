# The fill primitive: the color with the weight a.
# Uniforms: r g b a sr sg sb sa af.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set r [qpu uniform]
set g [qpu uniform]
set b [qpu uniform]
set a [qpu uniform]
set sr [qpu uniform]
set sg [qpu uniform]
set sb [qpu uniform]
set sa [qpu uniform]
set af [qpu uniform]
qpu write [over [qpu tile] $r $g $b $a $sr $sg $sb $sa $af]
