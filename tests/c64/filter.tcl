# The SID filter and notes: the mode bits, the cutoff split, and a note name.
ztcl::board::sid volume 12
ztcl::board::sid wave 1 saw
ztcl::board::sid filter low 1000 8 1
ztcl::board::sid filter {band high} 2047 15 {1 3}
ztcl::board::sid volume 5
ztcl::board::sid note 1 c4 20
ztcl::board::sid note 2 a#3 10
ztcl::board::sid note 3 440 5
set hz 220
ztcl::board::sid note 1 $hz 5
ztcl::board::sid note 2 a4 0
