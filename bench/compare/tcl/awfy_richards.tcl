# Are We Fast Yet: Richards. The operating system simulation of Martin
# Richards: an idle task, a worker, two handlers, and two devices pass
# packets through a scheduler. Each task, packet, and data record is a
# TclOO object, and its fields have accessor methods, as in the suite.
# The result is 1 when the scheduler queued 23246 packets and held
# 9297 times.
# A port of Richards of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: terms of Mario Wolczko, see licenses/awfy-wolczko.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 3}]

set IDLER 0
set WORKER 1
set HANDLER_A 2
set HANDLER_B 3
set DEVICE_A 4
set DEVICE_B 5
set NUM_TYPES 6
set DEVICE_PACKET_KIND 0
set WORK_PACKET_KIND 1
set DATA_SIZE 4

# The empty string is NO_TASK and NO_WORK.
oo::class create RBObject {
    method append {packet queueHead} {
        $packet setLink {}
        if {$queueHead eq {}} { return $packet }
        set mouse $queueHead
        while {[set link [$mouse link]] ne {}} {
            set mouse $link
        }
        $mouse setLink $packet
        return $queueHead
    }
}

oo::class create DeviceTaskDataRecord {
    superclass RBObject
    variable pending
    constructor {} { set pending {} }
    method pending {} { return $pending }
    method setPending {p} { set pending $p }
}

oo::class create HandlerTaskDataRecord {
    superclass RBObject
    variable workIn deviceIn
    constructor {} { set workIn {}; set deviceIn {} }
    method workIn {} { return $workIn }
    method setWorkIn {p} { set workIn $p }
    method deviceIn {} { return $deviceIn }
    method setDeviceIn {p} { set deviceIn $p }
    method deviceInAdd {packet} { set deviceIn [my append $packet $deviceIn] }
    method workInAdd {packet} { set workIn [my append $packet $workIn] }
}

oo::class create IdleTaskDataRecord {
    superclass RBObject
    variable control count
    constructor {} { set control 1; set count 10000 }
    method control {} { return $control }
    method setControl {v} { set control $v }
    method count {} { return $count }
    method setCount {v} { set count $v }
}

oo::class create WorkerTaskDataRecord {
    superclass RBObject
    variable destination count
    constructor {} { set destination $::HANDLER_A; set count 0 }
    method destination {} { return $destination }
    method setDestination {v} { set destination $v }
    method count {} { return $count }
    method setCount {v} { set count $v }
}

oo::class create Packet {
    superclass RBObject
    variable link identity kind datum data
    constructor {l i k} {
        set link $l
        set identity $i
        set kind $k
        set datum 0
        set data [lrepeat $::DATA_SIZE 0]
    }
    method data {} { return $data }
    method dataAt {i} { lindex $data $i }
    method setDataAt {i v} { lset data $i $v }
    method datum {} { return $datum }
    method setDatum {v} { set datum $v }
    method identity {} { return $identity }
    method setIdentity {v} { set identity $v }
    method kind {} { return $kind }
    method link {} { return $link }
    method setLink {v} { set link $v }
    method addTo {queue} { my append [self] $queue }
}

oo::class create TaskState {
    superclass RBObject
    variable packetPending_ taskWaiting_ taskHolding_
    constructor {} {
        set packetPending_ 1
        set taskWaiting_ 0
        set taskHolding_ 0
    }
    method isPacketPending {} { return $packetPending_ }
    method isTaskHolding {} { return $taskHolding_ }
    method isTaskWaiting {} { return $taskWaiting_ }
    method setTaskHolding {b} { set taskHolding_ $b }
    method setTaskWaiting {b} { set taskWaiting_ $b }
    method setPacketPending {b} { set packetPending_ $b }
    method packetPending {} {
        set packetPending_ 1
        set taskWaiting_ 0
        set taskHolding_ 0
    }
    method running {} {
        set packetPending_ 0
        set taskWaiting_ 0
        set taskHolding_ 0
    }
    method waiting {} {
        set packetPending_ 0
        set taskHolding_ 0
        set taskWaiting_ 1
    }
    method waitingWithPacket {} {
        set taskHolding_ 0
        set taskWaiting_ 1
        set packetPending_ 1
    }
    method isRunning {} {
        expr {!$packetPending_ && !$taskWaiting_ && !$taskHolding_}
    }
    method isTaskHoldingOrWaiting {} {
        expr {$taskHolding_ || (!$packetPending_ && $taskWaiting_)}
    }
    method isWaiting {} {
        expr {!$packetPending_ && $taskWaiting_ && !$taskHolding_}
    }
    method isWaitingWithPacket {} {
        expr {$packetPending_ && $taskWaiting_ && !$taskHolding_}
    }
}

proc createTaskState {how} {
    set t [TaskState new]
    $t $how
    return $t
}

oo::class create TaskControlBlock {
    superclass TaskState
    variable link identity priority input handle function scheduler
    constructor {l i p initialWorkQueue initialState privateData fn sched} {
        next
        set link $l
        set identity $i
        set priority $p
        set input $initialWorkQueue
        my setPacketPending [$initialState isPacketPending]
        my setTaskWaiting [$initialState isTaskWaiting]
        my setTaskHolding [$initialState isTaskHolding]
        set handle $privateData
        set function $fn
        set scheduler $sched
    }
    method link {} { return $link }
    method identity {} { return $identity }
    method priority {} { return $priority }
    method addInputAndCheckPriority {packet oldTask} {
        if {$input eq {}} {
            set input $packet
            my setPacketPending 1
            if {$priority > [$oldTask priority]} { return [self] }
        } else {
            set input [my append $packet $input]
        }
        return $oldTask
    }
    method runTask {} {
        if {[my isWaitingWithPacket]} {
            set message $input
            set input [$message link]
            if {$input eq {}} {
                my running
            } else {
                my packetPending
            }
        } else {
            set message {}
        }
        $scheduler $function $message $handle
    }
}

oo::class create Scheduler {
    superclass RBObject
    variable taskList currentTask currentTaskIdentity taskTable \
        queuePacketCount holdCount layout
    constructor {} {
        set taskList {}
        set currentTask {}
        set currentTaskIdentity 0
        set taskTable [lrepeat $::NUM_TYPES {}]
        set queuePacketCount 0
        set holdCount 0
        set layout 0
    }

    method deviceFunction {work dataRecord} {
        if {$work eq {}} {
            set work [$dataRecord pending]
            if {$work eq {}} { return [my markWaiting] }
            $dataRecord setPending {}
            return [my queuePacket $work]
        }
        $dataRecord setPending $work
        return [my holdSelf]
    }

    method handlerFunction {work dataRecord} {
        if {$work ne {}} {
            if {[$work kind] == $::WORK_PACKET_KIND} {
                $dataRecord workInAdd $work
            } else {
                $dataRecord deviceInAdd $work
            }
        }
        set workPacket [$dataRecord workIn]
        if {$workPacket eq {}} { return [my markWaiting] }
        set count [$workPacket datum]
        if {$count >= $::DATA_SIZE} {
            $dataRecord setWorkIn [$workPacket link]
            return [my queuePacket $workPacket]
        }
        set devicePacket [$dataRecord deviceIn]
        if {$devicePacket eq {}} { return [my markWaiting] }
        $dataRecord setDeviceIn [$devicePacket link]
        $devicePacket setDatum [$workPacket dataAt $count]
        $workPacket setDatum [expr {$count + 1}]
        return [my queuePacket $devicePacket]
    }

    method idlerFunction {work dataRecord} {
        $dataRecord setCount [expr {[$dataRecord count] - 1}]
        if {[$dataRecord count] == 0} { return [my holdSelf] }
        if {([$dataRecord control] & 1) == 0} {
            $dataRecord setControl [expr {[$dataRecord control] / 2}]
            return [my release $::DEVICE_A]
        }
        $dataRecord setControl [expr {([$dataRecord control] / 2) ^ 53256}]
        return [my release $::DEVICE_B]
    }

    method workerFunction {work dataRecord} {
        if {$work eq {}} { return [my markWaiting] }
        if {[$dataRecord destination] == $::HANDLER_A} {
            $dataRecord setDestination $::HANDLER_B
        } else {
            $dataRecord setDestination $::HANDLER_A
        }
        $work setIdentity [$dataRecord destination]
        $work setDatum 0
        for {set i 0} {$i < $::DATA_SIZE} {incr i} {
            $dataRecord setCount [expr {[$dataRecord count] + 1}]
            if {[$dataRecord count] > 26} { $dataRecord setCount 1 }
            $work setDataAt $i [expr {[$dataRecord count] - 1}]
        }
        return [my queuePacket $work]
    }

    method createDevice {identity priority workPacket state} {
        my createTask $identity $priority $workPacket $state \
            [DeviceTaskDataRecord new] deviceFunction
    }
    method createHandler {identity priority workPacket state} {
        my createTask $identity $priority $workPacket $state \
            [HandlerTaskDataRecord new] handlerFunction
    }
    method createIdler {identity priority workPacket state} {
        my createTask $identity $priority $workPacket $state \
            [IdleTaskDataRecord new] idlerFunction
    }
    method createWorker {identity priority workPacket state} {
        my createTask $identity $priority $workPacket $state \
            [WorkerTaskDataRecord new] workerFunction
    }
    method createPacket {link identity kind} {
        Packet new $link $identity $kind
    }
    method createTask {identity priority work state data fn} {
        set t [TaskControlBlock new $taskList $identity $priority $work \
            $state $data $fn [self]]
        set taskList $t
        lset taskTable $identity $t
    }

    method start {} {
        my createIdler $::IDLER 0 {} [createTaskState running]
        set workQ [my createPacket {} $::WORKER $::WORK_PACKET_KIND]
        set workQ [my createPacket $workQ $::WORKER $::WORK_PACKET_KIND]
        my createWorker $::WORKER 1000 $workQ [createTaskState waitingWithPacket]
        set workQ [my createPacket {} $::DEVICE_A $::DEVICE_PACKET_KIND]
        set workQ [my createPacket $workQ $::DEVICE_A $::DEVICE_PACKET_KIND]
        set workQ [my createPacket $workQ $::DEVICE_A $::DEVICE_PACKET_KIND]
        my createHandler $::HANDLER_A 2000 $workQ [createTaskState waitingWithPacket]
        set workQ [my createPacket {} $::DEVICE_B $::DEVICE_PACKET_KIND]
        set workQ [my createPacket $workQ $::DEVICE_B $::DEVICE_PACKET_KIND]
        set workQ [my createPacket $workQ $::DEVICE_B $::DEVICE_PACKET_KIND]
        my createHandler $::HANDLER_B 3000 $workQ [createTaskState waitingWithPacket]
        my createDevice $::DEVICE_A 4000 {} [createTaskState waiting]
        my createDevice $::DEVICE_B 5000 {} [createTaskState waiting]
        my schedule
        expr {$queuePacketCount == 23246 && $holdCount == 9297}
    }

    method findTask {identity} {
        set t [lindex $taskTable $identity]
        if {$t eq {}} { error "findTask failed" }
        return $t
    }
    method holdSelf {} {
        incr holdCount
        $currentTask setTaskHolding 1
        return [$currentTask link]
    }
    method queuePacket {packet} {
        set t [my findTask [$packet identity]]
        if {$t eq {}} { return {} }
        incr queuePacketCount
        $packet setLink {}
        $packet setIdentity $currentTaskIdentity
        return [$t addInputAndCheckPriority $packet $currentTask]
    }
    method release {identity} {
        set t [my findTask $identity]
        if {$t eq {}} { return {} }
        $t setTaskHolding 0
        if {[$t priority] > [$currentTask priority]} { return $t }
        return $currentTask
    }
    method markWaiting {} {
        $currentTask setTaskWaiting 1
        return $currentTask
    }
    method schedule {} {
        set currentTask $taskList
        while {$currentTask ne {}} {
            if {[$currentTask isTaskHoldingOrWaiting]} {
                set currentTask [$currentTask link]
            } else {
                set currentTaskIdentity [$currentTask identity]
                set currentTask [$currentTask runTask]
            }
        }
    }
}

proc benchmark {} {
    set s [Scheduler new]
    set r [$s start]
    return $r
}

for {set i 0} {$i < $iterations} {incr i} {
    set result [benchmark]
    if {$result != 1} { error "Richards: wrong result $result" }
}
puts "Richards $result ok"
