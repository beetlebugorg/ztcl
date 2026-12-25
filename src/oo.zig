//! TclOO: `oo::class`, `oo::object`, `oo::define`, `oo::objdefine`,
//! `oo::copy`, `my`, `self`, `next`, and `nextto`.
//!
//! An object is a command, a namespace for its variables, and a class.
//! A class is an object with methods for its instances, superclasses,
//! and mixins. A method call builds a call chain:
//!
//! 1. The filters of the object and of its classes.
//! 2. The methods of the mixins of the object.
//! 3. The method of the object itself.
//! 4. The methods of the class: for each class, its mixins, the class,
//!    and then its superclasses in order. A method that the walk finds
//!    a second time moves to the later place.
//!
//! A walk of a part of the chain stops at the first method that is not
//! exported, for a call that sees only the exported methods (`View`).
//!
//! The first method of the chain runs, and `next` runs the one after
//! it. A method body is a proc that runs in the namespace of the
//! object. A stack of call records gives `self` and `next` the object
//! and the chain. A record matches a proc frame by its level.
//!
//! The state starts at the first use of an `oo::` command, so an
//! interpreter with no objects pays only for five command entries.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const ns_mod = @import("ns.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

const Native = *const fn (it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value;

const Method = struct {
    name: []const u8,
    kind: enum { none, proc, forward, native } = .none,
    params: Value = Value.empty,
    body: Value = Value.empty,
    proc: ?*interp.Proc = null,
    /// The variable list of the definer when the proc was made.
    stamp: u32 = 0,
    /// The epoch of the state at the last check of `stamp`.
    proc_epoch: u64 = 0,
    /// The declared variables that the text of the body does not have.
    /// `::oo::Link` links them only when a lookup by name in the frame
    /// of the method misses (`flushLazy`).
    lazy: []const []const u8 = &.{},
    /// The declared variables that the text of the body has, which the
    /// call links before the body runs (`bindMethod`), when the body has
    /// no `::oo::Link` command: each name is plain. `bound` tells such a
    /// method from one whose body links by command.
    bind: []const []const u8 = &.{},
    bound: bool = false,
    /// The place of a literal body in a file, for `info frame` (TIP 280),
    /// as `infoframe.bodyOrigin` gives it for a proc: a line of 0 is no
    /// place.
    file: []const u8 = "",
    line: u32 = 0,
    body_source: []const u8 = "",
    body_value: []const u8 = "",
    forward: []const Value = &.{},
    native: ?Native = null,
    /// The export flag, or null for the rule of the name.
    exported: ?bool = null,
    /// A private method of TIP 500: only the methods of its owner see it.
    private: bool = false,
    /// The class or the object that defines the method.
    owner: *Object,
};

const Methods = std.StringArrayHashMapUnmanaged(*Method);

const Class = struct {
    supers: std.ArrayList(*Object) = .empty,
    subs: std.ArrayList(*Object) = .empty,
    instances: Roster("inst_at") = .{},
    /// The call chains of the plain instances of the class
    /// (`plainObject`), valid for one epoch of the state. A new instance
    /// uses them at its first call (ztcl#2469). A hash of the method name
    /// gives a set of `inst_ways` entries (`instSet`), so a class with
    /// many methods keeps the chain of each.
    inst_chains: [inst_sets * inst_ways]ChainEntry = @splat(.{}),
    next_inst: u8 = 0,
    /// True when the instances of the class are classes, valid for the
    /// epoch `meta_epoch` of the state: each change of a superclass or a
    /// mixin changes the epoch.
    meta: bool = false,
    meta_epoch: u64 = 0,
    methods: Methods = .empty,
    mixins: std.ArrayList(*Object) = .empty,
    /// The objects and the classes that mix this class in, one entry for
    /// each time that it is in their list (`linkMixin`).
    mixed: std.ArrayList(MixedIn) = .empty,
    mixed_subs: std.ArrayList(*Object) = .empty,
    filters: std.ArrayList([]const u8) = .empty,
    vars: std.ArrayList([]const u8) = .empty,
    /// The private variables of TIP 500. A method of the class sees the
    /// variable NAME of the object as `ID : NAME`, with the creation id
    /// of the class.
    pvars: std.ArrayList([]const u8) = .empty,
    var_stamp: u32 = 1,
    ctor: ?*Method = null,
    dtor: ?*Method = null,
    /// The class that holds the `classmethod` methods of this class.
    delegate: ?*Object = null,
    /// The definition namespaces of TIP 524, as keys with no leading
    /// `::`, or null: of `oo::define` on an instance that is a class, and
    /// of `oo::objdefine` on an instance.
    def_class: ?[]const u8 = null,
    def_inst: ?[]const u8 = null,
    /// The readable and the writable properties of TIP 558, with the
    /// leading `-`: the lists of the slots of `oo::configuresupport`.
    props_r: std.ArrayList([]const u8) = .empty,
    props_w: std.ArrayList([]const u8) = .empty,
};

/// An object that has the class of the list as its own mixin. `before` is
/// the id of the next object at the time of the mixin: it gives the place
/// of the entry between the instances of the class.
const MixedIn = struct { obj: *Object, before: u32 };

pub const Object = struct {
    /// The key of the command, with no leading `::`.
    name: []const u8,
    ns: []const u8,
    class: *Object,
    cls: ?*Class = null,
    /// The methods, mixins, filters, variables, and properties of the
    /// object itself, or null when it has none, as most objects: read
    /// them with `rd`, change them with `wr`.
    more: ?*ObjMore = null,
    var_stamp: u32 = 1,
    /// The end of the object, in order: `in_dtor` from the start of its
    /// destructor, `dead` when its namespace goes, and `gone` when its
    /// command is gone, so the object has no name. None of them goes back
    /// to false.
    dead: bool = false,
    in_dtor: bool = false,
    gone: bool = false,
    /// The destructor runs for a call of the method `destroy`, and the
    /// rest of the end did not start. A second end of the object, from the
    /// destructor, then does the rest at once (`destroyMode`).
    early: bool = false,
    /// A copy of an object whose destructor ran runs none, as in Tcl.
    no_dtor: bool = false,
    /// True while a filter of the object runs. A call from the filter
    /// to the object has no filters.
    filtering: bool = false,
    id: u32,
    /// The last call chains of the object, valid for one epoch of the
    /// state. A chain that `run` reads is never changed, so a call can
    /// use a chain of the cache. Made at the first chain of an object that
    /// is not plain (`plainObject`): a plain object uses the chains of its
    /// class, and keeps no bytes for this cache.
    chains: ?*[chain_ways]ChainEntry = null,
    next_chain: u8 = 0,
    /// The slot of the object in the list of all objects and in the
    /// instances of its class (`Roster`).
    /// A method of the object or of its class was private at some time
    /// (TIP 500). With false, `privateOf` looks up no name.
    has_private: bool = false,
    all_at: u32 = no_slot,
    inst_at: u32 = no_slot,
    /// The cells of the declared variables of the object: the global
    /// entry of each name that `::oo::Link` linked. Each cell counts one
    /// link for the object (`Interp.pinCell`), so an unset keeps its
    /// entry and the cell stays the same while the object lives. A method
    /// links a name to its cell with no hash (`Interp.linkFast`).
    cells: []LinkCell = &.{},

    /// The own definitions of the object, or the empty ones.
    fn rd(o: *const Object) *const ObjMore {
        return o.more orelse &no_more;
    }

    /// The own definitions of the object, made at the first change.
    fn wr(o: *Object, a: std.mem.Allocator) Error!*ObjMore {
        if (o.more) |m| return m;
        const m = try a.create(ObjMore);
        m.* = .{};
        o.more = m;
        return m;
    }
};

/// The definitions of an object itself (`Object.more`).
const ObjMore = struct {
    methods: Methods = .empty,
    mixins: std.ArrayList(*Object) = .empty,
    filters: std.ArrayList([]const u8) = .empty,
    vars: std.ArrayList([]const u8) = .empty,
    /// The private variables of the object itself (TIP 500).
    pvars: std.ArrayList([]const u8) = .empty,
    /// The readable and the writable properties of the object itself
    /// (TIP 558).
    props_r: std.ArrayList([]const u8) = .empty,
    props_w: std.ArrayList([]const u8) = .empty,
};

const no_more: ObjMore = .{};

const no_slot = std.math.maxInt(u32);

/// A list of objects in the order of their start, with a removal in
/// constant time. Each object keeps its slot in the field `at`. A removal
/// leaves a hole (null), and the list closes its holes when they are half
/// of the slots. The list of all objects and the instances of a class are
/// long in a program that makes and ends many objects: a search and a
/// shift at each end took time in the square of the count (ztcl#2469).
fn Roster(comptime at: []const u8) type {
    return struct {
        slots: std.ArrayList(?*Object) = .empty,
        holes: usize = 0,

        const Self = @This();

        fn append(r: *Self, a: std.mem.Allocator, o: *Object) Error!void {
            try r.slots.ensureUnusedCapacity(a, 1);
            @field(o, at) = @intCast(r.slots.items.len);
            r.slots.appendAssumeCapacity(o);
        }

        /// The count of the objects in the list.
        fn count(r: *const Self) usize {
            return r.slots.items.len - r.holes;
        }

        fn remove(r: *Self, o: *Object) void {
            const i = @field(o, at);
            if (i >= r.slots.items.len or r.slots.items[i] != o) return;
            r.slots.items[i] = null;
            @field(o, at) = no_slot;
            r.holes += 1;
            r.trim();
            if (r.holes >= 32 and r.holes * 2 >= r.slots.items.len) r.compact();
        }

        /// Removes the holes at the end.
        fn trim(r: *Self) void {
            while (r.slots.items.len > 0 and r.slots.items[r.slots.items.len - 1] == null) {
                r.slots.items.len -= 1;
                r.holes -= 1;
            }
        }

        /// The last object, or null when the list is empty.
        fn last(r: *Self) ?*Object {
            r.trim();
            return if (r.slots.items.len == 0) null else r.slots.items[r.slots.items.len - 1];
        }

        /// Removes the last object and gives it.
        fn pop(r: *Self) ?*Object {
            const o = r.last() orelse return null;
            r.slots.items.len -= 1;
            @field(o, at) = no_slot;
            return o;
        }

        fn compact(r: *Self) void {
            var n: usize = 0;
            for (r.slots.items) |x| if (x) |o| {
                r.slots.items[n] = o;
                @field(o, at) = @intCast(n);
                n += 1;
            };
            r.slots.items.len = n;
            r.holes = 0;
        }
    };
}

const chain_ways = 4;
const inst_ways = 4;
const inst_sets = 8;

/// The entries of the set of a method name in `Class.inst_chains`. The
/// set comes from the length and the first and last bytes of the name:
/// a full hash of the name at each call cost more than the search of
/// the set (ztcl#2469).
fn instSet(c: *Class, name: []const u8) []ChainEntry {
    const mix: usize = if (name.len == 0) 0 else name.len *% 7 +% name[0] +% @as(usize, name[name.len - 1]) *% 3;
    const set: usize = mix & (inst_sets - 1);
    return c.inst_chains[set * inst_ways ..][0..inst_ways];
}

/// True when the call chains of `o` are the chains of its class: `o`
/// is no class and has no methods, mixins, or filters of its own, so
/// `chainOf` and `isPublic` read only the class.
fn plainObject(o: *const Object) bool {
    return o.cls == null and o.rd().methods.count() == 0 and o.rd().mixins.items.len == 0 and o.rd().filters.items.len == 0;
}
/// The most cells that one object keeps (`Object.cells`). A name after
/// that takes the global entry at each link.
const max_cells = 32;

const ChainEntry = struct {
    /// The method name. The slice keeps the string alive.
    name: []const u8 = "",
    epoch: u64 = 0,
    chain: []const Link = &.{},
    /// The chain is of a call that sees only the exported methods.
    public: bool = false,
};

const LinkCell = struct { name: []const u8, cell: *interp.Var };

/// A method in a chain. For a filter, `by` is the object or the class with
/// the name of the method in its list of filters.
const Link = struct { m: *Method, by: ?*Object = null };

const Filter = struct { name: []const u8, by: *Object };

const Call = struct {
    obj: *Object,
    chain: []const Link,
    at: usize,
    /// The words of the call and the count of words before the arguments.
    argv: []const Value,
    skip: usize,
    name: []const u8,
    /// The level of the proc frame of the method.
    level: u32 = 0,
    /// The proc frame of the method, or for `eval_frame` the frame of the
    /// caller of `eval`. A frame of another call can have the same level:
    /// `uplevel #0 PROC` in a method gives one.
    frame: ?*const interp.Frame = null,
    /// The words of a `next` or `nextto` call that reached this method,
    /// for its usage error in place of the words of the object.
    shown: ?[]const Value = null,
    /// The call runs the script of `eval`: `self` and `next` see it.
    eval_frame: bool = false,
    kind: enum { method, ctor, dtor } = .method,
    /// The frame of the method while the names `lazy` wait for their
    /// links (`flushLazy`), or null.
    lazy_frame: ?*interp.Frame = null,
    lazy: []const []const u8 = &.{},
};

pub const State = struct {
    next_id: u32 = 1,
    /// The command of the definition that runs now, `method NAME ARGS
    /// BODY` or `oo::define CLASS method NAME ARGS BODY`, whose last word
    /// is the body: a new method keeps the place of that word.
    def_cmd: ?*const Cmd = null,
    /// Changes at each change of a method table, a mixin, a filter, a
    /// superclass, the class of an object, or the set of objects. The
    /// chains of the object caches are valid for one epoch.
    epoch: u64 = 1,
    defs: std.ArrayList(Def) = .empty,
    object_class: *Object = undefined,
    class_class: *Object = undefined,
    all: Roster("all_at") = .{},
    /// A private method exists: a call looks for the private methods of
    /// its caller (TIP 500).
    has_private: bool = false,
};

const Def = struct {
    obj: *Object,
    on_object: bool,
    /// The words run in the private context of TIP 500.
    private: bool = false,
    /// The namespace of the caller. A class name resolves there.
    from: []const u8 = "",
    /// The level of the frame of the definition script, which runs in
    /// `namespace eval`: one more than the frame of the caller. `self`
    /// with no words works only there (TIP 470), or null for any frame.
    level: ?u32 = null,
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn sameName(a: []const u8, b: []const u8) bool {
    return a.len == b.len and (a.ptr == b.ptr or std.mem.eql(u8, a, b));
}

/// The name of an object with the leading `::`. An object whose command is
/// gone has an empty name, as in Tcl.
fn full(it: *Interp, o: *const Object) Error![]const u8 {
    if (o.gone) return "";
    return std.mem.concat(it.alloc(), u8, &.{ "::", o.name });
}

fn fullV(it: *Interp, o: *const Object) Error!Value {
    return .{ .str = try full(it, o) };
}

fn has(list: []const *Object, o: *const Object) bool {
    for (list) |x| if (x == o) return true;
    return false;
}

fn drop(list: *std.ArrayList(*Object), o: *const Object) void {
    // From the end: an object that ends soon after its start is near
    // the end of the list of all objects and of the instances of its
    // class, and a search from the start read each older object.
    var i = list.items.len;
    while (i > 0) {
        i -= 1;
        if (list.items[i] == o) {
            _ = list.orderedRemove(i);
            return;
        }
    }
}

// ---- The state and the objects ----

fn state(it: *Interp) Error!*State {
    if (it.oo) |s| return @ptrCast(@alignCast(s));
    const a = it.alloc();
    const st = try a.create(State);
    st.* = .{};
    it.oo = st;
    // The two root classes name each other, so they start by hand.
    const obj = try a.create(Object);
    const cls = try a.create(Object);
    obj.* = .{ .name = "oo::object", .ns = "oo::Obj1", .class = cls, .id = 1 };
    cls.* = .{ .name = "oo::class", .ns = "oo::Obj2", .class = cls, .id = 2 };
    st.next_id = 3;
    obj.cls = try a.create(Class);
    obj.cls.?.* = .{};
    cls.cls = try a.create(Class);
    cls.cls.?.* = .{};
    try cls.cls.?.supers.append(a, obj);
    try obj.cls.?.subs.append(a, cls);
    // Each root is an instance of oo::class.
    try cls.cls.?.instances.append(a, obj);
    try cls.cls.?.instances.append(a, cls);
    st.object_class = obj;
    st.class_class = cls;
    // The definition namespaces of the root classes (TIP 524).
    if (it.tcl9()) {
        cls.cls.?.def_class = "oo::define";
        obj.cls.?.def_inst = "oo::objdefine";
    }
    try st.all.append(a, obj);
    try st.all.append(a, cls);
    for ([_]*Object{ obj, cls }) |o| {
        _ = try it.internNs(o.ns);
        try helperPath(it, o);
        try command(it, o.name, objCmd, o, false);
        try command(it, try std.mem.concat(a, u8, &.{ o.ns, "::my" }), myCmd, o, false);
        if (it.tcl9()) try command(it, try std.mem.concat(a, u8, &.{ o.ns, "::myclass" }), myClassCmd, o, false);
    }
    const om = &obj.cls.?.methods;
    try native(it, om, obj, "destroy", mDestroy, true);
    try native(it, om, obj, "eval", mEval, false);
    try native(it, om, obj, "unknown", mUnknown, false);
    try native(it, om, obj, "variable", mVariable, false);
    try native(it, om, obj, "varname", mVarname, false);
    try native(it, om, obj, "<cloned>", mCloned, false);
    const cm = &cls.cls.?.methods;
    try native(it, cm, cls, "create", mCreate, true);
    try native(it, cm, cls, "new", mNew, true);
    try native(it, cm, cls, "createWithNamespace", mCreateNs, false);
    const ctor = try a.create(Method);
    ctor.* = .{ .name = "<constructor>", .kind = .native, .native = mClassCtor, .owner = cls };
    cls.cls.?.ctor = ctor;
    _ = try it.internNs("oo::define");
    _ = try it.internNs("oo::objdefine");
    // filter, mixin, superclass, and variable are slot objects (makeSlots).
    inline for (.{ "constructor", "deletemethod", "destructor", "export", "forward", "method", "renamemethod", "self", "unexport" }) |n| {
        try it.register("oo::define::" ++ n, defineCmd);
    }
    inline for (.{ "class", "deletemethod", "export", "forward", "method", "renamemethod", "unexport" }) |n| {
        try it.register("oo::objdefine::" ++ n, defineCmd);
    }
    // TIP 470: Tcl 8.6.16 has no `oo::objdefine self`.
    if (it.tcl9()) try it.register("oo::objdefine::self", defineCmd);
    if (it.tcl9()) try it.register("oo::define::classmethod", defineCmd);
    if (it.tcl9()) try it.register("oo::define::definitionnamespace", defineCmd);
    if (it.tcl9()) try it.register("oo::define::private", defineCmd);
    try it.register("oo::configuresupport::Held", heldCmd);
    if (it.tcl9()) try it.register("oo::objdefine::private", defineCmd);
    try it.register("oo::LinkPrivate", cmdLinkPrivate);
    try it.register("oo::Link", cmdLink);
    // A short form of a definition word goes to the unknown handler.
    try it.register("oo::UnknownDefinition", cmdUnknownDef);
    (try it.nsRecord(try it.internNs("oo::define")).?.moreOf(a)).unknown = .{ .str = "::oo::UnknownDefinition" };
    (try it.nsRecord(try it.internNs("oo::objdefine")).?.moreOf(a)).unknown = .{ .str = "::oo::UnknownDefinition" };
    _ = try it.internNs("oo::Helpers");
    try it.register("oo::Helpers::self", cmdSelf);
    try it.register("oo::Helpers::next", cmdNext);
    try it.register("oo::Helpers::nextto", cmdNextto);
    try makeSlots(it, st);
    if (it.tcl9()) try prelude(it);
    return st;
}

/// The helpers of TclOO in Tcl 9.1 that need no native support: `callback`,
/// `mymethod`, `classvariable`, `link`, `initialise`, and the metaclasses
/// `oo::singleton` and `oo::abstract` (TIP 478 and its follow-ups). The
/// text is a script that the first use of TclOO runs once. The procs follow
/// `library/tclOOScript.tcl` of Tcl 9.1.0 (tag `core-9-1-0`), which
/// `generic/tclOOScript.h` embeds, and the error texts of its singleton and
/// abstract metaclasses. Credit: docs/references/tcl.md.
///
/// `oo::configurable` and `oo::configuresupport` (TIP 558) follow the
/// manual page doc/configurable.n of Tcl 9.1.0 and the behavior of
/// tclsh 9.1: a mixin class with `configure`, and the word `property`
/// in two definition namespaces (TIP 524). The property lists are the
/// four native slots of `makeSlots`.
const prelude_script =
    \\namespace eval ::oo::Helpers {
    \\    proc callback {method args} {
    \\        list [uplevel 1 {namespace which my}] $method {*}$args
    \\    }
    \\    proc mymethod {method args} {
    \\        list [uplevel 1 {namespace which my}] $method {*}$args
    \\    }
    \\    proc classvariable {args} {
    \\        set ns [info object namespace [uplevel 1 {self class}]]
    \\        set vs {}
    \\        foreach v $args {
    \\            if {[string match *(*) $v]} {
    \\                return -code error -errorcode {TCL UPVAR LOCAL_ELEMENT} "bad variable name \"$v\": can't create a scalar variable that looks like an array element"
    \\            }
    \\            if {[string match *::* $v]} {
    \\                return -code error -errorcode {TCL UPVAR LOCAL_ELEMENT} "bad variable name \"$v\": can't create a local variable with a namespace separator in it"
    \\            }
    \\            lappend vs $v $v
    \\        }
    \\        uplevel 1 [list namespace upvar $ns {*}$vs]
    \\    }
    \\    proc LinkDrop {cmd old new op} {
    \\        catch {rename $cmd {}}
    \\    }
    \\    proc link {args} {
    \\        set my [uplevel 1 {namespace which my}]
    \\        set ns [uplevel 1 {namespace current}]
    \\        foreach link $args {
    \\            if {[llength $link] == 2} {
    \\                lassign $link cmd method
    \\            } elseif {[llength $link] == 1} {
    \\                set cmd [set method [lindex $link 0]]
    \\            } else {
    \\                return -code error -errorcode {TCL WRONGARGS} "bad link specification \"$link\""
    \\            }
    \\            if {![string match ::* $cmd]} {
    \\                set cmd [string trimright $ns :]::$cmd
    \\            }
    \\            interp alias {} $cmd {} $my $method
    \\            trace add command $my delete [list ::oo::Helpers::LinkDrop $cmd]
    \\        }
    \\        return
    \\    }
    \\}
    \\proc ::oo::define::initialise {body} {
    \\    set clsns [info object namespace [uplevel 1 self]]
    \\    tailcall apply [list {} $body $clsns]
    \\}
    \\proc ::oo::define::initialize {body} {
    \\    set clsns [info object namespace [uplevel 1 self]]
    \\    tailcall apply [list {} $body $clsns]
    \\}
    \\::oo::class create ::oo::abstract {
    \\    superclass ::oo::class
    \\    unexport create new createWithNamespace
    \\}
    \\::oo::class create ::oo::SingletonInstance {
    \\    method destroy {} {
    \\        return -code error -errorcode {TCL OO SINGLETON} "may not destroy a singleton object"
    \\    }
    \\    method <cloned> {original} {
    \\        return -code error -errorcode {TCL OO SINGLETON} "may not clone a singleton object"
    \\    }
    \\}
    \\::oo::class create ::oo::singleton {
    \\    superclass ::oo::class
    \\    variable object
    \\    unexport create createWithNamespace
    \\    method new args {
    \\        if {![info exists object] || ![info object isa object $object]} {
    \\            set object [next {*}$args]
    \\            ::oo::objdefine $object mixin ::oo::SingletonInstance {*}[info object mixins $object]
    \\        }
    \\        return $object
    \\    }
    \\}
    \\namespace eval ::oo::define {}
    \\namespace eval ::oo::objdefine {}
    \\namespace eval ::oo::configuresupport {
    \\    namespace eval configurableclass {
    \\        namespace path ::oo::define
    \\        namespace export property
    \\    }
    \\    namespace eval configurableobject {
    \\        namespace path ::oo::objdefine
    \\        namespace export property
    \\    }
    \\    # The words of `property`: each name and its options, then the
    \\    # methods and the slots of each property.
    \\    proc PropertyDef {definer readslot writeslot args} {
    \\        if {[llength $args] == 0} return
    \\        set i 0
    \\        set n [llength $args]
    \\        while {$i < $n} {
    \\            set prop [lindex $args $i]
    \\            incr i
    \\            if {[string match -* $prop]} {
    \\                return -code error -errorcode {TCL OO PROPERTY_FORMAT} "bad property name \"$prop\": must not begin with -"
    \\            }
    \\            if {$prop ne [list $prop] || $prop eq ""} {
    \\                return -code error -errorcode {TCL OO PROPERTY_FORMAT} "bad property name \"$prop\": must be a simple word"
    \\            }
    \\            if {[string first :: $prop] >= 0} {
    \\                return -code error -errorcode {TCL OO PROPERTY_FORMAT} "bad property name \"$prop\": must not contain namespace separators"
    \\            }
    \\            if {[string first ( $prop] >= 0 || [string first ) $prop] >= 0} {
    \\                return -code error -errorcode {TCL OO PROPERTY_FORMAT} "bad property name \"$prop\": must not contain parentheses"
    \\            }
    \\            set kind readwrite
    \\            set get {}
    \\            set set {}
    \\            set hasget 0
    \\            set hasset 0
    \\            while {$i < $n && [string match -* [lindex $args $i]]} {
    \\                set opt [tcl::prefix match -message option -error [list -level 0 -errorcode [list TCL LOOKUP INDEX option [lindex $args $i]]] {-get -kind -set} [lindex $args $i]]
    \\                if {$i + 1 >= $n} {
    \\                    return -code error -errorcode {TCL WRONGARGS} "missing [string map {-get body -set body -kind {kind value}} $opt] to go with $opt option"
    \\                }
    \\                set val [lindex $args [expr {$i + 1}]]
    \\                incr i 2
    \\                switch -- $opt {
    \\                    -get {set get $val; set hasget 1}
    \\                    -set {set set $val; set hasset 1}
    \\                    -kind {
    \\                        set kind [tcl::prefix match -message kind -error [list -level 0 -errorcode [list TCL LOOKUP INDEX kind $val]] {readable readwrite writable} $val]
    \\                    }
    \\                }
    \\            }
    \\            if {!$hasget} {
    \\                set get [string map [list @ [list $prop]] {
    \\                    my variable @
    \\                    if {![info exists @]} {
    \\                        return -code error -errorcode {TCL READ VARNAME} "can't read \"@\": no such variable"
    \\                    }
    \\                    ::set @
    \\                }]
    \\            }
    \\            if {!$hasset} {
    \\                set set [string map [list @ [list $prop]] {my variable @; ::set @ $value; return}]
    \\            }
    \\            set r [expr {$kind ne "writable"}]
    \\            set w [expr {$kind ne "readable"}]
    \\            if {$r || $hasget} {
    \\                uplevel 1 [list $definer <ReadProp-$prop> -unexport {} $get]
    \\            }
    \\            if {$w || $hasset} {
    \\                uplevel 1 [list $definer <WriteProp-$prop> -unexport value $set]
    \\            }
    \\            uplevel 1 [list $readslot -remove -$prop]
    \\            uplevel 1 [list $writeslot -remove -$prop]
    \\            if {$r} {uplevel 1 [list $readslot -append -$prop]}
    \\            if {$w} {uplevel 1 [list $writeslot -append -$prop]}
    \\        }
    \\        return
    \\    }
    \\    proc configurableclass::property args {
    \\        if {[catch {uplevel 1 [list ::oo::configuresupport::PropertyDef ::oo::define::method \
    \\            ::oo::configuresupport::readableproperties \
    \\            ::oo::configuresupport::writableproperties {*}$args]} msg opts]} {
    \\            return -code error -errorcode [dict get $opts -errorcode] $msg
    \\        }
    \\    }
    \\    proc configurableclass::properties args {
    \\        tailcall property {*}$args
    \\    }
    \\    proc configurableobject::property args {
    \\        if {[catch {uplevel 1 [list ::oo::configuresupport::PropertyDef ::oo::objdefine::method \
    \\            ::oo::configuresupport::objreadableproperties \
    \\            ::oo::configuresupport::objwritableproperties {*}$args]} msg opts]} {
    \\            return -code error -errorcode [dict get $opts -errorcode] $msg
    \\        }
    \\    }
    \\    proc configurableobject::properties args {
    \\        tailcall property {*}$args
    \\    }
    \\    # The result of a getter or a setter of property P, as configure
    \\    # of Tcl 9.1 gives it: a break or a continue is an error, and a
    \\    # return with -level 2 or more leaves configure too.
    \\    proc Result {what p code v o} {
    \\        switch -- $code {
    \\            0 {return $v}
    \\            3 {return -code error -errorcode {TCL OO PROPERTY_BREAK} "property $what for $p did a break"}
    \\            4 {return -code error -errorcode {TCL OO PROPERTY_CONTINUE} "property $what for $p did a continue"}
    \\            2 {
    \\                # The getter or the setter of Tcl 9.1 runs in C, so its
    \\                # levels skip configure: here they skip this proc and
    \\                # configure too.
    \\                dict incr o -level 2
    \\            }
    \\        }
    \\        return -options $o $v
    \\    }
    \\    ::oo::class create configurable {
    \\        private method Match {props others word what} {
    \\            if {![catch {tcl::prefix match -message property $props $word} p o]} {
    \\                return $p
    \\            }
    \\            if {![catch {tcl::prefix match $others $word} q]} {
    \\                return -code error -errorcode [list TCL LOOKUP INDEX property $word] "property \"$q\" is $what only"
    \\            }
    \\            return -code error -errorcode [dict get $o -errorcode] $p
    \\        }
    \\        method configure args {
    \\            set self [self]
    \\            set rd [info object properties $self -all -readable]
    \\            if {[llength $args] == 0} {
    \\                set out {}
    \\                foreach p $rd {
    \\                    set code [catch {::oo::configuresupport::Held 0 [list my <ReadProp$p>]} v o]
    \\                    dict set out $p [::oo::configuresupport::Result getter $p $code $v $o]
    \\                }
    \\                return $out
    \\            }
    \\            if {[llength $args] == 1} {
    \\                if {[catch {my Match $rd [info object properties $self -all -writable] [lindex $args 0] write} p o]} {
    \\                    return -code error -errorcode [dict get $o -errorcode] $p
    \\                }
    \\                set code [catch {::oo::configuresupport::Held 0 [list my <ReadProp$p>]} v o]
    \\                return [::oo::configuresupport::Result getter $p $code $v $o]
    \\            }
    \\            if {[llength $args] % 2} {
    \\                return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"$self configure ?-option value ...?\""
    \\            }
    \\            set wr [info object properties $self -all -writable]
    \\            foreach {k v} $args {
    \\                if {[catch {my Match $wr $rd $k read} p o]} {
    \\                    return -code error -errorcode [dict get $o -errorcode] $p
    \\                }
    \\                set code [catch {::oo::configuresupport::Held 0 [list my <WriteProp$p> $v]} r o]
    \\                ::oo::configuresupport::Result setter $p $code $r $o
    \\            }
    \\            return
    \\        }
    \\        definitionnamespace -class ::oo::configuresupport::configurableclass
    \\        definitionnamespace -instance ::oo::configuresupport::configurableobject
    \\    }
    \\}
    \\::oo::class create ::oo::configurable {
    \\    superclass ::oo::class
    \\    constructor {{definitionScript ""}} {
    \\        ::oo::define [self] {mixin -append ::oo::configuresupport::configurable}
    \\        next $definitionScript
    \\    }
    \\    definitionnamespace -class ::oo::configuresupport::configurableclass
    \\}
;

/// The classes that the prelude makes. Until the first use of TclOO each
/// name is a stub of `rootCmd`, which the prelude removes.
const prelude_classes = [_][]const u8{ "oo::abstract", "oo::singleton", "oo::SingletonInstance", "oo::configurable" };

fn prelude(it: *Interp) Error!void {
    for (prelude_classes) |n| {
        if (it.commands.get(n)) |c| if (c.impl == .native and c.impl.native == rootCmd) {
            _ = it.commands.remove(n);
            it.epoch += 1;
        };
    }
    const saved = it.result;
    const code = it.err.code;
    _ = try it.eval(prelude_script);
    it.result = saved;
    it.err.code = code;
}

// ---- Slots (TIP 380) ----
//
// A slot is an object of the class oo::Slot that holds a list of a
// definition: `oo::define::superclass` and its kin. A call such as
// `superclass -append B` is a method call on it, and a plain word list
// goes through `unknown` to the default operation. Each slot object has
// the private methods Get and Set, which read and write the list of the
// object of the current definition. The rules follow TclOODefineSlots of
// tclOODefineCmds.c and the slot script of tclOO.c in Tcl 8.6.16: the
// operations run Get and Set with `uplevel 1`, so a Get or a Set of a
// script sees the level of the caller of the operation.

const slot_methods = [_]struct { name: []const u8, params: []const u8, body: []const u8, exported: ?bool }{
    .{ .name = "Get", .params = "", .body = "error unimplemented", .exported = null },
    .{ .name = "Set", .params = "list", .body = "error unimplemented", .exported = null },
    .{ .name = "-set", .params = "args", .body = "uplevel 1 [list [namespace which my] Set $args]", .exported = true },
    .{ .name = "-append", .params = "args", .body =
    \\set my [namespace which my]
    \\uplevel 1 [list $my Set [list {*}[uplevel 1 [list $my Get]] {*}$args]]
    , .exported = true },
    .{ .name = "-clear", .params = "", .body = "uplevel 1 [list [namespace which my] Set {}]", .exported = true },
    // No words, or a first word that is no option: the default operation.
    .{ .name = "unknown", .params = "args", .body =
    \\set my [namespace which my]
    \\if {[llength $args] == 0} {
    \\    return [uplevel 1 [list $my --default-operation]]
    \\} elseif {![string match -* [lindex $args 0]]} {
    \\    return [uplevel 1 [list $my --default-operation {*}$args]]
    \\}
    \\next {*}$args
    , .exported = false },
};

/// The slot methods of Tcl 9.1: each element of a list goes through
/// `Resolve` first, and `-prepend`, `-remove`, and `-appendifnew` exist
/// (TIP 516 and TIP 567; TclOODefineSlots of tclOODefineCmds.c).
const slot_methods_91 = [_]struct { name: []const u8, params: []const u8, body: []const u8, exported: ?bool }{
    .{ .name = "Resolve", .params = "list", .body = "return $list", .exported = null },
    .{ .name = "-set", .params = "args", .body =
    \\set my [namespace which my]
    \\set args [lmap a $args {uplevel 1 [list $my Resolve $a]}]
    \\uplevel 1 [list $my Set $args]
    , .exported = true },
    .{ .name = "-append", .params = "args", .body =
    \\set my [namespace which my]
    \\set args [lmap a $args {uplevel 1 [list $my Resolve $a]}]
    \\uplevel 1 [list $my Set [list {*}[uplevel 1 [list $my Get]] {*}$args]]
    , .exported = true },
    .{ .name = "-prepend", .params = "args", .body =
    \\set my [namespace which my]
    \\set args [lmap a $args {uplevel 1 [list $my Resolve $a]}]
    \\uplevel 1 [list $my Set [list {*}$args {*}[uplevel 1 [list $my Get]]]]
    , .exported = true },
    .{ .name = "-appendifnew", .params = "args", .body =
    \\set my [namespace which my]
    \\set args [lmap a $args {uplevel 1 [list $my Resolve $a]}]
    \\set current [uplevel 1 [list $my Get]]
    \\foreach a $args {
    \\    if {$a ni $current} {lappend current $a}
    \\}
    \\uplevel 1 [list $my Set $current]
    , .exported = true },
    .{ .name = "-remove", .params = "args", .body =
    \\set my [namespace which my]
    \\set args [lmap a $args {uplevel 1 [list $my Resolve $a]}]
    \\set new {}
    \\foreach e [uplevel 1 [list $my Get]] {
    \\    if {$e ni $args} {lappend new $e}
    \\}
    \\uplevel 1 [list $my Set $new]
    , .exported = true },
};

const SlotKind = enum { filter, mixin, superclass, variable, readable, writable };

fn makeSlots(it: *Interp, st: *State) Error!void {
    const a = it.alloc();
    // The commands that start the state give way to the objects.
    for (slot_names) |n| {
        if (it.commands.get(n[2..])) |c| if (c.impl == .native and c.impl.native == rootCmd) {
            _ = it.commands.remove(n[2..]);
        };
    }
    it.epoch += 1;
    const slot = try newObject(it, st, st.class_class, "::oo::Slot", null);
    const sm = &slot.cls.?.methods;
    for (slot_methods) |d| {
        const m = try a.create(Method);
        m.* = .{ .name = d.name, .kind = .proc, .params = .{ .str = d.params }, .body = .{ .str = d.body }, .owner = slot, .exported = d.exported };
        try sm.put(a, d.name, m);
    }
    if (it.tcl9()) for (slot_methods_91) |d| {
        const m = try a.create(Method);
        m.* = .{ .name = d.name, .kind = .proc, .params = .{ .str = d.params }, .body = .{ .str = d.body }, .owner = slot, .exported = d.exported };
        try sm.put(a, d.name, m);
    };
    try forwardTo(it, sm, slot, "--default-operation", "-append");
    // `destroy` of a slot is not public.
    const hide = try a.create(Method);
    hide.* = .{ .name = "destroy", .owner = slot, .exported = false };
    try sm.put(a, "destroy", hide);
    inline for (.{
        .{ "::oo::define::filter", SlotKind.filter, false },
        .{ "::oo::define::mixin", SlotKind.mixin, false },
        .{ "::oo::define::superclass", SlotKind.superclass, false },
        .{ "::oo::define::variable", SlotKind.variable, false },
        .{ "::oo::objdefine::filter", SlotKind.filter, true },
        .{ "::oo::objdefine::mixin", SlotKind.mixin, true },
        .{ "::oo::objdefine::variable", SlotKind.variable, true },
    }) |d| {
        const o = try newObject(it, st, slot, d[0], null);
        try native(it, &(try o.wr(it.alloc())).methods, o, "Get", SlotAccess(d[1], d[2]).get, false);
        try native(it, &(try o.wr(it.alloc())).methods, o, "Set", SlotAccess(d[1], d[2]).set, false);
        // A mixin and a superclass replace their list by default.
        if (d[1] == .mixin or d[1] == .superclass) {
            try forwardTo(it, &(try o.wr(it.alloc())).methods, o, "--default-operation", "-set");
            if (it.tcl9()) try native(it, &(try o.wr(it.alloc())).methods, o, "Resolve", ResolveClass.resolve, false);
        }
    }
    // The slots of the properties of Tcl 9.1 (TIP 558).
    if (it.tcl9()) {
        _ = try it.internNs("oo::configuresupport");
        inline for (.{
            .{ "::oo::configuresupport::readableproperties", SlotKind.readable, false },
            .{ "::oo::configuresupport::writableproperties", SlotKind.writable, false },
            .{ "::oo::configuresupport::objreadableproperties", SlotKind.readable, true },
            .{ "::oo::configuresupport::objwritableproperties", SlotKind.writable, true },
        }) |d| {
            const o = try newObject(it, st, slot, d[0], null);
            try native(it, &(try o.wr(it.alloc())).methods, o, "Get", SlotAccess(d[1], d[2]).get, false);
            try native(it, &(try o.wr(it.alloc())).methods, o, "Set", SlotAccess(d[1], d[2]).set, false);
        }
    }
}

/// `Resolve` of a class slot: a class name becomes the full name of the
/// class, and any other word stays as it is.
const ResolveClass = struct {
    fn resolve(it: *Interp, _: *State, call: *Call, args: []const Value) Error!Value {
        if (args.len != 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} list\"", .{try it.str(call.argv[0])});
        const word = try it.str(args[0]);
        const o = (try findObject(it, word)) orelse return args[0];
        if (o.cls == null) return args[0];
        return fullV(it, o);
    }
};

/// A method that forwards to `my OP`.
fn forwardTo(it: *Interp, map: *Methods, owner: *Object, name: []const u8, op: []const u8) Error!void {
    const a = it.alloc();
    const m = try a.create(Method);
    m.* = .{ .name = name, .kind = .forward, .forward = try a.dupe(Value, &.{ .{ .str = "my" }, .{ .str = op } }), .owner = owner };
    try map.put(a, name, m);
}

/// The Get and Set methods of one slot object.
fn SlotAccess(comptime kind: SlotKind, comptime on_object: bool) type {
    return struct {
        fn target(it: *Interp, st: *State) Error!*Object {
            if (st.defs.items.len == 0) return it.failCode("TCL OO MONKEY_BUSINESS", "this command may only be called from within the context of an ::oo::define or ::oo::objdefine command", .{});
            const o = st.defs.items[st.defs.items.len - 1].obj;
            if (o.dead) return it.failCode("TCL OO MONKEY_BUSINESS", "this command cannot be called when the object has been deleted", .{});
            if (!on_object and o.cls == null) return it.failCode("TCL OO MONKEY_BUSINESS", "attempt to misuse API", .{});
            return o;
        }

        fn wrong(it: *Interp, call: *Call, extra: []const u8) Error {
            return wrongCall(it, call, extra);
        }

        fn get(it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value {
            if (args.len != 0) return wrong(it, call, "");
            const o = try target(it, st);
            const a = it.alloc();
            var out: std.ArrayList(Value) = .empty;
            switch (kind) {
                .filter => for ((if (on_object) o.rd().filters else o.cls.?.filters).items) |f| try out.append(a, .{ .str = f }),
                .variable => for ((if (st.defs.items[st.defs.items.len - 1].private) (if (on_object) o.rd().pvars else o.cls.?.pvars) else (if (on_object) o.rd().vars else o.cls.?.vars)).items) |v| try out.append(a, .{ .str = v }),
                .mixin => for ((if (on_object) o.rd().mixins else o.cls.?.mixins).items) |m| try out.append(a, try fullV(it, m)),
                .superclass => for (o.cls.?.supers.items) |c| try out.append(a, try fullV(it, c)),
                .readable, .writable => for ((try propList(a, o, kind == .writable, on_object)).items) |n| try out.append(a, .{ .str = n }),
            }
            return value.newList(a, out.items);
        }

        fn set(it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value {
            if (args.len != 1) return wrong(it, call, " list");
            const o = try target(it, st);
            const a = it.alloc();
            const items = try it.list(args[0]);
            // A property slot keeps each name once (TIP 558).
            if (kind == .readable or kind == .writable) {
                const list = try propList(a, o, kind == .writable, on_object);
                list.clearRetainingCapacity();
                for (items) |v| {
                    const n = try it.str(v);
                    for (list.items) |x| {
                        if (eql(x, n)) break;
                    } else try list.append(a, try a.dupe(u8, n));
                }
                return Value.empty;
            }
            const words = try a.alloc(Value, items.len + 2);
            words[0] = .{ .str = @tagName(kind) };
            words[1] = .{ .str = "-set" };
            @memcpy(words[2..], items);
            const top = st.defs.items[st.defs.items.len - 1];
            try st.defs.append(a, .{ .obj = o, .on_object = on_object, .from = top.from, .private = top.private });
            defer _ = st.defs.pop();
            return defineOne(it, st, @tagName(kind), words);
        }
    };
}

/// The list of the readable or the writable properties of `o` itself,
/// or of the class `o`.
fn propList(a: std.mem.Allocator, o: *Object, writable: bool, on_object: bool) Error!*std.ArrayList([]const u8) {
    if (on_object) {
        const m = try o.wr(a);
        return if (writable) &m.props_w else &m.props_r;
    }
    return if (writable) &o.cls.?.props_w else &o.cls.?.props_r;
}

/// Adds the properties of the class `c`, its mixins, and its
/// superclasses to `out`, once each.
fn classProps(a: std.mem.Allocator, c: *Object, writable: bool, out: *std.ArrayList([]const u8), depth: u32) Error!void {
    const cls = c.cls orelse return;
    if (depth > 64) return;
    for (cls.mixins.items) |m| try classProps(a, m, writable, out, depth + 1);
    try addProps(a, (if (writable) cls.props_w else cls.props_r).items, out);
    for (cls.supers.items) |x| try classProps(a, x, writable, out, depth + 1);
}

fn addProps(a: std.mem.Allocator, items: []const []const u8, out: *std.ArrayList([]const u8)) Error!void {
    for (items) |n| {
        for (out.items) |x| {
            if (eql(x, n)) break;
        } else try out.append(a, n);
    }
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// `info class properties` and `info object properties` (TIP 558): the
/// sorted readable properties, or with `-writable` the writable ones.
/// `-all` adds those of the classes and the mixins.
fn infoProps(it: *Interp, o: *Object, on_object: bool, opts: []const Value) Error!Value {
    const a = it.alloc();
    var all = false;
    var writable = false;
    for (opts) |v| {
        const w = try it.str(v);
        const names = [_][]const u8{ "-all", "-readable", "-writable" };
        var hit: ?usize = null;
        for (names, 0..) |n, k| {
            if (w.len > 0 and std.mem.startsWith(u8, n, w)) hit = if (hit == null) k else 99;
        }
        const k = hit orelse 99;
        if (k == 99) return it.failWord("TCL LOOKUP INDEX option", w, "{s} option \"{s}\": must be -all, -readable, or -writable", .{ if (hit == null) "bad" else "ambiguous", w });
        switch (k) {
            0 => all = true,
            1 => writable = false,
            else => writable = true,
        }
    }
    var out: std.ArrayList([]const u8) = .empty;
    if (on_object) {
        try addProps(a, (if (writable) o.rd().props_w else o.rd().props_r).items, &out);
        if (all) {
            for (o.rd().mixins.items) |m| try classProps(a, m, writable, &out, 0);
            try classProps(a, o.class, writable, &out, 0);
        }
    } else if (all) {
        try classProps(a, o, writable, &out, 0);
    } else {
        try addProps(a, (if (writable) o.cls.?.props_w else o.cls.?.props_r).items, &out);
    }
    std.mem.sort([]const u8, out.items, {}, lessStr);
    return strings(it, out.items);
}

/// Adds a command of the object `o`. `fresh_ns` is true when
/// `newObject` made the namespace of the object (`Interp.addCommand`).
fn command(it: *Interp, key: []const u8, f: interp.NativeFn, o: *Object, fresh_ns: bool) Error!void {
    const c = try it.alloc().create(interp.Command);
    c.* = .{ .name = key, .impl = .{ .native = f }, .ctx = o };
    try it.addCommand(key, c, fresh_ns);
}

fn native(it: *Interp, map: *Methods, owner: *Object, name: []const u8, f: Native, exported: bool) Error!void {
    const m = try it.alloc().create(Method);
    m.* = .{ .name = name, .kind = .native, .native = f, .exported = exported, .owner = owner };
    try map.put(it.alloc(), name, m);
}

/// The object of a command name, or null.
fn lookup(it: *Interp, word: []const u8) ?*Object {
    const c = it.findCommand(word) orelse return null;
    if (c.impl != .native or c.impl.native != objCmd) return null;
    const o: *Object = @ptrCast(@alignCast(c.ctx.?));
    return if (o.dead) null else o;
}

/// True when WORD names the command of an object, also one in its
/// destroy.
fn hasObjCmd(it: *Interp, word: []const u8) bool {
    const c = it.findCommand(word) orelse return false;
    return c.impl == .native and c.impl.native == objCmd;
}

fn need(it: *Interp, v: Value) Error!*Object {
    const word = try it.str(v);
    return lookup(it, word) orelse it.failCode(try lookupCode(it, "OBJECT", word), "{s} does not refer to an object", .{word});
}

/// The object that a word names inside a definition or outside, or null.
fn findObject(it: *Interp, word: []const u8) Error!?*Object {
    const st: *State = @ptrCast(@alignCast(it.oo.?));
    var found: ?*Object = null;
    if (st.defs.items.len > 0 and !std.mem.startsWith(u8, word, "::")) {
        // Inside a definition, a name resolves in the namespace of the
        // caller of the definition, then in the global namespace, as
        // GetClassInOuterContext of Tcl: in ::oo::define, `mixin` is
        // the slot, not a class of the caller.
        var i = st.defs.items.len;
        while (i > 0 and found == null) {
            i -= 1;
            const from = st.defs.items[i].from;
            found = lookup(it, try std.fmt.allocPrint(it.alloc(), "::{s}{s}{s}", .{ from, if (from.len > 0) "::" else "", word }));
        }
        if (found == null) found = lookup(it, try std.fmt.allocPrint(it.alloc(), "::{s}", .{word}));
    } else found = lookup(it, word);
    return found;
}

fn needClass(it: *Interp, v: Value) Error!*Object {
    const word = try it.str(v);
    const found = try findObject(it, word);
    // As Tcl, a name with no object is the error of an object.
    const o = found orelse return it.failCode(try lookupCode(it, "OBJECT", word), "{s} does not refer to an object", .{word});
    if (o.cls == null) return it.failCode(try lookupCode(it, "CLASS", word), "\"{s}\" is not a class", .{word});
    return o;
}

/// True when `c` is `top` or has it as an ancestor.
fn inherits(c: *const Object, top: *const Object) bool {
    if (c == top) return true;
    const cls = c.cls orelse return false;
    for (cls.supers.items) |s| if (inherits(s, top)) return true;
    for (cls.mixins.items) |s| if (inherits(s, top)) return true;
    return false;
}

fn isA(o: *const Object, c: *const Object) bool {
    return inherits(o.class, c) or isMixed(o, c);
}

/// The class `c` is a mixin of the object itself, or an ancestor of one.
fn isMixed(o: *const Object, c: *const Object) bool {
    for (o.rd().mixins.items) |m| if (inherits(m, c)) return true;
    return false;
}

/// Lets the methods of `o` find `self`, `next`, and `nextto`, and in Tcl 9.1
/// the procs of `oo::Helpers`, through the namespace path of the object.
fn helperPath(it: *Interp, o: *Object) Error!void {
    const path = try it.alloc().alloc([]const u8, 1);
    path[0] = try it.internNs("oo::Helpers");
    try it.spaces.index.pathSet(it, path);
    it.setNsPath(it.nsRecord(o.ns).?, path);
}

fn newObject(it: *Interp, st: *State, class: *Object, name_in: ?[]const u8, ns_in: ?[]const u8) Error!*Object {
    const a = it.alloc();
    const id = st.next_id;
    st.next_id += 1;
    // The name of a new namespace is made on the stack: `internNs` keeps
    // the one copy, which is also the key of the command.
    var name_buf: [32]u8 = undefined;
    const space = if (ns_in) |n| std.mem.trimStart(u8, n, ":") else std.fmt.bufPrint(&name_buf, "oo::Obj{d}", .{id}) catch unreachable;
    if (ns_in != null and it.spaces.names.contains(space)) return it.fail("can't create namespace \"{s}\": already exists", .{ns_in.?});
    var key = if (name_in) |n| try it.qualify(n) else space;
    if (name_in != null) if (it.commands.get(key)) |c| if (!@import("ns.zig").unseen(it, key, c)) return it.failCode("TCL OO OVERWRITE_OBJECT", "can't create object \"{s}\": command already exists with that name", .{name_in.?});
    const fresh = !it.spaces.names.contains(space);
    const o = try a.create(Object);
    it.making_obj_ns = true;
    const ns = it.internNs(space);
    it.making_obj_ns = false;
    if (name_in == null) key = try ns;
    o.* = .{ .name = key, .ns = try ns, .class = class, .id = id };
    // The namespace of an object finds the helpers (`callback`, `link`, ...
    // of Tcl 9.1, and the procs of a script) through its namespace path.
    try helperPath(it, o);
    // A new class can change the chains of the cache. A new object that
    // is no class is in no chain of another object, and its own cache
    // is empty.
    const cc = class.cls.?;
    if (cc.meta_epoch != st.epoch) {
        cc.meta = inherits(class, st.class_class);
        cc.meta_epoch = st.epoch;
    }
    if (cc.meta) {
        st.epoch += 1;
        o.cls = try a.create(Class);
        o.cls.?.* = .{};
        try o.cls.?.supers.append(a, st.object_class);
        try st.object_class.cls.?.subs.append(a, o);
    }
    try class.cls.?.instances.append(a, o);
    try st.all.append(a, o);
    try command(it, key, objCmd, o, fresh);
    try command(it, try std.mem.concat(a, u8, &.{ o.ns, "::my" }), myCmd, o, fresh);
    if (it.tcl9()) try command(it, try std.mem.concat(a, u8, &.{ o.ns, "::myclass" }), myClassCmd, o, fresh);
    return o;
}

/// Ends an object: the destructors, the instances and subclasses of a
/// class, the namespace, and the command.
fn destroy(it: *Interp, st: *State, o: *Object, run_dtor: bool, traces: Traces) Error!void {
    _ = try destroyMode(it, st, o, run_dtor, false, traces);
}

/// When the end of an object runs the delete traces of its command: Tcl
/// deletes the command first at the end of a class, and the destructor
/// first at a call of `destroy` and at the end of its namespace. `none` is
/// for a caller that ran them.
const Traces = enum { none, first, last };

fn runTraces(it: *Interp, o: *Object, key: []const u8) Error!void {
    if (it.traces.made == 0) return;
    const c = it.commands.get(key) orelse return;
    if (c.ctx != @as(?*anyopaque, o) or c.traces == null) return;
    const s = @import("trace.zig").State.take(it);
    defer s.back(it);
    @import("trace.zig").commandEvent(it, c, key, "", 2) catch |e| if (e == error.OutOfMemory or it.uncatchable()) return e;
}

/// `destroy` with the result of the destructors. `explicit` is a call of
/// the method `destroy`, which gives that result and their error.
fn destroyMode(it: *Interp, st: *State, o: *Object, run_dtor: bool, explicit: bool, traces: Traces) Error!Value {
    var given = Value.empty;
    if (o.dead) return given;
    if (o.in_dtor and !o.early) {
        // The command goes already: it leaves the table, and the object
        // stays until its destructor is done, as in Tcl.
        try removeCommand(it, o, objCmd);
        it.epoch += 1;
        return given;
    }
    const again = o.in_dtor;
    // The end of a class changes the chains of other objects. An object
    // that is no class is in no chain of another object: its methods
    // are in its own chains only, and a mixin is a class.
    const bump = o.cls != null;
    if (bump) st.epoch += 1;
    defer if (bump) {
        st.epoch += 1;
    };
    o.in_dtor = true;
    const a = it.alloc();
    var failure: ?Error = null;
    var fail_result: Value = Value.empty;
    var fail_info: std.ArrayList(u8) = .empty;
    var fail_code: Value = Value.empty;
    if (traces == .first and !again) {
        try runTraces(it, o, o.name);
        if (o.dead) return given;
    }
    if (run_dtor and !again and !o.no_dtor) {
        o.early = explicit;
        var chain: std.ArrayList(Link) = .empty;
        try special(a, o, &chain, .dtor);
        if (chain.items.len > 0) {
            const words = try a.dupe(Value, &.{ try fullV(it, o), .{ .str = "destroy" } });
            var call: Call = .{ .obj = o, .chain = chain.items, .at = 0, .argv = words, .skip = 2, .name = "<destructor>", .kind = .dtor, .shown = &.{} };
            const saved = it.result;
            // The destructor of a call of `destroy` is one more level, as
            // in Tcl.
            it.lev += @intFromBool(explicit);
            defer it.lev -= @intFromBool(explicit);
            given = run(it, st, &call) catch |e| none: {
                if (e == error.OutOfMemory or (e == error.TclError and it.uncatchable())) {
                    // The object stays, and its next end runs the
                    // destructor again.
                    if (!o.dead) {
                        o.in_dtor = false;
                        o.early = false;
                    }
                    return e;
                }
                if (explicit) {
                    failure = e;
                    fail_result = it.result;
                    fail_info = it.err.info;
                    fail_code = it.err.code;
                } else
                // Each code of a destructor other than ok goes to the
                // background handler.
                if (it.capabilities & @backingInt(interp.Capability.event) != 0) {
                    var c: cmds.Caught = .{ .res = it.result, .code = switch (e) {
                        error.TclReturn => 2,
                        error.TclBreak => 3,
                        error.TclContinue => 4,
                        error.TclCustom => it.customCode(),
                        else => 1,
                    } };
                    if (c.code == 1) {
                        try it.finishError();
                        c.error_info = it.last_info;
                        c.error_code = it.err.code;
                    }
                    @import("event.zig").background(it, c) catch {};
                }
                break :none Value.empty;
            };
            if (failure == null) it.result = saved;
        }
    }
    // The destructor and a trace can end the object: nothing is left to do
    // then.
    if (!o.dead and traces == .last and !again) try runTraces(it, o, o.name);
    if (!o.dead) try finish(it, st, o);
    if (failure) |e| {
        it.result = fail_result;
        it.err.info = fail_info;
        it.err.code = fail_code;
        return e;
    }
    return given;
}

/// The end of an object after its destructors: the instances and the
/// subclasses of a class, the namespace, and the command.
fn finish(it: *Interp, st: *State, o: *Object) Error!void {
    const a = it.alloc();
    o.early = false;
    if (o.cls) |c| {
        try endUsers(it, st, o, false);
        for (c.supers.items) |s| if (s.cls) |sc| drop(&sc.subs, o);
        for (c.mixins.items) |m| unlinkMixin(m, o, false);
    }
    for (o.rd().mixins.items) |m| unlinkMixin(m, o, true);
    // An object that is a member of the namespace and ends below finds no
    // method here (`objCmd`), but one that ended above did.
    o.dead = true;
    // The drops below and the restarts of the callers each scan the
    // list of all objects.
    try cmds.chargeEntries(it, st.all.count());
    if (o.class.cls) |cc| cc.instances.remove(o);
    st.all.remove(o);
    if (it.traces.made != 0) try runTraces(it, o, try std.mem.concat(a, u8, &.{ o.ns, "::my" }));
    try removeCommand(it, o, myCmd);
    it.epoch += 1;
    unpinCells(it, o);
    const words = try a.dupe(Value, &.{ .{ .str = "namespace" }, .{ .str = "delete" }, .{ .str = try std.mem.concat(a, u8, &.{ "::", o.ns }) } });
    const saved = it.result;
    // The namespace of an object whose destructor ran: `namespace delete`
    // can take its fast path (`ns.NsIndex`).
    const was = it.object_ns_ending;
    it.object_ns_ending = o.ns;
    if (it.spaces.names.contains(o.ns)) _ = it.callWords(words) catch |e| {
        it.object_ns_ending = was;
        if (e == error.OutOfMemory) return e;
    };
    it.object_ns_ending = was;
    it.result = saved;
    // The command of the object stays while its namespace goes away, as
    // in Tcl: an object of the namespace that calls it in its destructor
    // finds no method (bug 7842f33a5c).
    try removeCommand(it, o, objCmd);
    o.gone = true;
    it.epoch += 1;
}

/// Ends the objects that need the class `o`, in the order of Tcl and each
/// list from its end: the classes that mix it in, its subclasses, and its
/// instances with the objects that mix it in. A destructor can change each
/// list, so each turn reads its last entry again. With
/// `stays`, `o` stays as an object that is no class.
fn endUsers(it: *Interp, st: *State, o: *Object, stays: bool) Error!void {
    const c = o.cls.?;
    while (c.mixed_subs.items.len > 0) {
        const x = c.mixed_subs.items[c.mixed_subs.items.len - 1];
        if (x != o and canEnd(x)) try destroy(it, st, x, true, .first);
        // An object whose destructor runs above keeps no class that ended.
        if (has(c.mixed_subs.items, x)) {
            unlinkMixin(o, x, false);
            if (x.cls) |xc| drop(&xc.mixins, o);
        }
    }
    while (c.subs.items.len > 0) {
        const x = c.subs.items[c.subs.items.len - 1];
        if (canEnd(x)) try destroy(it, st, x, true, .first);
        drop(&c.subs, x);
    }
    while (true) {
        const last = c.instances.last();
        if (c.mixed.items.len > 0) {
            const e = c.mixed.items[c.mixed.items.len - 1];
            if (last == null or e.before > last.?.id) {
                const x = e.obj;
                if (x != o and canEnd(x)) try destroy(it, st, x, true, .first);
                // The end of the object took its entry out. An object that
                // stays loses the mixin here.
                if (x.more) |more| drop(&more.mixins, o);
                unlinkMixin(o, x, true);
                continue;
            }
        }
        const x = last orelse break;
        if (x != o and canEnd(x)) try destroy(it, st, x, true, .first);
        c.instances.remove(x);
        // An object whose destructor runs above needs a class for its calls.
        if (stays and !x.dead) {
            x.class = st.object_class;
            try st.object_class.cls.?.instances.append(it.alloc(), x);
            st.epoch += 1;
        }
    }
}

/// Adds `o` to the users of the mixin `m`: as an object, or as a class.
fn linkMixin(a: std.mem.Allocator, st: *const State, m: *Object, o: *Object, on_object: bool) Error!void {
    const c = m.cls.?;
    // An instance of the class is one of its users already.
    if (on_object and o.class == m) return;
    if (on_object) try c.mixed.append(a, .{ .obj = o, .before = st.next_id }) else try c.mixed_subs.append(a, o);
}

/// Takes one entry of `o` out of the users of the mixin `m`.
fn unlinkMixin(m: *Object, o: *const Object, on_object: bool) void {
    const c = m.cls orelse return;
    if (!on_object) return drop(&c.mixed_subs, o);
    var i = c.mixed.items.len;
    while (i > 0) {
        i -= 1;
        if (c.mixed.items[i].obj == o) {
            _ = c.mixed.orderedRemove(i);
            return;
        }
    }
}

/// The object can end now: its end did not start, or its destructor runs
/// for its method `destroy`.
fn canEnd(o: *const Object) bool {
    return !o.dead and (!o.in_dtor or o.early);
}

/// Removes a command of an object that ended: the object (`objCmd`) or
/// its `my` (`myCmd`). The command at the name of its start is a lookup;
/// after a `rename` a walk of the command table finds it.
fn removeCommand(it: *Interp, o: *Object, f: interp.NativeFn) Error!void {
    var my_buf: [512]u8 = undefined;
    const start: ?[]const u8 = if (f == objCmd) o.name else std.fmt.bufPrint(&my_buf, "{s}::my", .{o.ns}) catch null;
    if (start) |k| if (it.commands.get(k)) |c| if (c.impl == .native and c.impl.native == f and c.ctx == @as(?*anyopaque, o)) {
        _ = it.commands.remove(k);
        return cmds.chargeEntries(it, 1);
    };
    try cmds.chargeEntries(it, it.commands.count());
    var iter = it.commands.iterator();
    while (iter.next()) |e| {
        const c = e.value_ptr.*;
        if (c.impl == .native and c.impl.native == f and c.ctx == @as(?*anyopaque, o)) {
            _ = it.commands.remove(e.key_ptr.*);
            return;
        }
    }
}

/// The type of a method in `self call`, `info object call`, and `info
/// class methodtype`. At the level of Tcl 8.6, `<cloned>` of oo::object is
/// a method with a body.
fn implName(it: *Interp, m: *const Method) Error![]const u8 {
    return switch (m.kind) {
        .proc => "method",
        .forward => "forward",
        else => if (!it.tcl9() and eql(m.name, "<cloned>")) "method" else try std.fmt.allocPrint(it.alloc(), "core method: \"{s}\"", .{m.name}),
    };
}

/// Ends the objects of a namespace that goes away: an object with this
/// namespace, and with a `prefix`, each object with a command below it. An
/// ended namespace of the same name that still runs keeps its objects.
pub fn namespaceGone(it: *Interp, space: []const u8, prefix: ?[]const u8) Error!void {
    const st: *State = @ptrCast(@alignCast(it.oo orelse return));
    var i: usize = 0;
    while (i < st.all.slots.items.len) {
        const o = st.all.slots.items[i] orelse {
            i += 1;
            continue;
        };
        const inside = eql(o.ns, space) or if (prefix) |p| std.mem.startsWith(u8, o.ns, p) or std.mem.startsWith(u8, o.name, p) and !@import("ns.zig").ofOlder(it, objCmd, o) else false;
        if (inside and canEnd(o) and o != st.object_class and o != st.class_class) {
            try destroy(it, st, o, true, .last);
            i = 0;
            continue;
        }
        i += 1;
    }
}

/// Called when a command of an object goes away through `rename`.
/// A rename of the command of an object gives the object its new name,
/// as in Tcl: `info object class`, `self`, and the traces name it.
pub fn commandRenamed(c: *interp.Command, key: []const u8) void {
    if (c.impl != .native or c.impl.native != objCmd) return;
    const o: *Object = @ptrCast(@alignCast(c.ctx.?));
    o.name = key;
}

/// True when `c` is the command of an object whose destructor runs or
/// that ended: a delete of it runs no delete trace, and `commandGone` does
/// the rest, as a delete of a command that Tcl deletes already.
pub fn ending(c: *interp.Command) bool {
    if (c.impl != .native or c.impl.native != objCmd) return false;
    const o: *Object = @ptrCast(@alignCast(c.ctx.?));
    return o.dead or (o.in_dtor and !o.early);
}

pub fn isObjectCommand(c: *interp.Command) bool {
    return c.impl == .native and c.impl.native == objCmd;
}

pub fn commandGone(it: *Interp, c: *interp.Command) void {
    if (c.impl != .native or c.impl.native != objCmd) return;
    const st: *State = @ptrCast(@alignCast(it.oo orelse return));
    const o: *Object = @ptrCast(@alignCast(c.ctx.?));
    destroy(it, st, o, true, .none) catch {};
}

// ---- The call chain ----

/// Adds a method to a chain. One that the chain has already goes to the
/// end of it, and a filter keeps its first `by` there.
fn addLink(a: std.mem.Allocator, out: *std.ArrayList(Link), m: *Method, by: ?*Object) Error!void {
    var link: Link = .{ .m = m, .by = by };
    for (out.items, 0..) |l, i| {
        if (l.m == m and (l.by != null) == (by != null)) {
            link = out.orderedRemove(i);
            break;
        }
    }
    try out.append(a, link);
}

/// The part of the methods that one step of a walk can see. The first
/// entry of the name on a way from the object to a superclass gives the
/// export state for the rest of this way. A mixin is a way of its own:
/// its entry changes nothing for the class that has the mixin.
const View = struct {
    /// The call sees only the exported methods.
    public: bool,
    /// An entry of this way was exported, or the call sees each method.
    known: bool = false,

    const all: View = .{ .public = false, .known = true };

    /// The view after the entry `m`, or null when `m` ends the way.
    fn past(v: View, m: *const Method) ?View {
        if (v.known or m.private) return v;
        return if (v.public and !isExported(m)) null else .{ .public = v.public, .known = true };
    }
};

fn isExported(m: *const Method) bool {
    return m.exported orelse byName(m.name);
}

/// Adds the methods of a class and its ancestors. `part` 0 adds the
/// mixins and the classes, 1 only the mixins of the classes, and 2
/// only the classes.
fn classLinks(a: std.mem.Allocator, c: *Object, name: []const u8, out: *std.ArrayList(Link), by: ?*Object, depth: u32, part: u8, view: View) Error!void {
    const cls = c.cls orelse return;
    if (depth > 64) return;
    if (part != 2) for (cls.mixins.items) |m| try classLinks(a, m, name, out, by, depth + 1, 0, view);
    var rest = view;
    if (cls.methods.get(name)) |m| {
        rest = view.past(m) orelse return;
        if (part != 1 and m.kind != .none and !m.private) try addLink(a, out, m, by);
    }
    for (cls.supers.items) |s| try classLinks(a, s, name, out, by, depth + 1, part, rest);
}

/// The links of a class for its instances: the mixins of the class and of
/// its ancestors first.
fn instanceLinks(a: std.mem.Allocator, c: *Object, name: []const u8, out: *std.ArrayList(Link), by: ?*Object, view: View) Error!void {
    try classLinks(a, c, name, out, by, 0, 1, view);
    try classLinks(a, c, name, out, by, 0, 2, view);
}

/// The delegates of a class object and of its ancestors, as implicit
/// mixins of the class object (TIP 478: classmethod).
fn delegateLinks(a: std.mem.Allocator, c: *Object, name: []const u8, out: *std.ArrayList(Link), by: ?*Object, depth: u32, view: View) Error!void {
    const cls = c.cls orelse return;
    if (depth > 64) return;
    if (cls.delegate) |d| try classLinks(a, d, name, out, by, 0, 0, view);
    for (cls.supers.items) |s| try delegateLinks(a, s, name, out, by, depth + 1, view);
}

fn methodLinks(it: *Interp, o: *Object, name: []const u8, out: *std.ArrayList(Link), by: ?*Object, given: View) Error!void {
    const a = it.alloc();
    const own = o.rd().methods.get(name);
    var view = given;
    var hidden = false;
    if (own) |m| {
        if (view.past(m)) |v| view = v else {
            // An `unexport` of the object itself hides the methods of its
            // class, and in Tcl 8.6 those of its mixins too.
            if (!it.tcl9()) return;
            hidden = true;
        }
    }
    for (o.rd().mixins.items) |m| try classLinks(a, m, name, out, by, 0, 0, view);
    if (o.cls != null) try delegateLinks(a, o, name, out, by, 0, view);
    if (hidden) return;
    try classLinks(a, o.class, name, out, by, 0, 1, view);
    if (own) |m| {
        if (m.kind != .none and !m.private) try addLink(a, out, m, by);
    }
    try classLinks(a, o.class, name, out, by, 0, 2, view);
}

/// The names of the filters of a class, each name one time. `seen` has
/// the names of the classes before it.
fn classFilters(a: std.mem.Allocator, c: *Object, seen: *std.ArrayList([]const u8), out: *std.ArrayList(Filter), depth: u32, part: u8) Error!void {
    const cls = c.cls orelse return;
    if (depth > 64) return;
    if (part != 2) for (cls.mixins.items) |m| try classFilters(a, m, seen, out, depth + 1, 0);
    if (part != 1) for (cls.filters.items) |f| {
        for (seen.items) |s| {
            if (eql(s, f)) break;
        } else {
            try seen.append(a, f);
            try out.append(a, .{ .name = f, .by = c });
        }
    };
    for (cls.supers.items) |s| try classFilters(a, s, seen, out, depth + 1, part);
}

/// The chain of a method call: the filters, then the methods. With
/// `public`, it has only the methods that a call of the object command
/// can see.
fn chainOf(it: *Interp, o: *Object, name: []const u8, out: *std.ArrayList(Link), public: bool) Error!void {
    const a = it.alloc();
    var filters: std.ArrayList(Filter) = .empty;
    if (!o.filtering) {
        // A name in the list of the object does not stop the same name of
        // a class: that one moves its methods to the end.
        var seen: std.ArrayList([]const u8) = .empty;
        for (o.rd().mixins.items) |m| try classFilters(a, m, &seen, &filters, 0, 0);
        for (o.rd().filters.items) |f| try filters.append(a, .{ .name = f, .by = o });
        try classFilters(a, o.class, &seen, &filters, 0, 1);
        try classFilters(a, o.class, &seen, &filters, 0, 2);
    }
    for (filters.items) |f| try methodLinks(it, o, f.name, out, f.by, .all);
    try methodLinks(it, o, name, out, null, if (public) .{ .public = true } else .all);
}

fn specialOf(c: *Class, kind: @FieldType(Call, "kind")) ?*Method {
    return if (kind == .ctor) c.ctor else c.dtor;
}

fn specialClass(a: std.mem.Allocator, c: *Object, out: *std.ArrayList(Link), kind: @FieldType(Call, "kind"), depth: u32, part: u8) Error!void {
    const cls = c.cls orelse return;
    if (depth > 64) return;
    if (part != 2) for (cls.mixins.items) |m| try specialClass(a, m, out, kind, depth + 1, 0);
    if (part != 1) if (specialOf(cls, kind)) |m| try addLink(a, out, m, null);
    for (cls.supers.items) |s| try specialClass(a, s, out, kind, depth + 1, part);
}

/// The chain of the constructors or of the destructors of an object. A
/// mixin of the object itself adds none, as in Tcl.
fn special(a: std.mem.Allocator, o: *Object, out: *std.ArrayList(Link), kind: @FieldType(Call, "kind")) Error!void {
    try specialClass(a, o.class, out, kind, 0, 1);
    try specialClass(a, o.class, out, kind, 0, 2);
}

/// The default of a new method: public when its name starts with a
/// lower-case letter.
fn byName(name: []const u8) bool {
    return name.len > 0 and std.ascii.isLower(name[0]);
}

/// The names of the methods of a list, in the order of the search. The
/// first entry of a name gives its export state, also over a mixin that
/// is callable, as in Tcl. A name is real when an entry has a body.
const NameSet = struct {
    map: std.StringArrayHashMapUnmanaged(struct { public: bool, real: bool }) = .empty,

    fn add(set: *NameSet, a: std.mem.Allocator, m: *const Method) Error!void {
        if (m.private) return;
        const e = try set.map.getOrPut(a, m.name);
        if (!e.found_existing) e.value_ptr.* = .{ .public = isExported(m), .real = false };
        if (m.kind != .none) e.value_ptr.real = true;
    }

    fn addClass(set: *NameSet, a: std.mem.Allocator, c: *Object, depth: u32) Error!void {
        const cls = c.cls orelse return;
        if (depth > 64) return;
        for (cls.mixins.items) |m| try set.addClass(a, m, depth + 1);
        for (cls.methods.values()) |m| try set.add(a, m);
        for (cls.supers.items) |s| try set.addClass(a, s, depth + 1);
    }

    /// The names of the real methods. `private` adds the names that are
    /// not exported.
    fn list(set: *const NameSet, a: std.mem.Allocator, private: bool) Error![][]const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (set.map.keys(), set.map.values()) |k, v| {
            if (v.real and (private or v.public)) try out.append(a, k);
        }
        return out.items;
    }
};

/// The method names of an object, sorted. `private` adds the names
/// that are not exported.
fn methodNames(it: *Interp, o: *Object, all: bool, private: bool) Error![]const []const u8 {
    const a = it.alloc();
    var set: NameSet = .{};
    for (o.rd().methods.values()) |m| try set.add(a, m);
    if (all) {
        // In Tcl 9.1, a method that the class itself does not export is
        // in no list, also when a mixin of the class exports it.
        if (it.tcl9()) if (o.class.cls) |c| for (c.methods.values()) |m| {
            if (!isExported(m)) try set.add(a, m);
        };
        try set.addClass(a, o.class, 0);
        for (o.rd().mixins.items) |m| try set.addClass(a, m, 0);
    }
    const out = try set.list(a, private);
    std.mem.sort([]const u8, out, {}, lessStr);
    return out;
}

// ---- Calls ----

fn definerVars(m: *const Method) struct { []const []const u8, u32, []const []const u8 } {
    const o = m.owner;
    // A method of a class uses the variables of the class. A method of
    // one object uses the variables of the object.
    if (ofClass(m)) {
        const c = o.cls.?;
        return .{ c.vars.items, c.var_stamp, c.pvars.items };
    }
    return .{ o.rd().vars.items, o.var_stamp, o.rd().pvars.items };
}

/// The method is a method, a constructor, or a destructor of its owner
/// as a class, not of its owner as an object.
fn ofClass(m: *const Method) bool {
    const c = m.owner.cls orelse return false;
    return c.methods.get(m.name) == m or c.ctor == m or c.dtor == m;
}

/// The name of the variable NAME of an object for the private variables
/// of `owner`, a class or an object: `ID : NAME` (TIP 500).
fn privateName(a: std.mem.Allocator, owner: *const Object, name: []const u8) Error![]const u8 {
    return std.fmt.allocPrint(a, "{d} : {s}", .{ owner.id, name });
}

/// The private variables that the method that runs sees, and their
/// owner: the variables of its class, or of its object.
fn callerPrivate(it: *Interp, st: *State, o: *const Object) ?struct { *const Object, []const []const u8 } {
    const c = current(it, st) orelse return null;
    if (c.obj != o) return null;
    const m = c.chain[c.at].m;
    if (ofClass(m)) return .{ m.owner, m.owner.cls.?.pvars.items };
    if (m.owner == o) return .{ m.owner, o.rd().pvars.items };
    return null;
}

/// The variable of the object that `my variable` and `my varname` reach
/// for NAME: a private variable of the caller, or NAME.
fn myVarName(it: *Interp, st: *State, o: *const Object, name: []const u8) Error![]const u8 {
    if (callerPrivate(it, st, o)) |cp| {
        const owner, const list = cp;
        for (list) |v| if (eql(v, name)) return privateName(it.alloc(), owner, name);
    }
    return name;
}

fn procOf(it: *Interp, st: *State, m: *Method) Error!*interp.Proc {
    // Each change of a variable list or a method table changes the
    // epoch, so the proc of the same epoch is still valid.
    if (m.proc) |p| if (m.proc_epoch == st.epoch) return p;
    const vars, const stamp, const pvars = definerVars(m);
    if (m.proc) |p| if (m.stamp == stamp) {
        m.proc_epoch = st.epoch;
        return p;
    };
    const a = it.alloc();
    var body = m.body;
    var prefixed = false;
    m.lazy = &.{};
    m.bind = &.{};
    m.bound = false;
    if (vars.len > 0 and pvars.len == 0 and plainNames(vars)) {
        // Each name is plain: the call links the names (`bindMethod`),
        // and the body stays as it is.
        const body_text = try it.str(m.body);
        var bind: std.ArrayList([]const u8) = .empty;
        var lazy: std.ArrayList([]const u8) = .empty;
        for (vars) |v| try (if (std.mem.indexOf(u8, body_text, v) == null) &lazy else &bind).append(a, v);
        m.bind = bind.items;
        m.lazy = lazy.items;
        m.bound = true;
    } else if (vars.len > 0 or pvars.len > 0) {
        // The declared variables link at the start of the body, on the
        // first line, so the line numbers of the body stay.
        var text: std.ArrayList(u8) = .empty;
        if (vars.len > 0) {
            // A name that the text of the body does not have can reach
            // the frame only by a lookup by name: it links at the first
            // miss of such a lookup (`flushLazy`). A name with ":" or
            // "(" links at the start.
            const body_text = try it.str(m.body);
            var lazy: std.ArrayList([]const u8) = .empty;
            try text.appendSlice(a, "::oo::Link");
            for (vars) |v| {
                if (std.mem.indexOf(u8, body_text, v) == null and std.mem.indexOfAny(u8, v, ":(") == null) {
                    try lazy.append(a, v);
                    continue;
                }
                try text.append(a, ' ');
                try value.appendElement(a, &text, v, true);
            }
            try text.append(a, ';');
            m.lazy = lazy.items;
        }
        if (pvars.len > 0) {
            try text.print(a, "::oo::LinkPrivate {d}", .{m.owner.id});
            for (pvars) |v| {
                try text.append(a, ' ');
                try value.appendElement(a, &text, v, true);
            }
            try text.append(a, ';');
        }
        try text.appendSlice(a, try it.str(m.body));
        body = .{ .str = text.items };
        prefixed = true;
    }
    const p = try cmds.makeProc(it, m.params, body);
    // The place of the body, when the body runs as written.
    if (m.line != 0 and !prefixed) {
        p.file = m.file;
        p.line = m.line;
        p.body_source = m.body_source;
        p.body_value = m.body_value;
    }
    m.proc = p;
    m.stamp = stamp;
    m.proc_epoch = st.epoch;
    return p;
}

/// Keeps in `m` the place of its body in a file, from the command of
/// the definition (`State.def_cmd`), whose last word is the body.
fn keepBodyOrigin(it: *Interp, st: *const State, m: *Method) Error!void {
    const c = st.def_cmd orelse return;
    var tmp: interp.Proc = .{ .params = &.{}, .has_args = false, .body = m.body, .params_text = Value.empty };
    try @import("infoframe.zig").bodyOrigin(it, &tmp, c, c.words.len - 1);
    m.file = tmp.file;
    m.line = tmp.line;
    m.body_source = tmp.body_source;
    m.body_value = tmp.body_value;
}

fn usage(it: *Interp, call: *const Call, p: *const interp.Proc) Error {
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "wrong # args: should be \"");
    for (call.shown orelse call.argv[0..call.skip], 0..) |w, i| {
        if (i > 0) try out.append(a, ' ');
        try out.appendSlice(a, try it.str(w));
    }
    for (p.params) |prm| {
        if (prm.default != null) try out.print(a, " ?{s}?", .{prm.name}) else try out.print(a, " {s}", .{prm.name});
    }
    try out.appendSlice(a, try it.restUsage(p));
    try out.append(a, '"');
    it.result = .{ .str = out.items };
    it.err.code = .{ .str = "TCL WRONGARGS" };
    return error.TclError;
}

/// The calls of methods that run in the current coroutine (or outside
/// each coroutine), from the first to the last.
fn calls(it: *Interp) []*Call {
    return @ptrCast(it.oo_calls.items);
}

/// Runs the link `call.at` of a chain.
fn run(it: *Interp, st: *State, call: *Call) Error!Value {
    const a = it.alloc();
    const m = call.chain[call.at].m;
    const args = call.argv[call.skip..];
    try it.oo_calls.append(a, call);
    defer _ = it.oo_calls.pop();
    const was_filtering = call.obj.filtering;
    if (call.chain[call.at].by != null) {
        call.obj.filtering = true;
    } else if (call.chain[0].by != null or call.kind != .method) {
        // The methods after the filters run with filters again. `nextto`
        // can pass the first of them. So does a destructor in a filter.
        call.obj.filtering = false;
    }
    defer call.obj.filtering = was_filtering;
    switch (m.kind) {
        .none => return Value.empty,
        // A native method or a forward keeps values in native frames, so
        // a proc body that it runs is not clean (see beginProcBody).
        .native => {
            it.gc.direct = 0;
            return m.native.?(it, st, call, args);
        },
        .forward => {
            it.gc.direct = 0;
            // The target can define the method again (`putMethod`).
            const prefix = m.forward;
            const words = try a.alloc(Value, prefix.len + args.len);
            @memcpy(words[0..prefix.len], prefix);
            @memcpy(words[prefix.len..], args);
            // The target of a forward resolves in the namespace of the object.
            const saved = it.ns;
            it.setNs(call.obj.ns);
            defer it.setNs(saved);
            // The target is one more level, as in Tcl: a forward can
            // reach itself with no proc call and no script between.
            try it.checkNative();
            it.lev += 1;
            defer it.lev -= 1;
            return it.callWords(words) catch |e| {
                if (e == error.TclError) try forwardWrongArgs(it, call, prefix);
                return e;
            };
        },
        .proc => {
            const p = try procOf(it, st, m);
            var required: usize = 0;
            for (p.params) |prm| {
                if (prm.default == null) required += 1;
            }
            // A parameter with no default after one with a default
            // needs a value too.
            var last_required: usize = 0;
            for (p.params, 0..) |prm, i| {
                if (prm.default == null) last_required = i + 1;
            }
            if (args.len < last_required or (args.len > p.params.len and !p.has_args)) return usage(it, call, p);
            p.ns = call.obj.ns;
            call.level = it.frame.level + 1;
            defer if (call.lazy_frame != null) {
                call.lazy_frame = null;
                it.lazy_links -= 1;
            };
            // `it.oo_calls` names this record, and its fields stay in use.
            const mark = try it.beginProcBody(call.argv, &.{ @intFromPtr(call.obj), @intFromPtr(call.chain.ptr), @intFromPtr(call.name.ptr), @intFromPtr(m), @intFromPtr(p) });
            defer it.endProcBody(mark);
            const info: FrameInfo = .{ .call = call, .m = m };
            return it.callMethodFast(p, call.argv, call.skip, null, &info) catch |e| {
                if (e == error.TclError and it.err.active) rewriteTrace(it, call, m) catch {};
                return e;
            };
        },
    }
}

/// A usage error of the target of a forward names the object and the
/// method in place of the words of the forward, as the ensemble rewrite of
/// Tcl (TclInitRewriteEnsemble): `forward test my handler` with `handler
/// {a b c}` gives `wrong # args: should be "foo test a b c"`. As in Tcl,
/// the words are counted, and only the first is compared.
fn forwardWrongArgs(it: *Interp, call: *const Call, prefix: []const Value) Error!void {
    if (prefix.len == 0) return;
    const code = it.str(it.err.code) catch return;
    if (!std.mem.eql(u8, code, "TCL WRONGARGS")) return;
    const head = "wrong # args: should be \"";
    const msg = it.str(it.result) catch return;
    if (!std.mem.startsWith(u8, msg, head) or msg.len < head.len + 1 or msg[msg.len - 1] != '"') return;
    const shown = it.list(.{ .str = msg[head.len .. msg.len - 1] }) catch return;
    if (shown.len < prefix.len) return;
    if (!ns_mod.sameCommand(try it.str(shown[0]), try it.str(prefix[0]))) return;
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, head);
    for (call.shown orelse call.argv[0..call.skip], 0..) |w, i| try ns_mod.addWord(a, &out, try it.str(w), i == 0);
    for (shown[prefix.len..]) |w| try ns_mod.addWord(a, &out, try it.str(w), false);
    try out.append(a, '"');
    it.result = .{ .str = out.items };
    if (std.mem.startsWith(u8, it.err.info.items, msg)) {
        var info: std.ArrayList(u8) = .empty;
        try info.appendSlice(a, out.items);
        try info.appendSlice(a, it.err.info.items[msg.len..]);
        it.err.info = info;
    }
}

/// The method of a method frame, for `info frame`.
const FrameInfo = struct { call: *const Call, m: *const Method };

/// The words of `info frame` for the method of a method frame `data`:
/// `method NAME class CLASS` or `method NAME object OBJECT`, as in Tcl.
pub fn frameInfo(it: *Interp, data: *const anyopaque, out: *std.ArrayList(Value)) Error!void {
    const info: *const FrameInfo = @ptrCast(@alignCast(data));
    const call, const m = .{ info.call, info.m };
    const a = it.alloc();
    const name: []const u8 = switch (call.kind) {
        .ctor => "<constructor>",
        .dtor => "<destructor>",
        .method => m.name,
    };
    const of_class = ofClass(m);
    try out.appendSlice(a, &.{ .{ .str = "method" }, .{ .str = name }, .{ .str = if (of_class) "class" else "object" }, try fullV(it, m.owner) });
}

/// Changes the last `(procedure ...)` line of the error trace to the
/// form of a method.
fn rewriteTrace(it: *Interp, call: *const Call, m: *const Method) Error!void {
    const text = it.err.info.items;
    const mark = "\n    (procedure \"";
    const at = std.mem.lastIndexOf(u8, text, mark) orelse return;
    const rest = text[at + mark.len ..];
    const q = std.mem.indexOf(u8, rest, "\" line ") orelse return;
    if (std.mem.indexOfScalar(u8, rest[q..], '\n') != null) return;
    const line = rest[q + 7 ..];
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, text[0..at]);
    const owner = try full(it, m.owner);
    const of_class = ofClass(m);
    switch (call.kind) {
        .ctor => try out.print(a, "\n    (class \"{s}\" constructor line {s}", .{ owner, line }),
        .dtor => try out.print(a, "\n    (class \"{s}\" destructor line {s}", .{ owner, line }),
        .method => if (of_class) {
            try out.print(a, "\n    (class \"{s}\" method \"{s}\" line {s}", .{ owner, m.name, line });
        } else try out.print(a, "\n    (object \"{s}\" method \"{s}\" line {s}", .{ owner, m.name, line }),
    }
    it.err.info = out;
}

/// Calls a method of an object. `argv[skip - 1]` is the method name.
fn invoke(it: *Interp, st: *State, o: *Object, argv: []const Value, skip: usize, public_only: bool) Error!Value {
    const a = it.alloc();
    const name = try it.str(argv[skip - 1]);
    if (st.has_private) if (privateOf(it, st, o, name)) |pm| {
        // A private method precedes the mixins, after the filters, and
        // `next` goes on to the chain of the name (TIP 500).
        var chain: std.ArrayList(Link) = .empty;
        try chainOf(it, o, name, &chain, public_only);
        var at: usize = 0;
        while (at < chain.items.len and chain.items[at].by != null) at += 1;
        try chain.insert(a, at, .{ .m = pm });
        var call: Call = .{ .obj = o, .chain = chain.items, .at = 0, .argv = argv, .skip = skip, .name = name };
        return run(it, st, &call);
    };
    // The chain depends on `filtering`, so a call from a filter does
    // not use the cache.
    const shared = plainObject(o);
    const ways: []ChainEntry = if (shared) instSet(o.class.cls.?, name) else if (o.chains) |c| c else &.{};
    if (!o.filtering) {
        for (ways) |*e| {
            if (e.epoch != st.epoch or e.public != public_only or !sameName(e.name, name)) continue;
            var call: Call = .{ .obj = o, .chain = e.chain, .at = 0, .argv = argv, .skip = skip, .name = name };
            return run(it, st, &call);
        }
    }
    var chain: std.ArrayList(Link) = .empty;
    try chainOf(it, o, name, &chain, public_only);
    var real = false;
    for (chain.items) |l| {
        if (l.by == null) real = true;
    }
    if (real and !o.filtering) {
        const e = if (shared) blk: {
            // An entry of an old epoch first, else the next in turn.
            for (ways) |*w| if (w.epoch != st.epoch) break :blk w;
            const c = o.class.cls.?;
            const w = &ways[c.next_inst];
            c.next_inst = (c.next_inst + 1) % inst_ways;
            break :blk w;
        } else blk: {
            const cache = o.chains orelse mk: {
                const c = try a.create([chain_ways]ChainEntry);
                c.* = @splat(.{});
                o.chains = c;
                break :mk c;
            };
            const e = &cache[o.next_chain];
            o.next_chain = (o.next_chain + 1) % chain_ways;
            break :blk e;
        };
        e.* = .{ .name = name, .epoch = st.epoch, .chain = chain.items, .public = public_only };
    }
    if (!real) {
        // The `unknown` method gets the name and the arguments.
        chain = .empty;
        try chainOf(it, o, "unknown", &chain, false);
        var call: Call = .{ .obj = o, .chain = chain.items, .at = 0, .argv = argv, .skip = skip - 1, .name = "unknown" };
        if (chain.items.len == 0) return mUnknown(it, st, &call, argv[skip - 1 ..]);
        return run(it, st, &call);
    }
    var call: Call = .{ .obj = o, .chain = chain.items, .at = 0, .argv = argv, .skip = skip, .name = name };
    return run(it, st, &call);
}

/// The private method NAME that the method that runs can call on `o`: a
/// private method of its class when `o` is an instance of that class, or
/// a private method of its object when `o` is that object (TIP 500).
fn privateOf(it: *Interp, st: *State, o: *Object, name: []const u8) ?*Method {
    const c = current(it, st) orelse return null;
    const m = c.chain[c.at].m;
    if (!m.owner.has_private) return null;
    if (ofClass(m)) {
        if (!isA(o, m.owner)) return null;
        const pm = m.owner.cls.?.methods.get(name) orelse return null;
        return if (pm.private and pm.kind != .none) pm else null;
    }
    if (m.owner != o) return null;
    const pm = o.rd().methods.get(name) orelse return null;
    return if (pm.private and pm.kind != .none) pm else null;
}

/// Adds the names of the private methods that the method that runs can
/// call on `o`.
fn privateNames(it: *Interp, st: *State, o: *Object, out: *std.ArrayList([]const u8)) Error!void {
    const c = current(it, st) orelse return;
    const m = c.chain[c.at].m;
    const map = if (ofClass(m)) (if (isA(o, m.owner)) &m.owner.cls.?.methods else return) else if (m.owner == o) &o.rd().methods else return;
    for (map.keys(), map.values()) |k, pm| {
        if (!pm.private or pm.kind == .none) continue;
        for (out.items) |x| {
            if (eql(x, k)) break;
        } else try out.append(it.alloc(), k);
    }
}

pub fn objCmd(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
    const st = try state(it);
    const self = it.siteCommand(site, argv) orelse it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    const o: *Object = @ptrCast(@alignCast(self.ctx.?));
    // An object that ended, while its namespace goes away, has no method:
    // TclOOGetCallContext of Tcl gives no chain.
    if (o.dead and argv.len >= 2) {
        const m = try it.str(argv[1]);
        return it.failCode(try lookupCode(it, "METHOD", m), "impossible to invoke method \"{s}\": no defined method or unknown method", .{m});
    }
    if (argv.len < 2) return noMethod(it, st, o, argv);
    return invoke(it, st, o, argv, 2, true);
}

/// A call of an object or of `my` with no method name: it goes to a
/// scripted `unknown`.
fn noMethod(it: *Interp, st: *State, o: *Object, argv: []const Value) Error!Value {
    var chain: std.ArrayList(Link) = .empty;
    try chainOf(it, o, "unknown", &chain, false);
    // A filter does not see a call with no method.
    var links: []const Link = chain.items;
    while (links.len > 0 and links[0].by != null) links = links[1..];
    if (links.len == 0 or links[0].m.kind == .native) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} method ?arg ...?\"", .{try it.str(argv[0])});
    var call: Call = .{ .obj = o, .chain = links, .at = 0, .argv = argv, .skip = 1, .name = "unknown" };
    return run(it, st, &call);
}

pub fn myCmd(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
    const st = try state(it);
    const self = it.siteCommand(site, argv) orelse it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    const o: *Object = @ptrCast(@alignCast(self.ctx.?));
    if (argv.len < 2) return noMethod(it, st, o, argv);
    return invoke(it, st, o, argv, 2, false);
}

/// `myclass` of an object (TIP 478, Tcl 9.1): a call on the class of
/// the object, as it is at the call, with the private methods in reach,
/// as MyClassNRObjCmd of tclOO.c does.
pub fn myClassCmd(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
    const st = try state(it);
    const self = it.siteCommand(site, argv) orelse it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    const o: *Object = @ptrCast(@alignCast(self.ctx.?));
    if (o.dead) return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    if (argv.len < 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} methodName ?arg ...?\"", .{try it.str(argv[0])});
    return invoke(it, st, o.class, argv, 2, false);
}

/// The record of the method that runs in the current frame.
fn current(it: *Interp, st: *State) ?*Call {
    _ = st;
    return callOf(it, it.frame);
}

/// The record of the method whose body, or whose script of `eval`, runs in
/// the frame `f`, or null.
fn callOf(it: *Interp, f: *const interp.Frame) ?*Call {
    const stack = calls(it);
    var i = stack.len;
    while (i > 0) {
        i -= 1;
        const c = stack[i];
        if (c.level == f.level and (if (c.eval_frame) f.parent == c.frame and f.ns != null else c.frame == f)) return c;
        if (c.level != 0 and c.level < f.level) return null;
    }
    return null;
}

/// The words of `info level` for the frame `f` of a method that `next` or
/// `nextto` runs, or of a destructor, or null for the words of the call.
pub fn levelWords(it: *Interp, f: *const interp.Frame) Error!?[]const Value {
    const c = callOf(it, f) orelse return null;
    const head = c.shown orelse return null;
    return try std.mem.concat(it.alloc(), Value, &.{ head, c.argv[c.skip..] });
}

fn cmdNext(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const st = try state(it);
    const c = current(it, st) orelse return it.failCode("TCL OO CONTEXT_REQUIRED", "next may only be called from inside a method", .{});
    return nextAt(it, st, c, c.at + 1, argv[0..1], argv[1..]);
}

/// True for a method that `next` can reach after the end of the object. The
/// native methods that need the object, such as `variable` and `create`, are
/// not: Tcl uses freed memory there.
fn runsDead(m: *const Method) bool {
    if (m.kind == .proc) return false;
    const f = m.native orelse return true;
    return f == &mDestroy or f == &mEval or f == &mUnknown;
}

fn nextAt(it: *Interp, st: *State, c: *Call, first: usize, head: []const Value, args: []const Value) Error!Value {
    // For an object that ended, `next` passes the methods with a body, as in
    // Tcl (bug 135804138e). A forward still runs.
    var at = first;
    if (c.obj.dead) while (at < c.chain.len and !runsDead(c.chain[at].m)) : (at += 1) {};
    if (at >= c.chain.len) return it.failCode("TCL OO NOTHING_NEXT", "no next {s} implementation", .{kindWord(c)});
    const a = it.alloc();
    const words = try a.alloc(Value, c.skip + args.len);
    @memcpy(words[0..c.skip], c.argv[0..c.skip]);
    @memcpy(words[c.skip..], args);
    var call: Call = .{ .obj = c.obj, .chain = c.chain, .at = at, .argv = words, .skip = c.skip, .name = c.name, .kind = c.kind, .shown = head };
    // The next method runs at the level of this method, so `uplevel 1`
    // and `upvar 1` reach the caller of the first method.
    const frame = it.frame;
    const space = it.ns;
    if (frame.parent) |p| {
        it.frame = p;
        it.setNs(p.space);
    }
    defer {
        it.frame = frame;
        it.setNs(space);
    }
    return run(it, st, &call);
}

fn cmdNextto(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const st = try state(it);
    const c = current(it, st) orelse return it.failCode("TCL OO CONTEXT_REQUIRED", "nextto may only be called from inside a method", .{});
    if (argv.len < 2) return it.wrongArgs("nextto class ?arg...?");
    const cls = try needClass(it, argv[1]);
    var i = c.at + 1;
    while (i < c.chain.len) : (i += 1) {
        if (c.chain[i].m.owner == cls and c.chain[i].by == null) return nextAt(it, st, c, i, argv[0..2], argv[2..]);
    }
    i = 0;
    while (i <= c.at and i < c.chain.len) : (i += 1) {
        if (c.chain[i].m.owner == cls and c.chain[i].by == null) return it.failCode("TCL OO CLASS_NOT_REACHABLE", "{s} implementation by \"{s}\" not reachable from here", .{ kindWord(c), try it.str(argv[1]) });
    }
    return it.failCode("TCL OO CLASS_NOT_THERE", "{s} has no non-filter implementation by \"{s}\"", .{ kindWord(c), try it.str(argv[1]) });
}

fn cmdSelf(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const st = try state(it);
    const c = current(it, st) orelse return it.failCode("TCL OO CONTEXT_REQUIRED", "self may only be called from inside a method", .{});
    const a = it.alloc();
    if (argv.len > 2) return it.wrongArgs("self subcommand");
    const sub = if (argv.len == 2) try it.str(argv[1]) else "object";
    const subs = [_][]const u8{ "call", "caller", "class", "filter", "method", "namespace", "next", "object", "target" };
    var word: ?[]const u8 = null;
    for (subs) |s| {
        if (eql(s, sub)) word = s;
    }
    if (word == null) {
        for (subs) |s| {
            if (sub.len > 0 and std.mem.startsWith(u8, s, sub)) {
                if (word != null) return it.failCode("TCL LOOKUP INDEX subcommand", "ambiguous subcommand \"{s}\": must be call, caller, class, filter, method, namespace, next, object, or target", .{sub});
                word = s;
            }
        }
    }
    const w = word orelse return it.failCode("TCL LOOKUP INDEX subcommand", "bad subcommand \"{s}\": must be call, caller, class, filter, method, namespace, next, object, or target", .{sub});
    const m = c.chain[c.at].m;
    if (eql(w, "object")) return fullV(it, c.obj);
    if (eql(w, "namespace")) return .{ .str = try std.fmt.allocPrint(a, "::{s}", .{c.obj.ns}) };
    if (eql(w, "method")) return .{ .str = if (c.kind == .ctor) "<constructor>" else if (c.kind == .dtor) "<destructor>" else m.name };
    if (eql(w, "class")) {
        // In Tcl 9.1, a method keeps no class that ended.
        // Its constructor and its destructor give an empty name.
        if (!ofClass(m) or (m.owner.gone and it.tcl9() and c.kind == .method)) return it.failCode("TCL OO UNMATCHED_CONTEXT", "method not defined by a class", .{});
        return fullV(it, m.owner);
    }
    if (eql(w, "next")) {
        if (c.at + 1 >= c.chain.len) return Value.empty;
        const n = c.chain[c.at + 1].m;
        return value.newList(a, &.{ try fullV(it, n.owner), .{ .str = if (c.kind == .ctor) "<constructor>" else if (c.kind == .dtor) "<destructor>" else n.name } });
    }
    if (eql(w, "filter")) {
        if (c.chain[c.at].by == null) return it.failCode("TCL OO UNMATCHED_CONTEXT", "not inside a filtering context", .{});
        const by = c.chain[c.at].by.?;
        return value.newList(a, &.{ try fullV(it, by), .{ .str = if (by == c.obj) "object" else "class" }, .{ .str = m.name } });
    }
    if (eql(w, "target")) {
        if (c.chain[c.at].by == null) return it.failCode("TCL OO UNMATCHED_CONTEXT", "not inside a filtering context", .{});
        var i = c.at;
        while (i < c.chain.len and c.chain[i].by != null) i += 1;
        if (i >= c.chain.len) return Value.empty;
        return value.newList(a, &.{ try fullV(it, c.chain[i].m.owner), .{ .str = c.chain[i].m.name } });
    }
    if (eql(w, "caller")) {
        // Only the method of the frame of the caller counts, as in Tcl: a
        // proc, a lambda, or `namespace eval` between is no method.
        const from = (if (it.frame.parent) |p| callOf(it, p) else null) orelse return it.failCode("TCL OO CONTEXT_REQUIRED", "caller is not an object", .{});
        const fm = from.chain[from.at].m;
        return value.newList(a, &.{ try fullV(it, fm.owner), try fullV(it, from.obj), .{ .str = if (from.kind == .ctor) "<constructor>" else if (from.kind == .dtor) "<destructor>" else fm.name } });
    }
    // call
    return value.newList(a, &.{ try callList(it, c.obj, c.chain, c.name, eql(c.name, "unknown") and c.skip < 2), .{ .int = @intCast(c.at) } });
}

fn callList(it: *Interp, o: *Object, chain: []const Link, name: []const u8, unknown: bool) Error!Value {
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    for (chain) |l| {
        const m = l.m;
        const of_class = ofClass(m) and !(m.owner.gone and it.tcl9());
        const kind: []const u8 = if (l.by != null) "filter" else if (unknown) "unknown" else if (m.private) "private" else "method";
        _ = name;
        const where: Value = if (of_class) try fullV(it, m.owner) else .{ .str = if (ofClass(m) and (eql(m.name, "<constructor>") or eql(m.name, "<destructor>"))) "" else "object" };
        const impl_v: Value = .{ .str = try implName(it, m) };
        _ = o;
        try out.append(a, try value.newList(a, &.{ .{ .str = kind }, .{ .str = m.name }, where, impl_v }));
    }
    return value.wrapList(a, out.items);
}

/// `::oo::Link name ...`: links the declared variables of a method to
/// the variables of the object.
fn cmdLink(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    // The object of the method that runs, when the namespace is its
    // namespace. Its cells are then the targets of the links.
    const owner = linkOwner(it);
    for (argv[1..]) |v| try linkDeclared(it, owner, it.ns, try it.str(v), null);
    // The names of the method that wait for a lookup by name.
    if (it.oo != null) {
        const stack = calls(it);
        if (stack.len > 0) {
            const c = stack[stack.len - 1];
            const m = c.chain[c.at].m;
            if (m.lazy.len > 0 and c.level == it.frame.level and c.lazy_frame == null and m.kind == .proc) {
                if (owner != null) {
                    c.lazy_frame = it.frame;
                    c.lazy = m.lazy;
                    it.lazy_links += 1;
                } else for (m.lazy) |name| try linkDeclared(it, null, it.ns, name, null);
            }
        }
    }
    return Value.empty;
}

/// True when no name has ":" or "(": such a name links with no command.
fn plainNames(names: []const []const u8) bool {
    for (names) |v| if (std.mem.indexOfAny(u8, v, ":(") != null) return false;
    return true;
}

/// Links the declared variables of the method of a method frame `data`
/// (`FrameInfo`) in the new frame, before its body runs: the work of
/// `::oo::Link` for a method whose body has no such command.
pub fn bindMethod(it: *Interp, data: *const anyopaque) Error!void {
    const info: *const FrameInfo = @ptrCast(@alignCast(data));
    const m = info.m;
    @constCast(info.call).frame = it.frame;
    if (!m.bound) return;
    const owner = linkOwner(it);
    for (m.bind) |name| try linkDeclared(it, owner, it.ns, name, null);
    if (m.lazy.len == 0) return;
    const c = @constCast(info.call);
    if (c.level == it.frame.level and c.lazy_frame == null) {
        if (owner != null) {
            c.lazy_frame = it.frame;
            c.lazy = m.lazy;
            it.lazy_links += 1;
        } else for (m.lazy) |name| try linkDeclared(it, null, it.ns, name, null);
    }
}

/// The object of the method that runs when the current namespace is its
/// namespace, or null.
fn linkOwner(it: *Interp) ?*Object {
    if (it.oo == null) return null;
    const stack = calls(it);
    if (stack.len == 0) return null;
    const o = stack[stack.len - 1].obj;
    if (o.ns.ptr == it.ns.ptr and o.ns.len == it.ns.len) return o;
    return null;
}

/// Links `name` in the current frame to the variable `key` (or `name`)
/// of the namespace `space`. A cell of `owner` takes the fast link
/// (`Interp.linkFast`); an error of the link is no error of the call,
/// as in `::oo::Link`.
fn linkDeclared(it: *Interp, owner: ?*Object, space: []const u8, name: []const u8, key: ?[]const u8) Error!void {
    const cell, const pinned = try linkCell(it, owner, space, key orelse name);
    // A link reads no value, so a list or a dict that the cell owns stays
    // owned: an `lset` in the next call of a method writes in place.
    const target = cell.target();
    if (pinned and target == cell and it.linkFast(name, cell)) return;
    it.linkVar(name, target) catch |e| {
        if (e == error.OutOfMemory) return e;
    };
}

/// Links the declared variables of the method of the frame `f` that
/// wait for a lookup by name (`Method.lazy`). Each lookup by name in a
/// frame, each list of its variables, and each link into it calls this
/// first when a frame waits (`Interp.lazy_links`), so a script sees each
/// declared variable as a link from the start of the method: a name
/// that the text of the body does not have can reach the frame in no
/// other way.
pub fn flushLazy(it: *Interp, f: *interp.Frame) Error!void {
    const stack = calls(it);
    var i = stack.len;
    while (i > 0) {
        i -= 1;
        const c = stack[i];
        if (c.lazy_frame != f) continue;
        c.lazy_frame = null;
        it.lazy_links -= 1;
        const saved = it.frame;
        it.frame = f;
        defer it.frame = saved;
        for (c.lazy) |name| {
            const cell, _ = try linkCell(it, c.obj, c.obj.ns, name);
            it.linkVar(name, cell.target()) catch |e| {
                if (e == error.OutOfMemory) return e;
            };
        }
        return;
    }
}

/// True when declared variables of the frame `f` wait for a lookup by
/// name (`flushLazy`).
pub fn lazyPending(it: *Interp, f: *const interp.Frame) bool {
    for (calls(it)) |c| if (c.lazy_frame == f) return true;
    return false;
}

/// True when `name` is a declared variable that waits in the frame `f`.
pub fn lazyHas(it: *Interp, f: *const interp.Frame, name: []const u8) bool {
    // An element name waits with its array.
    const base = name[0 .. std.mem.indexOfScalar(u8, name, '(') orelse name.len];
    for (calls(it)) |c| if (c.lazy_frame == f) {
        for (c.lazy) |x| if (eql(x, base)) return true;
        return false;
    };
    return false;
}

/// `::oo::LinkPrivate ID name ...`: links the private variables of a
/// method to the variables `ID : name` of the object (TIP 500).
fn cmdLinkPrivate(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const owner = linkOwner(it);
    if (argv.len < 2) return Value.empty;
    const id = try it.str(argv[1]);
    for (argv[2..]) |v| {
        const name = try it.str(v);
        try linkDeclared(it, owner, it.ns, name, try std.fmt.allocPrint(it.alloc(), "{s} : {s}", .{ id, name }));
    }
    return Value.empty;
}

/// The cell of the global entry of `name` in the namespace `space`, and
/// true when it is a cell of `owner`, an object with that namespace
/// (`Object.cells`). The first link of a name pins the cell
/// (`Interp.pinCell`): an unset keeps the entry while the object lives,
/// so the cell of a name stays the same.
fn linkCell(it: *Interp, owner: ?*Object, space: []const u8, name: []const u8) Error!struct { *interp.Var, bool } {
    if (owner) |o| {
        // The name is a string of the body or of the variable list,
        // which does not change, so a hit compares the address first.
        for (o.cells) |l| if (sameName(l.name, name)) return .{ l.cell, true };
    }
    const a = it.alloc();
    const cell = try it.globalEntry(try std.mem.concat(a, u8, &.{ space, "::", name }));
    if (owner) |o| if (!o.dead and o.cells.len < max_cells) {
        // The list grows by one: most objects have few variables.
        const cells = try a.alloc(LinkCell, o.cells.len + 1);
        @memcpy(cells[0..o.cells.len], o.cells);
        cells[o.cells.len] = .{ .name = name, .cell = cell };
        o.cells = cells;
        try it.pinCell(cell);
        return .{ cell, true };
    };
    return .{ cell, false };
}

/// Takes the pins of the cells of `o` out of the count of links, at the
/// end of the object: its namespace can then drop its entries.
fn unpinCells(it: *Interp, o: *Object) void {
    for (o.cells) |l| it.unpinCell(l.cell);
    o.cells = &.{};
}

// ---- The methods of oo::object and oo::class ----

/// The error of a wrong count of arguments of a native method: the words
/// before its arguments, or `next`, and the text `rest`.
fn wrongCall(it: *Interp, call: *const Call, rest: []const u8) Error {
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "wrong # args: should be \"");
    for (call.shown orelse call.argv[0..call.skip], 0..) |w, i| try ns_mod.addWord(a, &out, try it.str(w), i == 0);
    try out.print(a, "{s}\"", .{rest});
    return it.failCode("TCL WRONGARGS", "{s}", .{out.items});
}

fn mDestroy(it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value {
    if (args.len != 0) return wrongCall(it, call, "");
    return destroyMode(it, st, call.obj, true, true, .last);
}

fn mEval(it: *Interp, _: *State, call: *Call, args: []const Value) Error!Value {
    if (args.len == 0) return wrongCall(it, call, " arg ?arg ...?");
    const a = it.alloc();
    const words = try a.alloc(Value, args.len + 3);
    words[0] = .{ .str = "namespace" };
    words[1] = .{ .str = "eval" };
    // The script of an object that ended runs in the global namespace, as in
    // Tcl: `namespace eval` would make the namespace of the object again.
    words[2] = .{ .str = if (call.obj.dead) "::" else try std.mem.concat(a, u8, &.{ "::", call.obj.ns }) };
    @memcpy(words[3..], args);
    // The script runs in a frame of the method, as in Tcl: `self` works
    // there.
    call.level = it.frame.level + 1;
    call.frame = it.frame;
    call.eval_frame = !call.obj.dead;
    defer call.eval_frame = false;
    // Tcl runs the script with no command between: the command
    // `namespace eval` here is no level.
    it.lev_base += 1;
    defer it.lev_base -= 1;
    return it.callWords(words) catch |e| {
        // `my eval` keeps its word; a call by the object names it in full,
        // as in Tcl.
        if (e == error.TclError and it.err.active) {
            const w = try it.str(call.argv[0]);
            retitle(it, "in \"{s} eval\" script", .{if (eql(tail(w), "my")) w else try full(it, call.obj)});
        }
        return e;
    };
}

/// The error code of a search that found nothing: the kind and the word
/// as an element of a list.
fn lookupCode(it: *Interp, comptime kind: []const u8, word: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(it.alloc(), "TCL LOOKUP " ++ kind ++ " ");
    try value.appendElement(it.alloc(), &out, word, false);
    return out.items;
}

fn mUnknown(it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value {
    const a = it.alloc();
    const o = call.obj;
    if (args.len == 0) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} method ?arg ...?\"", .{try it.str((call.shown orelse call.argv)[0])});
    const name = try it.str(args[0]);
    const public = !eql(tail(try it.str(call.argv[0])), "my");
    var names = try methodNames(it, o, true, !public);
    if (st.has_private) {
        var more: std.ArrayList([]const u8) = .empty;
        try more.appendSlice(a, names);
        try privateNames(it, st, o, &more);
        std.mem.sort([]const u8, more.items, {}, lessStr);
        names = more.items;
    }
    const code = try lookupCode(it, "METHOD", name);
    if (names.len == 0) return it.failCode(code, "object \"{s}\" has no visible methods", .{try full(it, o)});
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "unknown method \"{s}\": must be ", .{name});
    for (names, 0..) |n, i| {
        if (i > 0 and i < names.len - 1) try out.appendSlice(a, ", ");
        if (i > 0 and i == names.len - 1) try out.appendSlice(a, " or ");
        try out.appendSlice(a, n);
    }
    it.result = .{ .str = out.items };
    it.err.code = .{ .str = code };
    return error.TclError;
}

fn tail(name: []const u8) []const u8 {
    return ns_mod.tail(name);
}

fn mVariable(it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value {
    const a = it.alloc();
    for (args) |v| {
        const name = try it.str(v);
        if (std.mem.indexOf(u8, name, "::") != null) return it.failCode("TCL LOOKUP UNKNOWN_VAR", "variable name \"{s}\" illegal: must not contain namespace separator", .{name});
        // The local name is an element: the error of TclPtrMakeUpvar.
        if (name.len > 0 and name[name.len - 1] == ')' and std.mem.indexOfScalar(u8, name, '(') != null) return it.failCode("TCL UPVAR LOCAL_ELEMENT", "can't define \"{s}\": name refers to an element in an array", .{name});
        const target = try it.globalVar(try std.fmt.allocPrint(a, "{s}::{s}", .{ call.obj.ns, try myVarName(it, st, call.obj, name) }));
        try it.linkVar(name, target);
    }
    return Value.empty;
}

fn mVarname(it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value {
    if (args.len != 1) return wrongCall(it, call, " varName");
    const name = try std.fmt.allocPrint(it.alloc(), "{s}::{s}", .{ call.obj.ns, try myVarName(it, st, call.obj, try it.str(args[0])) });
    // The variable exists from here on, with no value, as in Tcl:
    // `namespace which -variable` finds it.
    const cell = try it.globalVar(name);
    if (cell.v == .undef and std.mem.indexOfScalar(u8, name, '(') == null) try it.declared.put(it.alloc(), name, {});
    // In Tcl 9 a link of `namespace upvar` or `upvar` gives the name of
    // its target (oo-19.5, bug 2da1cb0c80); Tcl 8.6 gives the name in the
    // object (oo-19.5.1).
    if (it.tcl9()) if (it.global.find(it.alloc(), name)) |i| if (linkName(it, it.global.vars.items[i].cell)) |target| return .{ .str = target };
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}", .{name}) };
}

/// The full name of the variable at the end of the link CELL, or null
/// when CELL is no link or its target is not a variable of a namespace.
fn linkName(it: *Interp, cell: *interp.Var) ?[]const u8 {
    var c = cell;
    var hops: usize = 0;
    while (c.v == .link and hops < 1000) : (hops += 1) c = c.v.link;
    if (c == cell and c.v != .elem) return null;
    if (c.v == .elem) {
        const e = c.v.elem;
        const arr = globalName(it, e.array) orelse e.name;
        return std.fmt.allocPrint(it.alloc(), "{s}{s}({s})", .{ if (std.mem.startsWith(u8, arr, "::")) "" else "::", arr, e.index }) catch null;
    }
    const n = globalName(it, c) orelse return null;
    return std.fmt.allocPrint(it.alloc(), "::{s}", .{n}) catch null;
}

/// The name of the global or namespace variable whose cell is C.
fn globalName(it: *Interp, c: *interp.Var) ?[]const u8 {
    for (it.global.vars.items) |e| if (e.cell == c) return e.name;
    return null;
}

/// `<cloned> source`: copies the variables and the procs of the
/// source object into the new object.
fn mCloned(it: *Interp, _: *State, call: *Call, args: []const Value) Error!Value {
    if (args.len != 1) return wrongCall(it, call, " originObject");
    const src = try need(it, args[0]);
    const script = try std.fmt.allocPrint(it.alloc(),
        \\foreach v {s} {{
        \\    set t ::{s}::$v
        \\    set v ::{s}::$v
        \\    if {{[array exists $v]}} {{ array set $t [array get $v] }} elseif {{[info exists $v]}} {{ set $t [set $v] }}
        \\}}
        \\foreach p [info procs ::{s}::*] {{
        \\    set a {{}}
        \\    foreach x [info args $p] {{ if {{[info default $p $x d]}} {{ lappend a [list $x $d] }} else {{ lappend a [list $x] }} }}
        \\    proc ::{s}::[namespace tail $p] $a [info body $p]
        \\}}
    , .{ try it.str(try value.newList(it.alloc(), &.{try value.newList(it.alloc(), try nsVars(it, src.ns))})), call.obj.ns, src.ns, src.ns, call.obj.ns });
    _ = try it.eval(script);
    return Value.empty;
}

/// The names of the variables of a namespace that have a value.
fn nsVars(it: *Interp, space: []const u8) Error![]const Value {
    const a = it.alloc();
    const prefix = try std.fmt.allocPrint(a, "{s}::", .{space});
    var out: std.ArrayList(Value) = .empty;
    try cmds.chargeEntries(it, it.global.vars.items.len);
    for (it.global.vars.items) |e| {
        if (!std.mem.startsWith(u8, e.name, prefix)) continue;
        const t = e.name[prefix.len..];
        if (std.mem.indexOf(u8, t, "::") != null) continue;
        if (e.cell.target().v == .undef) continue;
        try out.append(a, .{ .str = t });
    }
    return out.items;
}

/// The word for the kind of the call in an error.
fn kindWord(c: *const Call) []const u8 {
    return switch (c.kind) {
        .ctor => "constructor",
        .dtor => "destructor",
        .method => "method",
    };
}

/// The end of a constructor or of `<cloned>` with a code other than ok,
/// before the object ends: Tcl makes each such code an error with the
/// result of the script. A `return -level 2` thus ends at the call that
/// makes the object.
fn failedStart(it: *Interp, st: *State, o: *Object, e: Error) Error {
    if (e == error.OutOfMemory) return e;
    if (e != error.TclError) {
        it.ret_code = .ok;
        it.ret_level = 1;
        it.ret_opts = &.{};
        it.err.code = .{ .str = "NONE" };
        it.err.active = false;
        it.err.info = .empty;
        // An object that ended in its constructor gives its own error.
        if (o.dead) return it.failCode("TCL OO STILLBORN", "object deleted in constructor", .{});
    }
    const res = it.result;
    const code = it.err.code;
    const info = it.err.info;
    const in_error = it.err.active;
    destroy(it, st, o, true, .last) catch {};
    it.result = res;
    it.err.code = code;
    it.err.info = info;
    it.err.active = in_error;
    return error.TclError;
}

fn construct(it: *Interp, st: *State, class: *Object, name: ?[]const u8, space: ?[]const u8, argv: []const Value, skip: usize) Error!Value {
    const a = it.alloc();
    if (class.cls == null) return it.fail("\"{s}\" is not a class", .{try full(it, class)});
    const o = try newObject(it, st, class, name, space);
    var chain: std.ArrayList(Link) = .empty;
    try special(a, o, &chain, .ctor);
    if (chain.items.len > 0) {
        var call: Call = .{ .obj = o, .chain = chain.items, .at = 0, .argv = argv, .skip = skip, .name = "<constructor>", .kind = .ctor };
        // The constructor is one more level, as in Tcl.
        it.lev += 1;
        defer it.lev -= 1;
        _ = run(it, st, &call) catch |e| return failedStart(it, st, o, e);
    }
    if (o.dead) return it.failCode("TCL OO STILLBORN", "object deleted in constructor", .{});
    return fullV(it, o);
}

fn mNew(it: *Interp, st: *State, call: *Call, _: []const Value) Error!Value {
    return construct(it, st, call.obj, null, null, call.argv, call.skip);
}

fn mCreate(it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value {
    if (args.len < 1) return wrongCall(it, call, " objectName ?arg ...?");
    const name = try it.str(args[0]);
    if (name.len == 0) return it.failCode("TCL OO EMPTY_NAME", "object name must not be empty", .{});
    return construct(it, st, call.obj, name, null, call.argv, call.skip + 1);
}

fn mCreateNs(it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value {
    if (args.len < 2) return wrongCall(it, call, " objectName namespaceName ?arg ...?");
    const name = try it.str(args[0]);
    const space = try it.str(args[1]);
    if (name.len == 0) return it.failCode("TCL OO EMPTY_NAME", "object name must not be empty", .{});
    if (space.len == 0) return it.failCode("TCL OO EMPTY_NAME", "namespace name must not be empty", .{});
    return construct(it, st, call.obj, name, space, call.argv, call.skip + 2);
}

/// The constructor of `oo::class`: runs a definition script.
fn mClassCtor(it: *Interp, st: *State, call: *Call, args: []const Value) Error!Value {
    if (args.len > 1) {
        return wrongCall(it, call, " ?definitionScript?");
    }
    // TclOO_Class_Constructor calls `::oo::define` with the class.
    if (args.len == 1) _ = try defineScript(it, st, call.obj, false, &.{ .{ .str = "::oo::define" }, try fullV(it, call.obj), args[0] }, .{ .argv = call.argv, .i = call.skip, .cmd = null });
    return Value.empty;
}

// ---- Definitions ----

/// Changes the last `(in namespace eval ...` line of the error trace.
fn retitle(it: *Interp, comptime fmt: []const u8, args: anytype) void {
    const text = it.err.info.items;
    const mark = "\n    (in namespace eval \"";
    const at = std.mem.lastIndexOf(u8, text, mark) orelse return;
    const rest = text[at..];
    const q = std.mem.indexOf(u8, rest, " script line ") orelse return;
    if (std.mem.indexOfScalar(u8, rest[1..], '\n') != null) return;
    const line = rest[q + 13 ..];
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(it.alloc(), text[0..at]) catch return;
    out.appendSlice(it.alloc(), "\n    (") catch return;
    out.print(it.alloc(), fmt, args) catch return;
    out.print(it.alloc(), " line {s}", .{line}) catch return;
    it.err.info = out;
}

/// The full name of an object for a line of a trace: at most 30
/// characters and `...`, as ELLIPSIFY of Tcl (OBJNAME_LENGTH_IN_ERRORINFO_LIMIT).
/// `start` is its name at the start of the script, for an object that ended.
fn shortName(it: *Interp, o: *const Object, start: []const u8) Error![]const u8 {
    const name = if (o.gone) try std.mem.concat(it.alloc(), u8, &.{ "::", start }) else try full(it, o);
    if (name.len <= 30) return name;
    return std.fmt.allocPrint(it.alloc(), "{s}...", .{name[0..30]});
}

/// The definition namespace of TIP 524 that a class or one of its
/// mixins or superclasses sets, in the order of a method chain.
fn defNsOf(c: *Object, inst: bool, depth: u32) ?[]const u8 {
    const cls = c.cls orelse return null;
    if (depth > 64) return null;
    for (cls.mixins.items) |m| if (defNsOf(m, inst, depth + 1)) |n| return n;
    if (if (inst) cls.def_inst else cls.def_class) |n| return n;
    for (cls.supers.items) |x| if (defNsOf(x, inst, depth + 1)) |n| return n;
    return null;
}

/// The namespace where `oo::define` (`on_object` false) or
/// `oo::objdefine` runs the definitions of `o`: the definition
/// namespace of the class of `o` in Tcl 9.1 (TIP 524). A namespace that
/// is gone, and `oo::objdefine` of a class, give the default, as in
/// tclsh 9.1.
fn defineSpace(it: *Interp, o: *Object, on_object: bool) []const u8 {
    const default: []const u8 = if (on_object) "::oo::objdefine" else "::oo::define";
    if (!it.tcl9() or (on_object and o.cls != null)) return default;
    const found = for (o.rd().mixins.items) |m| {
        if (defNsOf(m, on_object, 0)) |n| break n;
    } else defNsOf(o.class, on_object, 0) orelse return default;
    if (!it.spaces.names.contains(found)) return default;
    return std.fmt.allocPrint(it.alloc(), "::{s}", .{found}) catch default;
}

/// `definitionnamespace ?kind? namespace` of `oo::define` (TIP 524).
/// An empty name removes the namespace of the kind.
fn defineNamespace(it: *Interp, st: *State, argv: []const Value) Error!Value {
    const o = st.defs.items[st.defs.items.len - 1].obj;
    if (argv.len < 2 or argv.len > 3) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} ?kind? namespace\"", .{try it.str(argv[0])});
    const inst = if (argv.len == 3) try defKind(it, argv[1]) else false;
    if (o == st.object_class or o == st.class_class) return it.failCode("TCL OO MONKEY_BUSINESS", "may not modify the definition namespace of the root classes", .{});
    const text = try it.str(argv[argv.len - 1]);
    // A relative name is in the namespace of the caller of the definition,
    // as in tclsh 9.1, and not in the namespace of the definition commands.
    const saved = it.ns;
    it.ns = st.defs.items[st.defs.items.len - 1].from;
    defer it.ns = saved;
    const space: ?[]const u8 = if (text.len == 0) null else try ns_mod.existing(it, text);
    const cls = o.cls.?;
    if (inst) cls.def_inst = space else cls.def_class = space;
    return Value.empty;
}

/// The kind of a definition namespace: a prefix of -class or -instance.
fn defKind(it: *Interp, v: Value) Error!bool {
    const w = try it.str(v);
    if (w.len > 0 and std.mem.startsWith(u8, "-class", w)) return false;
    if (w.len > 0 and std.mem.startsWith(u8, "-instance", w)) return true;
    return it.failWord("TCL LOOKUP INDEX kind", w, "bad kind \"{s}\": must be -class or -instance", .{w});
}

/// The words of a command whose word `i` is a definition script, for
/// the place of the script in its file (`Interp.scriptOf`).
const ScriptSite = struct { argv: []const Value, i: usize, cmd: ?*Cmd };

fn defineScript(it: *Interp, st: *State, o: *Object, on_object: bool, words: []const Value, site: ScriptSite) Error!Value {
    const a = it.alloc();
    const from = if (std.mem.startsWith(u8, it.ns, "oo::define") or std.mem.startsWith(u8, it.ns, "oo::objdefine") or std.mem.startsWith(u8, it.ns, "oo::Obj")) ns_mod.qualifiers(o.name) else it.ns;
    try st.defs.append(a, .{ .obj = o, .on_object = on_object, .from = from, .level = it.frame.level + 1 });
    defer _ = st.defs.pop();
    const space = defineSpace(it, o, on_object);
    // A script with a place in a file runs with that place, so a method
    // of it has the file and the line of its body (oo-22.7 of Tcl 9.1).
    const start = o.name;
    // `info level -1` of a definition command gives `words`: the call of
    // `oo::define`, whose word 1 is the class (ztcl#2633).
    return ns_mod.evalIn(it, try ns_mod.resolve(it, space), try it.scriptOf(site.argv, site.i, site.cmd), try a.dupe(Value, words)) catch |e| {
        if (e == error.TclError and it.err.active) retitle(it, "in definition script for {s} \"{s}\"", .{ if (on_object) "object" else "class", try shortName(it, o, start) });
        return e;
    };
}

fn cmdDefine(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    const st = try state(it);
    const on_object = eql(tail(try it.str(argv[0])), "objdefine");
    if (argv.len < 3) {
        if (on_object) return it.wrongArgs("oo::objdefine objectName arg ?arg ...?");
        return it.wrongArgs("oo::define className arg ?arg ...?");
    }
    const o = try need(it, argv[1]);
    if (!on_object and o.cls == null) return it.failCode(try lookupCode(it, "CLASS", try it.str(argv[1])), "{s} does not refer to a class", .{try it.str(argv[1])});
    if (argv.len == 3) {
        return defineScript(it, st, o, on_object, argv, .{ .argv = argv, .i = 2, .cmd = cmd });
    }
    try st.defs.append(it.alloc(), .{ .obj = o, .on_object = on_object, .from = it.ns });
    defer _ = st.defs.pop();
    // A word that is no definition command runs as a command of the
    // definition namespace.
    // A definition namespace of TIP 524 has its own commands.
    const space = defineSpace(it, o, on_object);
    const custom = !eql(space, if (on_object) "::oo::objdefine" else "::oo::define");
    const known = !custom and try knownWord(it, on_object, argv[2]);
    // The usage text of `definitionnamespace` starts with the words of
    // this call, as for a word of the table.
    if (!custom and !on_object and it.tcl9() and eql(try it.str(argv[2]), "definitionnamespace")) {
        const words = try it.alloc().dupe(Value, argv[2..]);
        words[0] = .{ .str = try std.fmt.allocPrint(it.alloc(), "{s} {s} {s}", .{ try it.str(argv[0]), try it.str(argv[1]), try it.str(argv[2]) }) };
        return defineNamespace(it, st, words);
    }
    if (!known) {
        const a = it.alloc();
        const cmd_words = try a.dupe(Value, argv[2..]);
        // In a definition namespace of TIP 524, a unique prefix of a
        // command of the namespace names it, as FindCommand of
        // tclOODefineCmds.c finds it.
        if (custom) cmd_words[0] = .{ .str = try prefixIn(it, space, try it.str(argv[2])) };
        return runWords(it, space, cmd_words, argv);
    }
    if (try slotCall(it, st, on_object, try it.str(argv[2]), argv[3..])) |v| return v;
    // The usage text of an error starts with the words of this call.
    const words = try it.alloc().dupe(Value, argv[2..]);
    words[0] = .{ .str = try std.fmt.allocPrint(it.alloc(), "{s} {s} {s}", .{ try it.str(argv[0]), try it.str(argv[1]), try it.str(argv[2]) }) };
    const saved = st.def_cmd;
    st.def_cmd = if (cmd) |c| (if (c.words.len == argv.len) c else null) else null;
    defer st.def_cmd = saved;
    return defineOne(it, st, try it.str(argv[2]), words);
}

/// True when WORD is a definition command of `oo::define`, or the start of
/// the name of one.
fn knownWord(it: *Interp, on_object: bool, word: Value) Error!bool {
    const w = try it.str(word);
    if (w.len == 0) return false;
    for (subsFor(it, on_object)) |n| if (std.mem.startsWith(u8, n, w)) return true;
    return false;
}

/// Runs a definition command that a program added to the namespace `space`.
/// `words` are the words that `info level -1` gives in it. As in Tcl, the
/// trace of an error starts at the call of `oo::define`: the command has no
/// script of its own.
fn runWords(it: *Interp, space: []const u8, cmd_words: []const Value, words: []const Value) Error!Value {
    const a = it.alloc();
    const script = try it.scriptOfValue(try value.newList(a, cmd_words), null);
    return ns_mod.evalIn(it, try ns_mod.resolve(it, space), script, try a.dupe(Value, words)) catch |e| {
        if (e == error.TclError) {
            it.err.active = false;
            it.err.info = .empty;
        }
        return e;
    };
}

/// The command of the namespace `space` that `word` names: the word
/// when it is a command there, or when no command or more than one
/// starts with it; else the one command that starts with it.
fn prefixIn(it: *Interp, space: []const u8, word: []const u8) Error![]const u8 {
    const a = it.alloc();
    if (word.len == 0 or std.mem.indexOfAny(u8, word, "*?[]\\:") != null) return word;
    const q = try std.fmt.allocPrint(a, "info commands {s}::{s}*", .{ space, word });
    const saved = it.result;
    defer it.result = saved;
    const got = it.eval(q) catch return word;
    const list = it.list(got) catch return word;
    var hit: ?[]const u8 = null;
    for (list) |v| {
        const t = tail(try it.str(v));
        if (eql(t, word)) return word;
        if (hit != null) return word;
        hit = t;
    }
    return hit orelse word;
}

fn defineCmd(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    const st = try state(it);
    const saved = st.def_cmd;
    st.def_cmd = if (cmd) |c| (if (c.words.len == argv.len) c else null) else null;
    defer st.def_cmd = saved;
    if (st.defs.items.len == 0) return it.failCode("TCL OO MONKEY_BUSINESS", "this command may only be called from within the context of an ::oo::define or ::oo::objdefine command", .{});
    const word = try it.str(argv[0]);
    const on_object = st.defs.items[st.defs.items.len - 1].on_object;
    if (std.mem.indexOf(u8, word, if (on_object) "oo::define::" else "oo::objdefine::") != null) return it.failCode("TCL OO MONKEY_BUSINESS", "attempt to misuse API", .{});
    // The object of the definition can end inside its script (TclOOGetDefineCmdContext).
    if (st.defs.items[st.defs.items.len - 1].obj.dead) return it.failCode("TCL OO MONKEY_BUSINESS", "this command cannot be called when the object has been deleted", .{});
    if (eql(tail(word), "classmethod") and it.tcl9()) return classMethod(it, st, argv);
    if (eql(tail(word), "definitionnamespace") and it.tcl9()) return defineNamespace(it, st, argv);
    if (eql(tail(word), "private") and it.tcl9()) return definePrivate(it, st, argv);
    return defineOne(it, st, tail(word), argv);
}

/// `private ?SCRIPT?` or `private WORD ?ARG ...?` (TIP 500): runs the
/// script, or the definition word, in a private context, where `method`,
/// `forward`, and `variable` make private definitions. With no words it
/// gives 1 in a private context, else 0.
fn definePrivate(it: *Interp, st: *State, argv: []const Value) Error!Value {
    const a = it.alloc();
    const def = st.defs.items[st.defs.items.len - 1];
    if (argv.len == 1) return .{ .int = @intFromBool(def.private) };
    var inner = def;
    inner.private = true;
    try st.defs.append(a, inner);
    defer _ = st.defs.pop();
    const space = defineSpace(it, def.obj, def.on_object);
    const body: Value = if (argv.len == 2) argv[1] else try value.newList(a, argv[1..]);
    const words = try a.dupe(Value, &.{ .{ .str = "namespace" }, .{ .str = "eval" }, .{ .str = space }, body });
    return it.callWords(words);
}

/// `classmethod name ?args body?` (TIP 478). The body becomes a method of
/// the delegate of the class, which every class object that inherits from
/// the class sees. The instances get a method of the same name that calls
/// the method of their class. TclOO of Tcl 9.1 mixes a delegate class
/// into the class objects; the chain here adds the delegates in place.
fn classMethod(it: *Interp, st: *State, argv: []const Value) Error!Value {
    const a = it.alloc();
    const def = st.defs.items[st.defs.items.len - 1];
    const o = def.obj;
    if (def.on_object or o.cls == null) return it.failCode("TCL OO MONKEY_BUSINESS", "attempt to misuse API", .{});
    if (argv.len != 2 and argv.len != 4) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} name ?args body?\"", .{try it.str(argv[0])});
    const name = try it.str(argv[1]);
    if (argv.len == 4) _ = try cmds.makeProc(it, argv[2], argv[3]);
    const cls = o.cls.?;
    if (cls.delegate == null) {
        cls.delegate = try newObject(it, st, st.class_class, null, null);
    }
    const d = cls.delegate.?;
    if (argv.len == 4) {
        const m = try a.create(Method);
        m.* = .{ .name = try a.dupe(u8, name), .kind = .proc, .params = argv[2], .body = argv[3], .owner = d };
        try d.cls.?.methods.put(a, m.name, m);
    }
    var quoted: std.ArrayList(u8) = .empty;
    try ns_mod.addWord(a, &quoted, name, true);
    const f = try a.create(Method);
    f.* = .{ .name = try a.dupe(u8, name), .kind = .proc, .params = .{ .str = "args" }, .body = .{ .str = try std.fmt.allocPrint(a, "tailcall [info object class [self]] {s} {{*}}$args", .{quoted.items}) }, .owner = o };
    try o.cls.?.methods.put(a, f.name, f);
    return Value.empty;
}

fn cmdUnknownDef(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const st = try state(it);
    if (argv.len < 2) return it.wrongArgs("oo::UnknownDefinition what ?arg ...?");
    const word = try it.str(argv[1]);
    if (st.defs.items.len == 0) return it.failWord("TCL LOOKUP COMMAND", word, "invalid command name \"{s}\"", .{word});
    if (try slotCall(it, st, st.defs.items[st.defs.items.len - 1].on_object, word, argv[2..])) |v| return v;
    return defineOne(it, st, word, argv[1..]);
}

/// A definition word that names a slot, also as a short form, runs as a
/// call of the slot object, as in Tcl: `oo::define C filter f` appends
/// to the list, as `filter f` in a script does. Null for another word.
fn slotCall(it: *Interp, st: *State, on_object: bool, word: []const u8, args: []const Value) Error!?Value {
    if (word.len == 0) return null;
    const table = subsFor(it, on_object);
    var hit: ?[]const u8 = null;
    for (table) |n| {
        if (eql(n, word)) {
            hit = n;
            break;
        }
        if (std.mem.startsWith(u8, n, word)) {
            if (hit != null) return null;
            hit = n;
        }
    }
    const name = hit orelse return null;
    if (!(eql(name, "filter") or eql(name, "mixin") or eql(name, "superclass") or eql(name, "variable"))) return null;
    const a = it.alloc();
    const words = try a.alloc(Value, args.len + 1);
    words[0] = .{ .str = try std.fmt.allocPrint(a, "::oo::{s}::{s}", .{ if (on_object) "objdefine" else "define", name }) };
    @memcpy(words[1..], args);
    // The slot runs in the context of the definition, as a word of a
    // script does.
    if (st.defs.items.len == 0 or st.defs.items[st.defs.items.len - 1].on_object != on_object) return null;
    return try it.callWords(words);
}

const define_subs = [_][]const u8{ "constructor", "deletemethod", "destructor", "export", "filter", "forward", "method", "mixin", "renamemethod", "self", "superclass", "unexport", "variable" };
const define_subs_91 = [_][]const u8{ "constructor", "deletemethod", "destructor", "export", "filter", "forward", "method", "mixin", "private", "renamemethod", "self", "superclass", "unexport", "variable" };
const objdefine_subs = [_][]const u8{ "class", "deletemethod", "export", "filter", "forward", "method", "mixin", "renamemethod", "unexport", "variable" };
const objdefine_subs_91 = [_][]const u8{ "class", "deletemethod", "export", "filter", "forward", "method", "mixin", "private", "renamemethod", "self", "unexport", "variable" };

/// The subcommands of `oo::define` or `oo::objdefine` for the mode.
fn subsFor(it: *Interp, on_object: bool) []const []const u8 {
    if (!on_object) return if (it.tcl9()) &define_subs_91 else &define_subs;
    return if (it.tcl9()) &objdefine_subs_91 else &objdefine_subs;
}

/// `::oo::configuresupport::Held level script`: `uplevel` with the
/// running coroutine held, for the getters and the setters of
/// `configure`. They run in C in Tcl 9.1, so a `yield` in one is the
/// error "cannot yield: C stack busy" (ooProp-5.x of Tcl 9.1, ztcl#2383).
fn heldCmd(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    const coro = @import("coro.zig");
    coro.hold(it, 1);
    defer coro.hold(it, -1);
    return @import("cmds.zig").cmdUplevel(it, argv, cmd);
}

/// The slot operation of a word: -append, -clear, or -set.
fn slotOp(word: []const u8) ?u8 {
    if (eql(word, "-append")) return 'a';
    if (eql(word, "-clear")) return 'c';
    if (eql(word, "-set")) return 's';
    return null;
}

/// Puts a new definition of a method in the table. It replaces the old one
/// in its record, as in Tcl: a call that runs now has the record in its
/// chain, so its `next` reaches the new definition. The body that runs keeps
/// its own proc.
fn putMethod(a: std.mem.Allocator, methods: *Methods, m: *Method) Error!void {
    if (methods.get(m.name)) |old| {
        old.* = m.*;
        return;
    }
    try methods.put(a, m.name, m);
}

fn defineOne(it: *Interp, st: *State, sub_in: []const u8, argv: []const Value) Error!Value {
    // A definition can run scripts before and after its change.
    st.epoch += 1;
    defer st.epoch += 1;
    const a = it.alloc();
    const def = st.defs.items[st.defs.items.len - 1];
    const o = def.obj;
    const table = subsFor(it, def.on_object);
    var sub: ?[]const u8 = null;
    for (table) |s| {
        if (eql(s, sub_in)) sub = s;
    }
    if (sub == null) {
        var hits: usize = 0;
        for (table) |s| {
            if (sub_in.len > 0 and std.mem.startsWith(u8, s, sub_in)) {
                sub = s;
                hits += 1;
            }
        }
        if (hits != 1) return it.failWord("TCL LOOKUP COMMAND", sub_in, "invalid command name \"{s}\"", .{sub_in});
    }
    const s = sub.?;
    const args = argv[1..];
    if (!def.on_object and o.cls == null) return it.failCode("TCL OO MONKEY_BUSINESS", "attempt to misuse API", .{});
    const methods: *Methods = if (def.on_object) &(try o.wr(a)).methods else &o.cls.?.methods;
    if (eql(s, "private")) return definePrivate(it, st, argv);
    if (eql(s, "method")) {
        const flags = it.tcl9();
        if (args.len != 3 and !(flags and args.len == 4)) {
            if (flags) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} name ?option? args body\"", .{try it.str(argv[0])});
            return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} name args body\"", .{try it.str(argv[0])});
        }
        const name = try it.str(args[0]);
        // TIP 500: an option after the name sets the export state.
        var exported: ?bool = null;
        var private = def.private and args.len == 3;
        if (args.len == 4) {
            const f = try it.str(args[1]);
            const opts = [_][]const u8{ "-export", "-private", "-unexport" };
            var hit: ?usize = null;
            for (opts, 0..) |op, i| {
                if (f.len > 1 and std.mem.startsWith(u8, op, f)) hit = i;
            }
            const i = hit orelse return it.failCode("TCL LOOKUP INDEX export flag", "bad export flag \"{s}\": must be -export, -private, or -unexport", .{f});
            if (i == 1) private = true else exported = i == 0;
        }
        // The parameter list is checked now.
        _ = try cmds.makeProc(it, args[args.len - 2], args[args.len - 1]);
        const m = try a.create(Method);
        m.* = .{ .name = try a.dupe(u8, name), .kind = .proc, .params = args[args.len - 2], .body = args[args.len - 1], .owner = o, .exported = exported, .private = private };
        try keepBodyOrigin(it, st, m);
        if (private) {
            st.has_private = true;
            o.has_private = true;
        }
        try putMethod(a, methods, m);
        return Value.empty;
    }
    if (eql(s, "forward")) {
        if (args.len < 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} name cmdName ?arg ...?\"", .{try it.str(argv[0])});
        const name = try it.str(args[0]);
        const m = try a.create(Method);
        m.* = .{ .name = try a.dupe(u8, name), .kind = .forward, .forward = try a.dupe(Value, args[1..]), .owner = o, .private = def.private };
        if (def.private) {
            st.has_private = true;
            o.has_private = true;
        }
        try putMethod(a, methods, m);
        return Value.empty;
    }
    if (eql(s, "constructor") or eql(s, "destructor")) {
        const is_ctor = eql(s, "constructor");
        if (is_ctor and args.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} arguments body\"", .{try it.str(argv[0])});
        if (!is_ctor and args.len != 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} body\"", .{try it.str(argv[0])});
        const body = args[args.len - 1];
        const slot = if (is_ctor) &o.cls.?.ctor else &o.cls.?.dtor;
        if ((try it.str(body)).len == 0) {
            slot.* = null;
            return Value.empty;
        }
        const params: Value = if (is_ctor) args[0] else Value.empty;
        _ = try cmds.makeProc(it, params, body);
        const m = try a.create(Method);
        m.* = .{ .name = if (is_ctor) "<constructor>" else "<destructor>", .kind = .proc, .params = params, .body = body, .owner = o };
        try keepBodyOrigin(it, st, m);
        slot.* = m;
        return Value.empty;
    }
    if (eql(s, "export") or eql(s, "unexport")) {
        if (args.len < 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} name ?name ...?\"", .{try it.str(argv[0])});
        for (args) |v| {
            const name = try it.str(v);
            if (methods.get(name)) |m| {
                m.exported = eql(s, "export");
                m.private = false;
            } else {
                const m = try a.create(Method);
                m.* = .{ .name = try a.dupe(u8, name), .owner = o, .exported = eql(s, "export") };
                try methods.put(a, m.name, m);
            }
        }
        return Value.empty;
    }
    if (eql(s, "deletemethod")) {
        if (args.len < 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} name ?name ...?\"", .{try it.str(argv[0])});
        for (args) |v| {
            const name = try it.str(v);
            // The entry of an `export` with no method goes too, as in Tcl.
            if (!methods.contains(name)) return it.failCode(try lookupCode(it, "METHOD", name), "method {s} does not exist", .{name});
            _ = methods.orderedRemove(name);
        }
        return Value.empty;
    }
    if (eql(s, "renamemethod")) {
        if (args.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} oldName newName\"", .{try it.str(argv[0])});
        const from = try it.str(args[0]);
        const to = try it.str(args[1]);
        const m = methods.get(from) orelse return it.failCode(try lookupCode(it, "METHOD", from), "method {s} does not exist", .{from});
        if (eql(from, to)) return it.failCode("TCL OO RENAME_TO_SELF", "cannot rename method to itself", .{});
        if (methods.contains(to)) return it.failCode("TCL OO RENAME_OVER", "method called {s} already exists", .{to});
        _ = methods.orderedRemove(from);
        // The method keeps its export state under the new name.
        m.exported = isExported(m);
        m.name = try a.dupe(u8, to);
        try methods.put(a, m.name, m);
        return Value.empty;
    }
    if (eql(s, "variable") or eql(s, "filter")) {
        const is_var = eql(s, "variable");
        const list: *std.ArrayList([]const u8) = if (is_var and def.private)
            (if (def.on_object) &(try o.wr(a)).pvars else &o.cls.?.pvars)
        else if (is_var)
            (if (def.on_object) &(try o.wr(a)).vars else &o.cls.?.vars)
        else
            (if (def.on_object) &(try o.wr(a)).filters else &o.cls.?.filters);
        var rest = args;
        var op: u8 = 'a';
        if (!is_var) op = 's';
        if (rest.len > 0) if (slotOp(try it.str(rest[0]))) |x| {
            op = x;
            rest = rest[1..];
        };
        if (op == 'c' and rest.len != 0) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} -clear\"", .{try it.str(argv[0])});
        if (is_var) {
            for (rest) |v| {
                const name = try it.str(v);
                if (std.mem.indexOf(u8, name, "::") != null) return it.failCode("TCL OO BAD_DECLVAR", "invalid declared variable name \"{s}\": must not {s}", .{ name, "contain namespace separators" });
                if (Interp.splitName(name)[1] != null) return it.failCode("TCL OO BAD_DECLVAR", "invalid declared variable name \"{s}\": must not {s}", .{ name, "refer to an array element" });
            }
        }
        if (op != 'a') list.* = .empty;
        for (rest) |v| {
            const name = try it.str(v);
            // A filter that is two times in the list stays there, as in
            // Tcl, and runs one time.
            var dup = false;
            if (is_var) for (list.items) |x| {
                if (eql(x, name)) dup = true;
            };
            if (!dup) try list.append(a, try a.dupe(u8, name));
        }
        if (is_var) {
            if (def.on_object) o.var_stamp += 1 else o.cls.?.var_stamp += 1;
        }
        return Value.empty;
    }
    if (eql(s, "mixin") or eql(s, "superclass")) {
        const is_mixin = eql(s, "mixin");
        var rest = args;
        var op: u8 = 's';
        if (rest.len > 0) if (slotOp(try it.str(rest[0]))) |x| {
            op = x;
            rest = rest[1..];
        };
        var found: std.ArrayList(*Object) = .empty;
        for (rest) |v| {
            const c = try needClass(it, v);
            if (has(found.items, c)) {
                // Tcl 8.6 keeps each word.
                if (is_mixin and it.tcl9()) return it.failCode("TCL OO REPETITIOUS", "class should only be a direct mixin once", .{});
                if (!is_mixin) return it.failCode("TCL OO REPETITIOUS", "class should only be a direct superclass once", .{});
            }
            if (!is_mixin and inherits(c, o)) return it.failCode("TCL OO CIRCULARITY", "attempt to form circular dependency graph", .{});
            // A class that has `o` as an ancestor, through a superclass or a
            // mixin, is a mixin of `o` already in part: the pair is a cycle,
            // and the walk of `inherits` has no end on a cycle.
            if (is_mixin and !def.on_object and inherits(c, o)) return it.failCode("TCL OO SELF_MIXIN", "may not mix a class into itself", .{});
            try found.append(a, c);
        }
        if (is_mixin) {
            const list = if (def.on_object) &(try o.wr(a)).mixins else &o.cls.?.mixins;
            if (op != 'a') {
                for (list.items) |c| unlinkMixin(c, o, def.on_object);
                list.* = .empty;
            }
            for (found.items) |c| {
                try list.append(a, c);
                try linkMixin(a, st, c, o, def.on_object);
            }
            return Value.empty;
        }
        const cls = o.cls.?;
        if (o == st.object_class) return it.failCode("TCL OO MONKEY_BUSINESS", "may not modify the superclass of the root object", .{});
        // An empty list is oo::object, or oo::class for a metaclass, as
        // ClassSuperSet of Tcl.
        const root = if (inherits(o, st.class_class)) st.class_class else st.object_class;
        if (op == 'a') {
            for (cls.supers.items) |x| {
                if (has(found.items, x)) return it.failCode("TCL OO REPETITIOUS", "class should only be a direct superclass once", .{});
            }
        } else {
            for (cls.supers.items) |x| if (x.cls) |xc| drop(&xc.subs, o);
            cls.supers = .empty;
        }
        if (found.items.len == 0 and op != 'a') try found.append(a, root);
        for (found.items) |c| {
            try cls.supers.append(a, c);
            try c.cls.?.subs.append(a, o);
        }
        return Value.empty;
    }
    if (eql(s, "self") and args.len == 0 and it.tcl9()) if (def.level) |lv| if (lv != it.frame.level) {
        return it.failCode("TCL OO MONKEY_BUSINESS", "this command may only be called from within the context of an ::oo::define or ::oo::objdefine command", .{});
    };
    if (eql(s, "self") and def.on_object and it.tcl9()) {
        // TIP 470: `self` of oo::objdefine gives the name of the object.
        if (args.len != 0) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"self\"", .{});
        return fullV(it, o);
    }
    if (eql(s, "self")) {
        // `self` with words defines on the class as an object. `info level
        // -1` of a definition command gives the words of `self`, with the
        // full name when `oo::define` got them as its arguments, as in Tcl.
        if (args.len == 0) return fullV(it, o);
        try st.defs.append(a, .{ .obj = o, .on_object = true, .private = def.private });
        defer _ = st.defs.pop();
        const words = try a.dupe(Value, argv);
        if (std.mem.indexOfScalar(u8, try it.str(words[0]), ' ') != null) words[0] = .{ .str = "::oo::define::self" };
        if (args.len == 1) {
            const start = o.name;
            return ns_mod.evalIn(it, try ns_mod.resolve(it, "::oo::objdefine"), try it.scriptOf(args, 0, null), words) catch |e| {
                if (e == error.TclError and it.err.active) retitle(it, "in definition script for class object \"{s}\"", .{try shortName(it, o, start)});
                return e;
            };
        }
        if (!try knownWord(it, true, args[0])) return runWords(it, "::oo::objdefine", args, words);
        return defineOne(it, st, try it.str(args[0]), args);
    }
    // class
    if (args.len != 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} className\"", .{try it.str(argv[0])});
    var c = try needClass(it, args[0]);
    if (o == st.object_class) return it.failCode("TCL OO MONKEY_BUSINESS", "may not modify the class of the root object class", .{});
    if (o == st.class_class) return it.failCode("TCL OO MONKEY_BUSINESS", "may not modify the class of the class of classes", .{});
    if (c == o) return it.failCode("TCL OO MONKEY_BUSINESS", "may not change classes into an instance of themselves", .{});
    const class_like = inherits(c, st.class_class);
    if (o.cls != null and !class_like) {
        // The object stops being a class: its instances and its
        // subclasses end.
        const old = o.cls.?;
        try endUsers(it, st, o, true);
        // A destructor of a user can end the object. The new class can be
        // a user of the old one that ended.
        if (o.dead) return Value.empty;
        if (c.dead or c.cls == null) c = st.object_class;
        for (old.supers.items) |x| if (x.cls) |xc| drop(&xc.subs, o);
        for (old.mixins.items) |x| unlinkMixin(x, o, false);
        o.cls = null;
    } else if (o.cls == null and class_like) {
        o.cls = try a.create(Class);
        o.cls.?.* = .{};
        try o.cls.?.supers.append(a, st.object_class);
        try st.object_class.cls.?.subs.append(a, o);
    }
    const was = o.class;
    was.cls.?.instances.remove(o);
    o.class = c;
    try c.cls.?.instances.append(a, o);
    // An instance has no entry as a user of the mixin (`linkMixin`).
    if (was != c) for (o.rd().mixins.items) |m| if (m == c) unlinkMixin(c, o, true);
    // The old class can be a mixin too: `linkMixin` made no entry for it.
    if (was != c) for (o.rd().mixins.items) |m| if (m == was) try linkMixin(a, st, m, o, true);
    return Value.empty;
}

fn cmdCopy(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const st = try state(it);
    st.epoch += 1;
    defer st.epoch += 1;
    if (argv.len < 2 or argv.len > 4) return it.wrongArgs("oo::copy sourceName ?targetName? ?targetNamespace?");
    const a = it.alloc();
    const src = try need(it, argv[1]);
    if (src == st.object_class or src == st.class_class) return it.failCode("TCL OO BAD_COPY", "may not clone the class of {s}", .{if (src == st.class_class) "classes" else "objects"});
    var name: ?[]const u8 = null;
    if (argv.len >= 3 and (try it.str(argv[2])).len > 0) name = try it.str(argv[2]);
    var space: ?[]const u8 = null;
    if (argv.len == 4 and (try it.str(argv[3])).len > 0) {
        space = try it.str(argv[3]);
        if (it.spaces.names.contains(std.mem.trimStart(u8, try it.qualify(space.?), ":"))) return it.failCode("TCL OO NAMESPACE_EXISTS", "{s} refers to an existing namespace", .{space.?});
    }
    const o = try newObject(it, st, src.class, name, if (space) |sp| try it.qualify(sp) else null);
    o.no_dtor = src.in_dtor or src.no_dtor;
    for (src.rd().methods.keys(), src.rd().methods.values()) |k, m| {
        const c = try a.create(Method);
        c.* = m.*;
        c.owner = o;
        c.proc = null;
        if (c.private) o.has_private = true;
        try (try o.wr(a)).methods.put(a, k, c);
    }
    if (src.more) |sm| {
        const om = try o.wr(a);
        try om.mixins.appendSlice(a, sm.mixins.items);
        for (sm.mixins.items) |m| try linkMixin(a, st, m, o, true);
        try om.filters.appendSlice(a, sm.filters.items);
        try om.vars.appendSlice(a, sm.vars.items);
    }
    if (src.cls) |sc| {
        const oc = o.cls.?;
        for (oc.supers.items) |x| if (x.cls) |xc| drop(&xc.subs, o);
        oc.supers = .empty;
        for (sc.supers.items) |x| {
            try oc.supers.append(a, x);
            try x.cls.?.subs.append(a, o);
        }
        for (sc.methods.keys(), sc.methods.values()) |k, m| {
            const c = try a.create(Method);
            c.* = m.*;
            c.owner = o;
            c.proc = null;
            if (c.private) o.has_private = true;
            try oc.methods.put(a, k, c);
        }
        try oc.mixins.appendSlice(a, sc.mixins.items);
        for (sc.mixins.items) |m| try linkMixin(a, st, m, o, false);
        try oc.filters.appendSlice(a, sc.filters.items);
        try oc.vars.appendSlice(a, sc.vars.items);
        inline for (.{ "ctor", "dtor" }) |f| {
            if (@field(sc, f)) |m| {
                const c = try a.create(Method);
                c.* = m.*;
                c.owner = o;
                c.proc = null;
                @field(oc, f) = c;
            }
        }
    }
    // The method `<cloned>` copies the variables and the procs.
    const words = try a.dupe(Value, &.{ try fullV(it, o), .{ .str = "<cloned>" }, try fullV(it, src) });
    _ = invoke(it, st, o, words, 2, false) catch |e| return failedStart(it, st, o, e);
    return fullV(it, o);
}

// ---- info object and info class ----

fn objNames(it: *Interp, list: []const *Object) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    for (list) |o| try out.append(it.alloc(), try fullV(it, o));
    return value.wrapList(it.alloc(), out.items);
}

fn strings(it: *Interp, list: []const []const u8) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    for (list) |s| try out.append(it.alloc(), .{ .str = s });
    return value.wrapList(it.alloc(), out.items);
}

fn pick(it: *Interp, word: []const u8, table: []const []const u8) Error![]const u8 {
    for (table) |s| {
        if (eql(s, word)) return s;
    }
    var hit: ?[]const u8 = null;
    var count: usize = 0;
    for (table) |s| {
        if (word.len > 0 and std.mem.startsWith(u8, s, word)) {
            hit = s;
            count += 1;
        }
    }
    if (count == 1) return hit.?;
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "unknown or ambiguous subcommand \"{s}\": must be ", .{word});
    for (table, 0..) |s, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        if (i == table.len - 1) try out.appendSlice(a, "or ");
        try out.appendSlice(a, s);
    }
    return it.failWord("TCL LOOKUP SUBCOMMAND", word, "{s}", .{out.items});
}

fn methodInfo(it: *Interp, map: *const Methods, what: []const u8, name: []const u8, usage_text: []const u8, args: []const Value) Error!Value {
    const a = it.alloc();
    if (args.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage_text});
    const m = map.get(name);
    if (m == null or m.?.kind == .none) return it.failCode(try lookupCode(it, "METHOD", name), "unknown method \"{s}\"", .{name});
    if (eql(what, "methodtype")) return .{ .str = try implName(it, m.?) };
    if (eql(what, "definition")) {
        if (m.?.kind != .proc) return it.failCode(try lookupCode(it, "METHOD", name), "definition not available for this kind of method", .{});
        return value.newList(a, &.{ m.?.params, m.?.body });
    }
    if (m.?.kind != .forward) return it.failCode(try lookupCode(it, "METHOD", name), "prefix argument list not available for this kind of method", .{});
    return value.newList(a, m.?.forward);
}

/// The option of `info class variables` and `info object variables`:
/// `-private` gives the private variables of TIP 500.
const VarsOption = struct {
    private: bool,
    fn pick(self: VarsOption, plain: []const []const u8, private: []const []const u8) []const []const u8 {
        return if (self.private) private else plain;
    }
};

fn varsOption(it: *Interp, args: []const Value, use: []const u8) Error!VarsOption {
    if (args.len < 2) return .{ .private = false };
    // Tcl 8.6 has no option.
    if (!it.tcl9()) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{use[0..std.mem.indexOf(u8, use, " ?").?]});
    if (args.len > 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{use});
    const w = try it.str(args[1]);
    if (!eql(w, "-private")) return it.failCode("TCL OO BAD_ARG", "option \"{s}\" is not exactly \"-private\"", .{w});
    return .{ .private = true };
}

/// `-scope SCOPE` of `info class methods` (TIP 500): the methods of the
/// class or the object itself that are public, unexported, or private.
fn scopeList(it: *Interp, map: *const Methods, scope: []const u8) Error!Value {
    const a = it.alloc();
    const names = [_][]const u8{ "private", "public", "unexported" };
    var hit: ?usize = null;
    for (names, 0..) |n, i| {
        if (scope.len > 0 and std.mem.startsWith(u8, n, scope)) hit = i;
    }
    const k = hit orelse return it.failWord("TCL LOOKUP INDEX scope", scope, "bad scope \"{s}\": must be private, public, or unexported", .{scope});
    var out: std.ArrayList([]const u8) = .empty;
    for (map.keys(), map.values()) |name, m| {
        if (m.kind == .none) continue;
        const want = if (m.private) k == 0 else if (m.exported orelse byName(name)) k == 1 else k == 2;
        if (want) try out.append(a, name);
    }
    return strings(it, out.items);
}

fn methodList(it: *Interp, o: *Object, map: *const Methods, class_side: bool, opts: []const Value) Error!Value {
    const a = it.alloc();
    var all = false;
    var private = false;
    var local = false;
    var scope: ?[]const u8 = null;
    var i: usize = 0;
    while (i < opts.len) : (i += 1) {
        const w = try it.str(opts[i]);
        if (!it.tcl9()) {
            if (eql(w, "-all")) {
                all = true;
            } else if (eql(w, "-private")) {
                private = true;
            } else return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -all or -private", .{w});
            continue;
        }
        const names = [_][]const u8{ "-all", "-localprivate", "-private", "-scope" };
        var hit: ?usize = null;
        var count: usize = 0;
        for (names, 0..) |n, j| {
            if (eql(n, w)) {
                hit = j;
                count = 1;
                break;
            }
            if (w.len > 0 and std.mem.startsWith(u8, n, w)) {
                hit = j;
                count += 1;
            }
        }
        if (count != 1) return it.failWord("TCL LOOKUP INDEX option", w, "{s} option \"{s}\": must be -all, -localprivate, -private, or -scope", .{ if (count == 0) "bad" else "ambiguous", w });
        switch (hit.?) {
            0 => all = true,
            1 => local = true,
            2 => private = true,
            else => {
                i += 1;
                if (i >= opts.len) return it.failCode("TCL ARGUMENT MISSING", "missing option for -scope", .{});
                scope = try it.str(opts[i]);
            },
        }
    }
    if (scope) |sc| return scopeList(it, map, sc);
    // `-localprivate` with no `-all` gives the private methods that the
    // caller sees, and a script outside each method sees none.
    if (local and !all) return Value.empty;
    if (local) private = true;
    if (class_side) {
        var set: NameSet = .{};
        if (all) try set.addClass(a, o, 0) else for (map.values()) |m| try set.add(a, m);
        const out = try set.list(a, private);
        // With -all the names are sorted, as in Tcl.
        if (all) std.mem.sort([]const u8, out, {}, lessStr);
        return strings(it, out);
    }
    return strings(it, try methodNames(it, o, all, private));
}

pub fn infoObject(it: *Interp, argv: []const Value) Error!Value {
    const st = try state(it);
    const a = it.alloc();
    if (argv.len < 3) return it.wrongArgs("info object subcommand ?arg ...?");
    const subs86 = [_][]const u8{ "call", "class", "definition", "filters", "forward", "isa", "methods", "methodtype", "mixins", "namespace", "variables", "vars" };
    const subs91 = [_][]const u8{ "call", "class", "creationid", "definition", "filters", "forward", "isa", "methods", "methodtype", "mixins", "namespace", "properties", "variables", "vars" };
    const s = try pick(it, try it.str(argv[2]), if (it.tcl9()) &subs91 else &subs86);
    const args = argv[3..];
    if (args.len == 0) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info object {s} objName{s}\"", .{ s, if (eql(s, "call")) " methodName" else if (eql(s, "properties")) " ?options...?" else if (eql(s, "creationid")) "" else " ?arg ...?" });
    if (eql(s, "properties")) return infoProps(it, try need(it, args[0]), true, args[1..]);
    if (eql(s, "creationid")) {
        if (args.len != 1) return it.wrongArgs("info object creationid objName");
        return .{ .int = @intCast((try need(it, args[0])).id) };
    }
    if (eql(s, "isa")) {
        if (args.len < 2) return it.wrongArgs("info object isa category objName ?arg ...?");
        const cats = [_][]const u8{ "class", "metaclass", "mixin", "object", "typeof" };
        const cat = try pick(it, try it.str(args[0]), &cats);
        const o = lookup(it, try it.str(args[1]));
        if (eql(cat, "object")) {
            if (args.len != 2) return it.wrongArgs("info object isa object objName");
            // An object in its destroy is still an object while its
            // command is there: the unset traces of its namespace see it,
            // as in Tcl (oo-11.8).
            return .{ .int = @intFromBool(o != null or hasObjCmd(it, try it.str(args[1]))) };
        }
        if (eql(cat, "class") or eql(cat, "metaclass")) {
            if (args.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info object isa {s} objName\"", .{cat});
            const x = o orelse return .{ .int = 0 };
            if (eql(cat, "class")) return .{ .int = @intFromBool(x.cls != null) };
            return .{ .int = @intFromBool(x.cls != null and inherits(x, st.class_class)) };
        }
        if (args.len != 3) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info object isa {s} objName className\"", .{cat});
        const x = o orelse return .{ .int = 0 };
        const c = lookup(it, try it.str(args[2])) orelse return .{ .int = 0 };
        if (c.cls == null) return .{ .int = 0 };
        if (eql(cat, "mixin")) return .{ .int = @intFromBool(isMixed(x, c)) };
        return .{ .int = @intFromBool(inherits(x.class, c)) };
    }
    if (eql(s, "call") and args.len != 2) return it.wrongArgs("info object call objName methodName");
    const o = try need(it, args[0]);
    if (eql(s, "class")) {
        if (args.len == 1) return fullV(it, o.class);
        if (args.len != 2) return it.wrongArgs("info object class objName ?className?");
        const c = try needClass(it, args[1]);
        return .{ .int = @intFromBool(isA(o, c)) };
    }
    if (eql(s, "namespace")) return .{ .str = try std.mem.concat(a, u8, &.{ "::", o.ns }) };
    if (eql(s, "mixins")) return objNames(it, o.rd().mixins.items);
    if (eql(s, "filters")) return strings(it, o.rd().filters.items);
    if (eql(s, "variables")) return strings(it, (try varsOption(it, args, "info object variables objName ?-private?")).pick(o.rd().vars.items, o.rd().pvars.items));
    if (eql(s, "methods")) return methodList(it, o, &o.rd().methods, false, args[1..]);
    if (eql(s, "vars")) {
        const pat: []const u8 = if (args.len > 1) try it.str(args[1]) else "*";
        var out: std.ArrayList(Value) = .empty;
        for (try nsVars(it, o.ns)) |v| {
            if (cmds.globMatch(pat, v.str, false)) try out.append(a, v);
        }
        return value.wrapList(a, out.items);
    }
    if (eql(s, "call")) {
        var chain: std.ArrayList(Link) = .empty;
        var name = try it.str(args[1]);
        try chainOf(it, o, name, &chain, true);
        var real = false;
        for (chain.items) |l| {
            if (l.by == null) real = true;
        }
        if (!real) {
            chain = .empty;
            try chainOf(it, o, "unknown", &chain, false);
            name = "unknown";
        }
        return callList(it, o, chain.items, name, !real);
    }
    const name: []const u8 = if (args.len > 1) try it.str(args[1]) else "";
    return methodInfo(it, &o.rd().methods, s, name, try std.fmt.allocPrint(a, "info object {s} objName methodName", .{s}), args);
}

pub fn infoClass(it: *Interp, argv: []const Value) Error!Value {
    _ = try state(it);
    const a = it.alloc();
    if (argv.len < 3) return it.wrongArgs("info class subcommand ?arg ...?");
    const subs86 = [_][]const u8{ "call", "constructor", "definition", "destructor", "filters", "forward", "instances", "methods", "methodtype", "mixins", "subclasses", "superclasses", "variables" };
    const subs91 = [_][]const u8{ "call", "constructor", "definition", "definitionnamespace", "destructor", "filters", "forward", "instances", "methods", "methodtype", "mixins", "properties", "subclasses", "superclasses", "variables" };
    const subs: []const []const u8 = if (it.tcl9()) &subs91 else &subs86;
    // The words after the class name of each subcommand, for its usage.
    const tails = [_][]const u8{ " methodName", "", " methodName", " ?kind?", "", "", " methodName", " ?pattern?", " ?-option value ...?", " methodName", "", " ?options...?", " ?pattern?", "", "" };
    const s = try pick(it, try it.str(argv[2]), subs);
    const args = argv[3..];
    const two = eql(s, "call") or eql(s, "definition") or eql(s, "methodtype") or eql(s, "forward");
    const upto2 = eql(s, "definitionnamespace");
    if (args.len == 0 or (two and args.len != 2) or (upto2 and args.len > 2)) {
        for (subs91, tails) |n, t| if (eql(n, s)) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info class {s} className{s}\"", .{ s, t });
    }
    const o = lookup(it, try it.str(args[0])) orelse return it.failCode(try lookupCode(it, "OBJECT", try it.str(args[0])), "{s} does not refer to an object", .{try it.str(args[0])});
    const cls = o.cls orelse return it.failCode(try lookupCode(it, "CLASS", try it.str(args[0])), "\"{s}\" is not a class", .{try it.str(args[0])});
    if (eql(s, "superclasses")) return objNames(it, cls.supers.items);
    if (eql(s, "properties")) return infoProps(it, o, false, args[1..]);
    if (eql(s, "definitionnamespace")) {
        const inst = if (args.len == 2) try defKind(it, args[1]) else false;
        const space = (if (inst) cls.def_inst else cls.def_class) orelse return Value.empty;
        return .{ .str = try std.fmt.allocPrint(a, "::{s}", .{space}) };
    }
    if (eql(s, "mixins")) return objNames(it, cls.mixins.items);
    if (eql(s, "filters")) return strings(it, cls.filters.items);
    if (eql(s, "variables")) return strings(it, (try varsOption(it, args, "info class variables className ?-private?")).pick(cls.vars.items, cls.pvars.items));
    if (eql(s, "subclasses") or eql(s, "instances")) {
        // The objects and the classes that mix the class in are users too:
        // an object by the time of its mixin, a class after the subclasses.
        var list: std.ArrayList(*const Object) = .empty;
        if (eql(s, "instances")) {
            var k: usize = 0;
            for (cls.instances.slots.items) |slot| {
                const x = slot orelse continue;
                while (k < cls.mixed.items.len and cls.mixed.items[k].before <= x.id) : (k += 1) try list.append(a, cls.mixed.items[k].obj);
                try list.append(a, x);
            }
            for (cls.mixed.items[k..]) |e| try list.append(a, e.obj);
        } else {
            for (cls.subs.items) |x| try list.append(a, x);
            for (cls.mixed_subs.items) |x| try list.append(a, x);
        }
        var out: std.ArrayList(Value) = .empty;
        for (list.items) |x| {
            if (x.dead) continue;
            const n = try full(it, x);
            if (args.len > 1 and !cmds.globMatch(try it.str(args[1]), n, false)) continue;
            try out.append(a, .{ .str = n });
        }
        return value.wrapList(a, out.items);
    }
    if (eql(s, "methods")) return methodList(it, o, &cls.methods, true, args[1..]);
    if (eql(s, "constructor")) {
        const m = cls.ctor orelse return Value.empty;
        if (m.kind != .proc) return it.failCode("TCL OO METHOD_TYPE", "definition not available for this kind of method", .{});
        return value.newList(a, &.{ m.params, m.body });
    }
    if (eql(s, "destructor")) {
        const m = cls.dtor orelse return Value.empty;
        return value.newList(a, &.{ Value.empty, m.body });
    }
    if (eql(s, "call")) {
        if (args.len != 2) return it.wrongArgs("info class call className methodName");
        var chain: std.ArrayList(Link) = .empty;
        const name = try it.str(args[1]);
        var filters: std.ArrayList(Filter) = .empty;
        var seen: std.ArrayList([]const u8) = .empty;
        try classFilters(a, o, &seen, &filters, 0, 1);
        try classFilters(a, o, &seen, &filters, 0, 2);
        for (filters.items) |f| try instanceLinks(a, o, f.name, &chain, f.by, .all);
        const before = chain.items.len;
        try instanceLinks(a, o, name, &chain, null, .{ .public = true });
        if (chain.items.len == before) {
            try instanceLinks(a, o, "unknown", &chain, null, .all);
            return callList(it, o, chain.items, "unknown", true);
        }
        return callList(it, o, chain.items, name, false);
    }
    const name: []const u8 = if (args.len > 1) try it.str(args[1]) else "";
    return methodInfo(it, &cls.methods, s, name, try std.fmt.allocPrint(a, "info class {s} className methodName", .{s}), args);
}

/// The first use of an object command makes the state.
fn rootCmd(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    _ = try state(it);
    const c = it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    if (c.impl == .native and c.impl.native == rootCmd) return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    return it.call(c, argv, cmd);
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("oo::class", rootCmd);
    try it.register("oo::object", rootCmd);
    try it.register("oo::define", cmdDefine);
    try it.register("oo::objdefine", cmdDefine);
    try it.register("oo::copy", cmdCopy);
    for (slot_names) |n| try it.register(n[2..], rootCmd);
    try applyVersion(it);
}

/// Makes the state for a script that names a namespace of TclOO, such as
/// `::oo::define`, before the first use of an object command: the start of
/// an interpreter makes none of them.
pub fn wake(it: *Interp, space: []const u8) Error!void {
    if (it.oo != null or !std.mem.startsWith(u8, space, "oo::") or it.commands.get("oo::class") == null) return;
    _ = try state(it);
}

/// Adds the stubs of the classes of the prelude for Tcl 9.1, or removes
/// them for Tcl 8.6, while no object exists. `setTclVersion` calls it.
pub fn applyVersion(it: *Interp) std.mem.Allocator.Error!void {
    if (it.oo != null or it.commands.get("oo::class") == null) return;
    for (prelude_classes) |n| {
        const have = it.commands.get(n);
        if (it.tcl9()) {
            if (have == null) try it.register(n, rootCmd);
        } else if (have) |h| if (h.impl == .native and h.impl.native == rootCmd) {
            _ = it.commands.remove(n);
            it.epoch += 1;
        };
    }
}

const slot_names = [_][]const u8{ "::oo::Slot", "::oo::define::filter", "::oo::define::mixin", "::oo::define::superclass", "::oo::define::variable", "::oo::objdefine::filter", "::oo::objdefine::mixin", "::oo::objdefine::variable" };

test "oo 9.1: classmethod, slots, singleton, abstract, method flags" {
    const tcl = @import("ztcl.zig");
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const ev = @import("testkit.zig").eval;
    try std.testing.expectEqualStrings("::B x 1", try ev(&it,
        \\oo::class create A {classmethod find args {return "[self] $args"}}
        \\oo::class create B {superclass A}
        \\B find x 1
    ));
    try std.testing.expectEqualStrings("::B y", try ev(&it, "[B new] find y"));
    try std.testing.expectEqualStrings("p q r s", try ev(&it,
        \\oo::class create M1 {}
        \\oo::define M1 {variable p q}
        \\oo::define M1 {variable -appendifnew q r; variable -append s}
        \\info class variables M1
    ));
    try std.testing.expectEqualStrings("1 1 ::y", try ev(&it,
        \\oo::abstract create X {method foo {} {}}
        \\oo::class create Y {superclass X}
        \\list [catch {X new}] [catch {X create x}] [Y create ::y]
    ));
    try std.testing.expectEqualStrings("1 1 {may not destroy a singleton object}", try ev(&it,
        \\oo::singleton create S {}
        \\set o [S new]
        \\list [expr {$o eq [S new]}] [catch {$o destroy} m] $m
    ));
    try std.testing.expectEqualStrings("::o 1", try ev(&it,
        \\oo::object create o
        \\oo::objdefine o {method m -unexport {} {return ok}}
        \\list [oo::objdefine o self] [catch {o m}]
    ));
}

test "oo 9.1: oo::configurable, properties, and the classes of the prelude as the first use (TIP 558)" {
    const tcl = @import("ztcl.zig");
    const ev = @import("testkit.zig").eval;
    {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(.v9_1);
        try std.testing.expectEqualStrings("::S", try ev(&it, "oo::singleton create S"));
    }
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("-area 0 -x 3 -y 4", try ev(&it,
        \\oo::configurable create Point {
        \\    property x y
        \\    property area -kind readable -get {return 0}
        \\}
        \\set p [Point new]
        \\$p configure -x 3 -y 4
        \\$p configure
    ));
    try std.testing.expectEqualStrings("3 {-area -x -y} {-x -y}", try ev(&it, "list [$p configure -x] [info class properties Point] [info class properties Point -writable]"));
    try std.testing.expectEqualStrings("1 {property \"-area\" is read only} {TCL LOOKUP INDEX property -area}", try ev(&it, "list [catch {$p configure -area 1} m o] $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("-q 5", try ev(&it, "oo::objdefine $p property q; $p configure -q 5; list [info object properties $p] [$p configure -q]"));
    try std.testing.expectEqualStrings("1 {bad property name \"a::b\": must not contain namespace separators}", try ev(&it, "list [catch {oo::define Point property a::b} m] $m"));
    var it8: tcl.Interp = undefined;
    try it8.init(std.testing.allocator);
    defer it8.deinit();
    try it8.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("", try ev(&it8, "oo::class create K; info commands oo::configurable"));
}

test "oo 9.1: a yield in a property setter or getter of configure is an error, as in C (ztcl#2383)" {
    const tcl = @import("ztcl.zig");
    const ev = @import("testkit.zig").eval;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("1 {cannot yield: C stack busy} 1 {cannot yield: C stack busy} 7", try ev(&it,
        \\oo::configurable create P {
        \\    property x -set {yield; return ok} -get {yield; return 1}
        \\    property y
        \\}
        \\set p [P new]
        \\set a [catch {coroutine c1 $p configure -x 1} m]
        \\set b [catch {coroutine c2 $p configure -x} n]
        \\$p configure -y 7
        \\list $a $m $b $n [coroutine c3 $p configure -y]
    ));
}

test "oo 9.1: private methods and variables (TIP 500)" {
    const tcl = @import("ztcl.zig");
    const ev = @import("testkit.zig").eval;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("7 1 {unknown method \"step\": must be act, destroy or x}", try ev(&it,
        \\oo::class create A {
        \\    variable x
        \\    constructor {} {set x 1}
        \\    method act {} {my step; my step; my step; return}
        \\    private {method step {} {incr x 2}}
        \\    method x {} {return $x}
        \\}
        \\A create obj
        \\obj act
        \\list [obj x] [catch {obj step} msg] $msg
    ));
    try std.testing.expectEqualStrings("0 1", try ev(&it,
        \\oo::class create C {
        \\    variable x
        \\    constructor {v} {set x $v}
        \\    private method x {} {return $x}
        \\    method equal {other} {expr {$x == [$other x]}}
        \\}
        \\list [[C new 1] equal [C new 2]] [[C new 3] equal [C new 3]]
    ));
    try std.testing.expectEqualStrings("{} {} foo foo {} {}", try ev(&it,
        \\oo::class create D {private method foo {} {}}
        \\set r [lmap s {public unexported private} {info class methods D -scope $s}]
        \\oo::define D export foo
        \\lappend r {*}[lmap s {public unexported private} {info class methods D -scope $s}]
    ));
    try std.testing.expectEqualStrings("1 2 {{A : x} x}", try ev(&it,
        \\oo::class create P1 {private variable x; constructor {} {set x 1}; method get1 {} {return $x}}
        \\oo::class create P2 {superclass P1; variable x; constructor {} {set x 2; next}; method get2 {} {return $x}}
        \\set o [P2 new]
        \\list [$o get1] [$o get2] [lsort [string map [list [info object creationid P1] A] [info object vars $o]]]
    ));
    try std.testing.expectEqualStrings("x", try ev(&it, "info class variables P1 -private"));
}
